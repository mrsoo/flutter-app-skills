// lib/net/ble_radio_le.dart
import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:flutter/foundation.dart';

import 'ble_advert.dart';
import 'ble_frame.dart' show splitWire;
import 'ble_radio.dart';
import 'lan_transport.dart' show NetPlatform;

/// Dịch vụ GATT của One Blade (spec Bluetooth, mục 3, 4): đặc tính hiện diện (đọc), `toPeripheral` (central ghi không
/// chờ phản hồi), `toCentral` (peripheral báo). Họ UUID đổi theo khuôn khung trên dây: `0b1ade0x` là khung không độ
/// dài (bản trước 2026-11-01), `0b1ade2x` là khung có 2 byte độ dài (`kBleHeader`): bản cũ dò theo UUID cũ nên không
/// thấy, không nối được bản mới.
final kServiceUuid = UUID.fromString('0b1ade20-7c3e-4a52-9d6f-2e8a41c5b7d0');
final kPresenceUuid = UUID.fromString('0b1ade21-7c3e-4a52-9d6f-2e8a41c5b7d0');
final kToPeripheralUuid = UUID.fromString('0b1ade22-7c3e-4a52-9d6f-2e8a41c5b7d0');
final kToCentralUuid = UUID.fromString('0b1ade23-7c3e-4a52-9d6f-2e8a41c5b7d0');

/// Radio BLE thật trên `bluetooth_low_energy` 6.2.1 (cả hai vai), gọi thư viện đúng như bản thử
/// (`tool/ble_probe_main.dart`, Task 1). Bộ quản lý tạo lười: iPhone, Mac hỏi quyền Bluetooth ngay lúc tạo, nên chỉ tạo
/// trong [ready] (sảnh mở lần đầu mà không có Wi-Fi). Android xin quyền qua kênh `one_blade/net` trước khi tạo.
///
/// Mọi lời gọi thư viện có thể chờ mãi (CoreBluetooth nối không bao giờ quá hạn, ngắt một máy chưa nối xong có thể
/// không báo) đều có hạn giờ. Thao tác trên cùng một máy (đọc hiện diện, mở ống) nối đuôi nhau; đọc hiện diện của máy
/// đang có ống trận thì dùng luôn kết nối đó, không ngắt.
///
/// Ống ([BlePipe]) xếp hàng các lần ghi: mỗi lúc một lần ghi xuống thư viện (Android chỉ nhận một thao tác GATT đang
/// chờ; báo trên Android giữ một lời gọi lại cho mỗi máy, ghi chồng thì lời gọi cũ mất). Lần ghi chồng (khung chào đóng
/// của `BleLink` lúc gói nhanh đang ghi) đợi tới lượt. Ống đóng thì mọi lần ghi đang chờ xong ngay (báo lỗi): không
/// tương lai nào treo mãi. `maxFrame` lấy một lần trước khi trao ống (Apple không có `mtuChanged`). Đọc hiện diện
/// qua ống trận cũng xếp chung hàng đó (Android không xếp hàng thao tác GATT: đọc lúc đang ghi thì hỏng).
///
/// Bộ quản lý của thư viện là một cho cả app, và radio nghe sự kiện của nó mãi: cả app dùng một radio ([shared]), không
/// tạo radio mới mỗi lần mở sảnh (radio cũ còn nghe sẽ trả lời đọc hiện diện bằng gói rỗng).
class LeRadio implements BleRadio {
  /// [central], [peripheral]: tạo bộ quản lý (mặc định của thư viện); [apple], [android]: loại máy (mặc định theo
  /// máy đang chạy); [sdk], [permissions], [location]: kênh Android ([NetPlatform]). Test đưa bản giả.
  LeRadio(
      {CentralManager Function()? central,
      PeripheralManager Function()? peripheral,
      bool? apple,
      bool? android,
      Future<int> Function()? sdk,
      Future<bool> Function()? permissions,
      Future<bool> Function()? location})
    : _newC = central ?? CentralManager.new,
      _newP = peripheral ?? PeripheralManager.new,
      _apple = apple ?? (Platform.isIOS || Platform.isMacOS),
      _android = android ?? Platform.isAndroid,
      _sdk = sdk ?? NetPlatform.androidSdk,
      _permissions = permissions ?? NetPlatform.blePermissions,
      _location = location ?? NetPlatform.locationOn;

