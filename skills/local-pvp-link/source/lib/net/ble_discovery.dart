// lib/net/ble_discovery.dart
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'ble_advert.dart';
import 'ble_radio.dart';
import 'protocol.dart';
import 'transport.dart';

/// Một máy thấy qua sóng: khoá để nối, số phiên bản hiện diện đang phát, lúc nghe gần nhất; gói hiện diện đã đọc (và
/// đọc ở phiên bản nào, lúc nào); đọc hỏng ở phiên bản nào (ẩn tới khi đổi phiên bản hay đi rồi thấy lại).
class _Seen {
  _Seen(this.handle, this.ver, this.heard);

  Object handle;
  int ver;
  double heard;
  Presence? presence;
  int? presenceVer, failedVer;
  double fetchedAt = 0;
  bool fetching = false;

  /// Đã nghe gói phát sóng từ lần dò gần nhất: thấy từ trước lúc thôi dò (bận) thì chưa hiện tới khi nghe lại.
  bool heardSinceScan = true;
}

/// Dò người qua BLE (spec Bluetooth, mục 3): phát UUID dịch vụ cộng mã máy và số phiên bản hiện diện ([BleAdvert]); dò
/// gói phát sóng của máy khác; thấy máy mới hay số phiên bản đổi thì nối nhanh đọc gói hiện diện (từng máy một, quá 3
/// giây là hỏng). Máy im quá [goneMs] thì bỏ. Đọc hỏng, gói hỏng, gói không khớp mã máy thì ẩn tới khi máy đó đổi
/// phiên bản hay đi rồi thấy lại. Bận ([Presence.busy]: đang thách, đang trận) thì thôi dò, vẫn phát. Người trong danh
/// sách có địa chỉ `ble:<mã máy>` và lúc nghe thấy là lúc đọc gói hiện diện (sảnh ẩn người nối hỏng tới khi số này
/// tăng). Hết bận dò lại: người thấy từ trước lúc bận chưa hiện tới khi nghe lại gói phát sóng của họ (họ có thể đã đi
/// trong lúc mình thôi dò); cùng phiên bản thì không đọc lại.
class BleDiscovery implements PeerDiscovery {
  BleDiscovery(this._radio, {double Function()? clock, this.timers = true}) : _clock = clock ?? _wallMs;

  static const double goneMs = 4000;
  static const fetchTimeout = Duration(seconds: 3), rescanEvery = Duration(seconds: 3);

  /// Phát sóng hỏng (radio ném lỗi, quá hạn) thì thử lại sau chừng này; hỏng liền chừng này lần thì báo sảnh.
  static const advertRetry = Duration(seconds: 3);
  static const advertFailLimit = 3;

  /// [stop] chờ lệnh radio đang chạy (phát lại, dò, thôi dò) tối đa chừng này.
  static const chainWait = Duration(seconds: 2);

  static final _wall = Stopwatch()..start();
  static double _wallMs() => _wall.elapsedMicroseconds / 1000;

  final BleRadio _radio;
  final double Function() _clock;

  /// Tự hẹn giờ quét máy im ([sweep] mỗi giây) và dò lại định kỳ; test tắt và gọi tay.
  final bool timers;

  final _out = StreamController<List<Peer>>.broadcast(sync: true);
  final _seen = <int, _Seen>{};
  final _fetchQ = <int>[];
  Presence? _me;
  Uint8List _bytes = Uint8List(0);
  int _ver = 0;
  bool _on = false, _scanning = false, _fetching = false;
  StreamSubscription<BleSighting>? _sub;
  Timer? _sweep, _rescan, _advertTimer;

  /// Số lần phát hỏng liền.
  int _advertFails = 0;

  /// Đang phát được: false khi phát hỏng liền [advertFailLimit] lần (máy khác có thể không thấy máy này), true lại khi
  /// phát được.
  final advertOk = ValueNotifier<bool>(true);

  /// Lệnh radio (phát lại, dò, thôi dò) nối đuôi nhau.
  Future<void> _chain = Future.value();