  /// Radio dùng chung cả app (mặc định của `BleTransport`); tạo lười, chưa tạo bộ quản lý tới khi [ready].
  static final shared = LeRadio();

  /// Apple dò liên tục có báo lại máy đã thấy: thư viện bật `CBCentralManagerScanOptionAllowDuplicatesKey` (bản thử
  /// Task 1 đếm 300 gói trên 10 giây ở iPhone, 80 ở Mac), không cần dò lại. Android dò `SCAN_MODE_LOW_LATENCY`, báo
  /// mọi gói.
  static const appleRescan = false;

  /// Chờ trạng thái Bluetooth ngã ngũ: bộ quản lý mới tạo báo "chưa biết" tới khi người dùng trả lời hộp xin quyền
  /// (iPhone, Mac); không có hộp thoại thì chỉ vài ms.
  static const settleWait = Duration(seconds: 30);

  /// Hạn cả lượt đọc hiện diện (nối, tìm dịch vụ, đọc), bằng hạn của `BleDiscovery`.
  static const readBudget = Duration(seconds: 3);

  /// Hạn cả lượt mở ống (nối, xin MTU, tìm dịch vụ, đăng ký báo), dưới hạn 5 giây của `BleTransport.connect`.
  static const openBudget = Duration(milliseconds: 4500);

  /// Hạn một lần ngắt, một lần trả lời yêu cầu đọc ghi, một lần hỏi độ dài báo.
  static const quickWait = Duration(seconds: 2);

  /// Hạn thôi đăng ký báo lúc đóng ống phía central (ngắn: mở lại ống tới cùng máy chờ lần đóng này).
  static const unsubscribeWait = Duration(seconds: 1);

  /// Khung tới ống phía peripheral trước khi central kịp có ống (vừa đăng ký báo, đang hỏi độ dài báo): giữ lại tối
  /// đa chừng này khung mỗi central.
  static const earlyCap = 32;

  /// Sự kiện ngắt tới muộn của một lần ngắt quá hạn chỉ được bỏ qua trong chừng này.
  static const staleDropMs = 10000.0;

  static final _wall = Stopwatch()..start();

  final CentralManager Function() _newC;
  final PeripheralManager Function() _newP;
  final bool _apple, _android;
  final Future<int> Function() _sdk;
  final Future<bool> Function() _permissions, _location;

  CentralManager? _cm;
  PeripheralManager? _pm;
  CentralManager get _c => _cm ??= _newC();
  PeripheralManager get _p => _pm ??= _newP();

  final _sightings = StreamController<BleSighting>.broadcast();
  final _accepted = StreamController<BlePipe>.broadcast();
  final _blocks = StreamController<BleBlock?>.broadcast();
  final _subs = <StreamSubscription<Object?>>[];

  /// Trạng thái mới nhất của hai vai (theo sự kiện của thư viện), mức API và định vị lúc [ready] (Android), lý do
  /// chặn đã báo gần nhất; đã nghe sự kiện đổi trạng thái chưa.
  RadioState? _cs, _ps;
  int _sdkNow = 0;
  bool _locationNow = true, _watching = false;
  BleBlock? _lastBlock;

  /// Ống trận theo máy kia: central nối vào máy này (khoá: uuid của central), máy này nối tới (khoá: uuid peripheral).
  final _toCentral = <String, _PeripheralSide>{};
  final _toPeripheral = <String, _CentralSide>{};
  final _early = <String, List<Uint8List>>{};

  /// Thao tác đang chạy theo máy (uuid peripheral): đọc hiện diện, mở ống nối đuôi nhau.
  final _ops = <String, Future<void>>{};

  /// Lần ngắt quá hạn theo máy (peripheral máy này nối tới; central nối vào máy này, Android): số thứ tự lúc quá hạn,
  /// giờ. Sự kiện ngắt tới muộn của lần đó không được đóng ống mới hơn tới cùng máy.
  final _staleToPeripheral = <String, List<(int, double)>>{}, _staleToCentral = <String, List<(int, double)>>{};

  /// Số thứ tự tăng dần: lúc ngắt quá hạn, lúc sinh ống.
  int _seq = 0;

  /// Lượt đăng ký báo theo central: đăng ký rồi thôi trong lúc đang hỏi độ dài báo thì lượt cũ không trao ống.
  final _subGen = <String, int>{};
  GATTCharacteristic? _tx;
  Uint8List Function()? _presence;

  @override
  bool get rescans => _apple && appleRescan;

  @override
  Stream<BleSighting> get sightings => _sightings.stream;

  @override
  Stream<BlePipe> get accepted => _accepted.stream;

  @override
  Stream<BleBlock?> get blocks => _blocks.stream;

  static RadioState _state(BluetoothLowEnergyState s) => switch (s) {
    BluetoothLowEnergyState.unknown => RadioState.unknown,
    BluetoothLowEnergyState.unsupported => RadioState.unsupported,
    BluetoothLowEnergyState.unauthorized => RadioState.unauthorized,
    BluetoothLowEnergyState.poweredOff => RadioState.off,
    BluetoothLowEnergyState.poweredOn => RadioState.on,
  };

  /// Trạng thái đã ngã ngũ của bộ quản lý [m]: còn "chưa biết" thì chờ đổi, tối đa [settleWait].
  static Future<RadioState> _settled(BluetoothLowEnergyManager m) async {
    if (m.state != BluetoothLowEnergyState.unknown) return _state(m.state);
    try {
      final s = await m.stateChanged
          .map((e) => e.state)
          .firstWhere((s) => s != BluetoothLowEnergyState.unknown)
          .timeout(settleWait);
      return _state(s);
    } on TimeoutException {
      return _state(m.state);
    }
  }

  @override
  Future<BleBlock?> ready() async {
    var sdk = 0, location = true;
    if (_android) {
      sdk = await _sdk();
      // xin quyền trước khi tạo bộ quản lý: thư viện Android xét quyền lúc lấy trạng thái
      if (!await _permissions()) return blockOf(RadioState.on, android: true, sdk: sdk, permitted: false);
      if (sdk <= 30) location = await _location();
    }
    final RadioState c, p;
    try {
      c = await _settled(_c);
      p = await _settled(_p);
    } catch (e) {
      // nền tảng không có bản thư viện (tạo bộ quản lý ném lỗi): coi như máy không hỗ trợ
      debugPrint('LeRadio: no Bluetooth LE here: $e');
      return BleBlock.unsupported;
    }
    _cs = c;
    _ps = p;
    _sdkNow = sdk;
    _locationNow = location;
    final b = _lastBlock = _blockNow();
    _watch();
    if (b == null) _wire();
    return b;
  }

  /// Lý do chặn theo trạng thái mới nhất: phải chạy được cả hai vai, lấy trạng thái xấu hơn.
  BleBlock? _blockNow() {
    final c = _cs ?? RadioState.unknown, p = _ps ?? RadioState.unknown;
    return blockOf(c == RadioState.on ? p : c, android: _android, sdk: _sdkNow, locationOn: _locationNow);
  }

  /// Nghe trạng thái hai vai (một lần, từ lần [ready] đầu, kể cả khi bị chặn: bật lại thì sảnh tự mở lại); đổi lý do
  /// chặn thì báo [blocks].
  void _watch() {
    if (_watching) return;
    _watching = true;
    void changed() {
      final b = _blockNow();
      if (b == _lastBlock) return;
      _lastBlock = b;
      _blocks.add(b);
    }

    _c.stateChanged.listen((e) {
      _cs = _state(e.state);
      changed();
    });
    _p.stateChanged.listen((e) {
      _ps = _state(e.state);
      changed();
    });
  }