  /// Gói hiện diện của máy này (đặc tính "hiện diện" đọc ra).
  Uint8List get presenceBytes => _bytes;

  int get _myTag => bleTag(_me?.id ?? '');

  @override
  Stream<List<Peer>> get peers => _out.stream;

  /// Khoá để nối tới [p] (null: không phải người BLE, hay đã rời tầm).
  Object? handleOf(Peer p) {
    if (!p.address.startsWith('ble:')) return null;
    return _seen[int.tryParse(p.address.substring(4))]?.handle;
  }

  /// Nối tới [p] hỏng: quên gói hiện diện đã đọc (và lần đọc hỏng) của máy đó; gói phát sóng tới (cùng phiên bản cũng
  /// vậy) thì đọc lại, đọc được thì lúc nghe thấy tăng, sảnh thôi ẩn họ.
  void reread(Peer p) {
    final e = p.address.startsWith('ble:') ? _seen[int.tryParse(p.address.substring(4))] : null;
    if (e == null) return;
    e
      ..presence = null
      ..presenceVer = null
      ..failedVer = null;
  }

  void _set(Presence me) {
    _me = me;
    _bytes = Uint8List.fromList(utf8.encode(jsonEncode(me.toJson())));
  }

  void _serial(Future<void> Function() f) {
    _chain = _chain.then((_) async {
      if (_on) await f();
    }).catchError((Object e) {
      debugPrint('BleDiscovery: $e');
    });
  }

  @override
  Future<void> start(Presence me) async {
    _on = true;
    _set(me);
    _sub = _radio.sightings.listen(_onSight);
    // phát hỏng lúc mở: thử lại sau 3 giây như lúc đổi gói, không làm hỏng cả sảnh
    await _advertise();
    await _scan(!me.busy);
    // dừng trong lúc mở: không hẹn giờ
    if (timers && _on) _sweep = Timer.periodic(const Duration(seconds: 1), (_) => sweep());
  }

  /// Bỏ hẳn (sau [stop]).
  void dispose() => advertOk.dispose();

  @override
  void update(Presence me) {
    if (!_on) return;
    final old = _bytes;
    _set(me);
    if (!listEquals(old, _bytes)) {
      _ver = (_ver + 1) % kVerSpace;
      _serial(_advertise);
    }
    _serial(() => _scan(!me.busy));
  }

  /// Phát gói của phiên bản hiện tại. Hỏng thì hẹn thử lại sau [advertRetry] (khi tự hẹn giờ; không thì máy này thôi
  /// phát tới lần đổi hiện diện sau, máy khác bỏ mình sau 4 giây); hỏng liền [advertFailLimit] lần thì [advertOk] thành
  /// false.
  Future<void> _advertise() async {
    _advertTimer?.cancel();
    _advertTimer = null;
    try {
      await _radio.advertise(BleAdvert(_myTag, _ver));
    } catch (e) {
      debugPrint('BleDiscovery: advertise: $e');
      if (!_on) return;
      _advertFails++;
      if (_advertFails >= advertFailLimit) advertOk.value = false;
      if (timers) _advertTimer = Timer(advertRetry, () => _serial(_advertise));
      return;
    }
    _advertFails = 0;
    advertOk.value = true;
  }

  /// Dò khi rảnh; bận thì thôi dò, vẫn phát (máy khác đọc thấy mình bận).
  Future<void> _scan(bool on) async {
    if (!_on || on == _scanning) return;
    _scanning = on;
    _rescan?.cancel();
    _rescan = null;
    if (!on) {
      await _radio.stopScan();
      return;
    }
    // trong lúc thôi dò không nghe được ai: tính lại giờ im từ lúc dò lại; chưa nghe lại thì chưa hiện (danh sách
    // trước lúc bận không phải danh sách hiện tại)
    final now = _clock();
    for (final s in _seen.values) {
      s
        ..heard = now
        ..heardSinceScan = false;
    }
    if (_seen.isNotEmpty) _emit();
    await _radio.startScan();
    if (timers && _radio.rescans) {
      _rescan = Timer.periodic(rescanEvery, (_) => _serial(() async {
        if (!_scanning) return;
        await _radio.stopScan();
        await _radio.startScan();
      }));
    }
  }