  /// Nghe sự kiện của thư viện (một lần). Peripheral Apple không có `connectionStateChanged` (ném lỗi): chỉ nghe trên
  /// Android.
  void _wire() {
    if (_subs.isNotEmpty) return;
    _subs.addAll([
      _c.discovered.listen((e) {
        final m = e.advertisement.manufacturerSpecificData.where((d) => d.id == kManufacturerId).firstOrNull;
        // ai trong tầm cũng phát được: chỉ dùng bản giải an toàn
        final a = BleAdvert.tryParse(name: e.advertisement.name, manufacturer: m?.data);
        if (a != null) _sightings.add(BleSighting(e.peripheral, a));
      }),
      _c.characteristicNotified.listen((e) {
        if (e.characteristic.uuid == kToCentralUuid) _toPeripheral['${e.peripheral.uuid}']?._deliver(e.value);
      }),
      _c.connectionStateChanged.listen((e) {
        if (e.state != ConnectionState.disconnected) return;
        final id = '${e.peripheral.uuid}', pipe = _toPeripheral[id];
        if (pipe == null || _isLate(_staleToPeripheral, id, pipe)) return;
        _toPeripheral.remove(id);
        pipe._gone();
      }),
      _p.characteristicReadRequested.listen((e) async {
        final v = e.characteristic.uuid == kPresenceUuid ? (_presence?.call() ?? Uint8List(0)) : Uint8List(0);
        // gói hiện diện dài hơn một lần đọc: central đọc tiếp theo offset
        final at = math.min(e.request.offset, v.length);
        try {
          await _p.respondReadRequestWithValue(e.request, value: Uint8List.sublistView(v, at)).timeout(quickWait);
        } catch (err) {
          debugPrint('LeRadio: read: $err');
        }
      }),
      _p.characteristicWriteRequested.listen((e) async {
        if (e.characteristic.uuid == kToPeripheralUuid) _onWrite('${e.central.uuid}', e.request.value);
        // ghi không chờ phản hồi: có nền tảng không nhận lời trả, bỏ qua lỗi
        try {
          await _p.respondWriteRequest(e.request).timeout(quickWait);
        } catch (_) {}
      }),
      _p.characteristicNotifyStateChanged.listen((e) async {
        if (e.characteristic.uuid != kToCentralUuid) return;
        final id = '${e.central.uuid}', gen = _subGen[id] = (_subGen[id] ?? 0) + 1;
        _toCentral.remove(id)?._gone();
        // khung giữ lại trước lần đăng ký này là của ống cũ (peripheral Apple không cắt được central: central cũ còn
        // ghi tới sau khi ống cũ đóng): bỏ trước mọi lần chờ, không lọt vào ống mới. Khung tới trong lúc hỏi độ dài báo
        // dưới đây là của ống mới, vẫn giữ
        _early.remove(id);
        if (!e.state) return;
        // độ dài báo hỏi hỏng hai lần: coi như nối hỏng (khung 20 byte đoán bừa làm trận nghẹt)
        int? max;
        for (var i = 0; i < 2 && max == null; i++) {
          try {
            max = await _p.getMaximumNotifyLength(e.central).timeout(quickWait);
          } catch (err) {
            debugPrint('LeRadio: notify length: $err');
          }
        }
        // trong lúc chờ, central đã thôi đăng ký, ngắt, hay đăng ký lại: lượt này thôi
        if (_subGen[id] != gen || _presence == null) return;
        if (max == null) {
          _early.remove(id);
          if (_android) unawaited(_dropCentral(e.central, id));
          return;
        }
        final pipe = _toCentral[id] = _PeripheralSide(this, e.central, id, _frame(max), ++_seq);
        for (final f in _early.remove(id) ?? const <Uint8List>[]) {
          pipe._deliver(f);
        }
        _accepted.add(pipe);
      }),
      if (_android)
        _p.connectionStateChanged.listen((e) {
          if (e.state != ConnectionState.disconnected) return;
          final id = '${e.central.uuid}', pipe = _toCentral[id];
          if (pipe != null && _isLate(_staleToCentral, id, pipe)) return;
          _subGen[id] = (_subGen[id] ?? 0) + 1;
          _early.remove(id);
          _toCentral.remove(id)?._gone();
        }),
    ]);
  }

  double get _now => _wall.elapsedMicroseconds / 1000;

  /// Ghi một lần ngắt quá hạn tới máy [id].
  void _markStale(Map<String, List<(int, double)>> m, String id) => m.putIfAbsent(id, () => []).add((++_seq, _now));

  /// Sự kiện ngắt máy [id] tới khi ống hiện có [pipe] sinh sau một lần ngắt quá hạn (chưa quá [staleDropMs]): đó là sự
  /// kiện muộn của lần ngắt kia, bỏ qua (dùng hết lần đó). Ống mới bị ngắt thật mà sự kiện muộn không bao giờ tới thì
  /// lần ngắt thật bị bỏ qua một lần: `BleLink` vẫn canh 3 giây.
  bool _isLate(Map<String, List<(int, double)>> m, String id, _LePipe pipe) {
    final l = m[id];
    if (l == null) return false;
    final now = _now;
    l.removeWhere((e) => now - e.$2 > staleDropMs);
    final i = l.indexWhere((e) => e.$1 < pipe._born);
    if (i >= 0) l.removeAt(i);
    if (l.isEmpty) m.remove(id);
    return i >= 0;
  }

  /// Android: cắt central [c], chờ tối đa [quickWait]; quá hạn thì ghi lại (sự kiện ngắt muộn không đóng ống mới).
  Future<void> _dropCentral(Central c, String id) async {
    try {
      await _p.disconnect(c).timeout(quickWait);
    } on TimeoutException {
      _markStale(_staleToCentral, id);
    } catch (_) {}
  }

  /// Khung central ghi vào `toPeripheral`: tới ống của central đó; chưa có ống thì giữ lại. Thư viện Darwin (6.2.1,
  /// `didReceiveWrite`) gộp các lần ghi tới cùng lúc thành một giá trị, chèn giá trị từng lần ở offset 0 (lần ghi
  /// không chờ phản hồi offset luôn 0): lần sau đứng trước. Tách theo độ dài đầu khung, Apple thì đảo lại cho đúng thứ
  /// tự ghi.
  void _onWrite(String id, Uint8List v) {
    final parts = splitWire(v);
    for (final f in _apple ? parts.reversed : parts) {
      final pipe = _toCentral[id];
      if (pipe != null) {
        pipe._deliver(f);
      } else if (_presence != null) {
        final q = _early.putIfAbsent(id, () => []);
        if (q.length < earlyCap) q.add(f);
      }
    }
  }

  /// Byte một khung theo độ dài ghi, báo thư viện trả (MTU trừ 3), trong khoảng ATT mặc định tới 512.
  static int _frame(int max) => max.clamp(20, 512);

  @override
  Future<void> serve(Uint8List Function() presence) async {
    _presence = presence;
    final presenceChar = GATTCharacteristic.mutable(
        uuid: kPresenceUuid,
        properties: [GATTCharacteristicProperty.read],
        permissions: [GATTCharacteristicPermission.read],
        descriptors: []);
    final rx = GATTCharacteristic.mutable(
        uuid: kToPeripheralUuid,
        properties: [GATTCharacteristicProperty.write, GATTCharacteristicProperty.writeWithoutResponse],
        permissions: [GATTCharacteristicPermission.write],
        descriptors: []);
    final tx = _tx = GATTCharacteristic.mutable(
        uuid: kToCentralUuid, properties: [GATTCharacteristicProperty.notify], permissions: [], descriptors: []);
    // Darwin giữ một chỗ chờ cho thêm dịch vụ và không báo lại khi gọi sai lúc (Bluetooth tắt): có hạn, quá thì ném
    // (sảnh báo lỗi, không treo)
    await _p.removeAllServices().timeout(quickWait);
    await _p.addService(GATTService(
            uuid: kServiceUuid, isPrimary: true, includedServices: [], characteristics: [presenceChar, rx, tx]))
        .timeout(quickWait);
  }

  @override
  Future<void> unserve() async {
    _presence = null;
    // đóng hẳn (Android cắt central), không chỉ thôi nghe
    final pipes = [..._toCentral.values];
    _toCentral.clear();
    _early.clear();
    await Future.wait([for (final s in pipes) s.close()]);
    if (_pm == null) return;
    await _quiet('removeAllServices', _p.removeAllServices);
  }