  void _onSight(BleSighting s) {
    if (!_on || !_scanning || s.advert.tag == _myTag) return;
    final now = _clock(), tag = s.advert.tag;
    final e = _seen[tag];
    if (e == null) {
      _seen[tag] = _Seen(s.handle, s.advert.ver, now);
    } else {
      final back = !e.heardSinceScan;
      // Android đổi địa chỉ Bluetooth: giữ khoá mới nhất, nhận người theo mã máy
      e
        ..handle = s.handle
        ..ver = s.advert.ver
        ..heard = now
        ..heardSinceScan = true;
      // nghe lại sau lúc bận, cùng phiên bản: hiện lại ngay, không đọc lại
      if (back && e.presence != null && e.presenceVer == e.ver) _emit();
    }
    _maybeFetch(tag);
  }

  void _maybeFetch(int tag) {
    final e = _seen[tag];
    if (e == null || e.fetching || _fetchQ.contains(tag)) return;
    if (e.presence != null && e.presenceVer == e.ver) return;
    if (e.failedVer == e.ver) return;
    _fetchQ.add(tag);
    _pumpFetch();
  }

  void _pumpFetch() {
    if (_fetching || !_on) return;
    while (_fetchQ.isNotEmpty) {
      final tag = _fetchQ.removeAt(0), e = _seen[tag];
      if (e == null) continue;
      _fetching = e.fetching = true;
      unawaited(_fetch(tag, e, e.ver).whenComplete(() {
        _fetching = e.fetching = false;
        _pumpFetch();
      }));
      return;
    }
  }

  Future<void> _fetch(int tag, _Seen e, int ver) async {
    Presence? p;
    try {
      final b = await _radio.readPresence(e.handle).timeout(fetchTimeout);
      // ai trong tầm cũng phát được: chỉ dùng bản giải an toàn
      p = Presence.tryFromJson(jsonDecode(utf8.decode(b)));
    } catch (err) {
      debugPrint('BleDiscovery: read presence: $err');
    }
    if (!_on || !identical(_seen[tag], e)) return;
    if (p == null || bleTag(p.id) != tag) {
      e
        ..presence = null
        ..failedVer = ver;
    } else {
      e
        ..presence = p
        ..presenceVer = ver
        ..failedVer = null
        ..fetchedAt = _clock();
    }
    _emit();
  }

  /// Bỏ máy im quá [goneMs]. Đang thôi dò (bận) thì giữ nguyên danh sách.
  @visibleForTesting
  void sweep() {
    if (!_on || !_scanning) return;
    final now = _clock(), before = _seen.length;
    _seen.removeWhere((_, e) => now - e.heard > goneMs);
    if (_seen.length != before) _emit();
  }

  void _emit() {
    if (!_on) return;
    _out.add([
      for (final MapEntry(key: tag, value: e) in _seen.entries)
        if (e.presence != null && e.heardSinceScan) Peer(e.presence!, 'ble:$tag', e.fetchedAt),
    ]);
  }

  @override
  Future<void> stop() async {
    if (!_on) return;
    _on = false;
    _sweep?.cancel();
    _rescan?.cancel();
    _advertTimer?.cancel();
    _sweep = _rescan = _advertTimer = null;
    _advertFails = 0;
    advertOk.value = true;
    // không chờ huỷ đăng ký (như sảnh): luồng phát chung huỷ ngay, tương lai nó trả về hoàn tất ở vùng gốc
    unawaited(_sub?.cancel());
    _sub = null;
    // lệnh radio đang chạy treo (thư viện không trả lời) thì không giữ sảnh mãi
    try {
      await _chain.timeout(chainWait);
    } on TimeoutException {
      debugPrint('BleDiscovery: radio call still pending at stop');
    }
    try {
      await _radio.stopScan();
    } catch (_) {}
    try {
      await _radio.stopAdvertise();
    } catch (_) {}
    _scanning = false;
    _seen.clear();
    _fetchQ.clear();
    _out.add(const []);
  }
}