  /// Lệnh dừng của thư viện: có hạn [quickWait], hỏng hay quá hạn thì ghi log rồi đi tiếp.
  static Future<void> _quiet(String what, Future<void> Function() f) async {
    try {
      await f().timeout(quickWait);
    } catch (e) {
      debugPrint('LeRadio: $what: $e');
    }
  }

  @override
  Future<void> advertise(BleAdvert a) async {
    await _quiet('stopAdvertising', _p.stopAdvertising);
    // Apple chỉ phát tên và UUID dịch vụ: mã máy là tên 8 ký tự. Android: tên phát sóng là tên Bluetooth của điện
    // thoại (đặt là đổi tên máy người dùng), nên mã máy đi trong 6 byte dữ liệu hãng; cờ 3 + UUID 128 bit 18 + dữ liệu
    // hãng 10 = 31 byte, vừa gói phát sóng
    await _p.startAdvertising(Advertisement(
        name: _apple ? a.toName() : null,
        serviceUUIDs: [kServiceUuid],
        manufacturerSpecificData:
            _apple ? [] : [ManufacturerSpecificData(id: kManufacturerId, data: a.toManufacturer())]))
        .timeout(quickWait);
  }

  @override
  Future<void> stopAdvertise() async {
    if (_pm == null) return;
    await _quiet('stopAdvertising', _p.stopAdvertising);
  }

  /// Dò theo UUID dịch vụ; thư viện báo mọi gói (Apple: cho phép trùng; Android: độ trễ thấp): `BleDiscovery` cần gói
  /// đều đặn để giữ máy trong danh sách (im 4 giây là bỏ).
  @override
  Future<void> startScan() => _c.startDiscovery(serviceUUIDs: [kServiceUuid]).timeout(quickWait);

  @override
  Future<void> stopScan() async {
    if (_cm == null) return;
    await _quiet('stopDiscovery', _c.stopDiscovery);
  }

  /// Chạy [f] sau mọi thao tác đang chạy trên máy [id] (lỗi của thao tác trước không lan sang).
  Future<T> _one<T>(String id, Future<T> Function() f) {
    final run = (_ops[id] ?? Future<void>.value()).then((_) => f());
    final tail = run.then<void>((_) {}, onError: (Object _) {});
    _ops[id] = tail;
    unawaited(tail.whenComplete(() {
      if (identical(_ops[id], tail)) _ops.remove(id);
    }));
    return run;
  }

  /// [f] trong phần còn lại của hạn [budget] tính từ [sw].
  static Future<T> _within<T>(Future<T> f, Stopwatch sw, Duration budget) {
    final left = budget - sw.elapsed;
    return f.timeout(left.isNegative ? Duration.zero : left);
  }

  static GATTCharacteristic _char(List<GATTService> svcs, UUID id) =>
      svcs.firstWhere((s) => s.uuid == kServiceUuid).characteristics.firstWhere((c) => c.uuid == id);

  /// Ngắt [p], chờ tối đa [quickWait] (ngắt một máy chưa nối xong có thể không báo); quá hạn thì ghi lại, sự kiện
  /// ngắt tới muộn không đóng ống mới hơn tới máy đó.
  Future<void> _drop(Peripheral p) async {
    try {
      await _c.disconnect(p).timeout(quickWait);
    } on TimeoutException {
      _markStale(_staleToPeripheral, '${p.uuid}');
    } catch (_) {}
  }

  /// Nối tới [p] trong hạn; quá hạn hay hỏng thì ngắt (kết nối có thể xong muộn sau khi đã bỏ chờ) rồi ném lại lỗi.
  Future<void> _connect(Peripheral p, Stopwatch sw, Duration budget) async {
    try {
      await _within(_c.connect(p), sw, budget);
    } catch (_) {
      await _drop(p);
      rethrow;
    }
  }

  /// Nối nhanh, đọc hiện diện, ngắt; trọn lượt trong [readBudget]. Người gọi bỏ chờ sớm thì lượt này vẫn tự ngắt kết
  /// nối của nó. Máy đã có ống trận với máy này: đọc qua kết nối đó, xếp hàng chung với lần ghi của ống, không ngắt.
  @override
  Future<Uint8List> readPresence(Object handle) {
    final p = handle as Peripheral, id = '${p.uuid}';
    return _one(id, () async {
      final sw = Stopwatch()..start();
      final pipe = _toPeripheral[id];
      if (pipe != null) return _within(pipe._readPresence(), sw, readBudget);
      await _connect(p, sw, readBudget);
      try {
        final ch = _char(await _within(_c.discoverGATT(p), sw, readBudget), kPresenceUuid);
        return await _within(_c.readCharacteristic(p, ch), sw, readBudget);
      } finally {
        await _drop(p);
      }
    });
  }

  /// Nối làm central, xin MTU (Android), tìm dịch vụ, đọc độ dài ghi, đăng ký báo; trọn lượt trong [openBudget]. Hỏng
  /// thì ngắt rồi ném lỗi.
  @override
  Future<BlePipe> open(Object handle) {
    final p = handle as Peripheral, id = '${p.uuid}';
    return _one(id, () async {
      await _toPeripheral[id]?.close();
      final sw = Stopwatch()..start();
      await _connect(p, sw, openBudget);
      _CentralSide? pipe;
      try {
        if (_android) {
          // Android xin MTU 512 (spec mục 4); iPhone, Mac tự thương lượng lúc nối
          try {
            await _within(_c.requestMTU(p, mtu: 512), sw, openBudget);
          } catch (e) {
            debugPrint('LeRadio: requestMTU: $e');
          }
        }
        final svcs = await _within(_c.discoverGATT(p), sw, openBudget);
        final rx = _char(svcs, kToPeripheralUuid), tx = _char(svcs, kToCentralUuid);
        final presence = _char(svcs, kPresenceUuid);
        final max = await _within(
            _c.getMaximumWriteLength(p, type: GATTCharacteristicWriteType.withoutResponse), sw, openBudget);
        // ống có mặt trước khi đăng ký báo: khung báo đầu tiên không lạc
        final made = pipe = _toPeripheral[id] = _CentralSide(this, p, id, rx, tx, presence, _frame(max), ++_seq);
        await _within(_c.setCharacteristicNotifyState(p, tx, state: true), sw, openBudget);
        return made;
      } catch (_) {
        if (pipe != null) {
          if (identical(_toPeripheral[id], pipe)) _toPeripheral.remove(id);
          pipe._gone();
        }
        await _drop(p);
        rethrow;
      }
    });
  }
}

/// Một thao tác GATT xếp hàng trong ống: chạy, hay báo lỗi khi ống đóng trước.
class _Op {
  _Op(this.run, this.fail);

  final Future<void> Function() run;
  final void Function(Object e) fail;
}

/// Ống trận trên thư viện: khung nhận giữ lại tới khi `BleLink` nghe (luồng một người nghe); lần ghi (và lần đọc hiện
/// diện qua ống) xếp hàng, mỗi lúc một thao tác xuống thư viện; đóng thì mọi thao tác đang chờ báo lỗi ngay.
abstract class _LePipe implements BlePipe {
  _LePipe(this.maxFrame, this._born);

  @override
  final int maxFrame;

  /// Số thứ tự lúc sinh (so với lần ngắt quá hạn).
  final int _born;

  final _in = StreamController<Uint8List>();
  final _closed = Completer<void>();
  final _queue = Queue<_Op>();
  _Op? _cur;

  /// Một lần ghi xuống thư viện.
  Future<void> _send(Uint8List frame);

  bool get _isClosed => _closed.isCompleted;

  @override
  Stream<Uint8List> get frames => _in.stream;

  @override
  Future<void> get closed => _closed.future;

  @override
  Future<void> write(Uint8List frame) => _enqueue(() => _send(frame));

  /// Xếp [op] vào hàng; xong khi [op] xong, hay báo lỗi ngay khi ống đóng trước.
  Future<T> _enqueue<T>(Future<T> Function() op) {
    if (_isClosed) return Future.error(StateError('LeRadio: pipe closed'));
    final c = Completer<T>();
    _queue.add(_Op(() {
      Future<T> f;
      try {
        f = op();
      } catch (e, s) {
        f = Future.error(e, s);
      }
      return f.then((v) {
        if (!c.isCompleted) c.complete(v);
      }, onError: (Object e, StackTrace s) {
        if (!c.isCompleted) c.completeError(e, s);
      });
    }, (e) {
      if (!c.isCompleted) c.completeError(e);
    }));
    _pump();
    return c.future;
  }

  void _pump() {
    if (_cur != null || _queue.isEmpty || _isClosed) return;
    final o = _cur = _queue.removeFirst();
    unawaited(o.run().whenComplete(() {
      // ống đã đóng giữa chừng (thao tác đã báo lỗi): không chạy tiếp
      if (identical(_cur, o)) {
        _cur = null;
        _pump();
      }
    }));
  }

  void _deliver(Uint8List f) {
    if (!_isClosed) _in.add(f);
  }

  /// Ống chết (đầu kia đi, mất sóng, tự đóng): báo đóng, các lần ghi đang chờ báo lỗi, thôi nhận khung.
  void _gone() {
    if (_isClosed) return;
    _closed.complete();
    final e = StateError('LeRadio: pipe closed');
    _cur?.fail(e);
    _cur = null;
    for (final o in _queue) {
      o.fail(e);
    }
    _queue.clear();
    unawaited(_in.close());
  }
}

/// Ống trận phía central (máy này là chủ phòng): ghi không chờ phản hồi vào `toPeripheral`, nhận báo từ `toCentral`.
class _CentralSide extends _LePipe {
  _CentralSide(this._r, this._p, this._id, this._rx, this._tx, this._presenceChar, super.maxFrame, super._born);

  final LeRadio _r;
  final Peripheral _p;
  final String _id;
  final GATTCharacteristic _rx, _tx, _presenceChar;

  @override
  Future<void> _send(Uint8List frame) =>
      _r._c.writeCharacteristic(_p, _rx, value: frame, type: GATTCharacteristicWriteType.withoutResponse);

  /// Đọc hiện diện qua kết nối trận, xếp hàng sau lần ghi đang chờ.
  Future<Uint8List> _readPresence() => _enqueue(() => _r._c.readCharacteristic(_p, _presenceChar));

  @override
  Future<void> close() async {
    if (_isClosed) return;
    if (identical(_r._toPeripheral[_id], this)) _r._toPeripheral.remove(_id);
    _gone();
    // thôi đăng ký báo trước khi ngắt: peripheral (Apple không có sự kiện ngắt) luôn nhận "thôi đăng ký", đóng ống bên
    // đó, không đợi canh 3 giây; có hạn (kết nối có thể đã chết)
    try {
      await _r._c.setCharacteristicNotifyState(_p, _tx, state: false).timeout(LeRadio.unsubscribeWait);
    } catch (_) {}
    await _r._drop(_p);
  }
}

/// Ống trận phía peripheral (máy này là khách): báo qua `toCentral` tới đúng central đó, nhận ghi vào `toPeripheral`.
/// Peripheral Apple không cắt được kết nối của central: đóng là thôi gửi; khung chào đóng (BleLink) báo central tự
/// ngắt. Android cắt được: cắt luôn.
class _PeripheralSide extends _LePipe {
  _PeripheralSide(this._r, this._central, this._id, super.maxFrame, super._born);

  final LeRadio _r;
  final Central _central;
  final String _id;

  @override
  Future<void> _send(Uint8List frame) {
    final tx = _r._tx;
    if (tx == null) return Future.error(StateError('LeRadio: not serving'));
    return _r._p.notifyCharacteristic(_central, tx, value: frame);
  }

  @override
  Future<void> close() async {
    if (_isClosed) return;
    if (identical(_r._toCentral[_id], this)) _r._toCentral.remove(_id);
    _gone();
    if (_r._android) await _r._dropCentral(_central, _id);
  }
}
