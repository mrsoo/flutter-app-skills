// tool/ble_probe_main.dart
// Bản thử BLE (spec Bluetooth mục 7.1), không phải game; dựng riêng bằng `-t tool/ble_probe_main.dart`.
//
// Hai máy cùng chạy: vừa phát vừa dò. 10 giây đầu đếm gói phát sóng của máy kia (5 giây dò liên tục, 5 giây dò lại).
// Rồi một máy làm central nối vào máy kia và chạy các chế độ trong [kModes] (mỗi chế độ [kRunSeconds] giây), hướng A:
// central ghi không chờ phản hồi tới peripheral (đúng hướng ảnh trận vì chủ phòng là central). Bên nhận ghép đủ mảnh
// thì trả một gói vọng (số thứ tự, giờ tạo ảnh), bên gửi đo tuổi ảnh khứ hồi; hết lượt hai bên đối số ảnh ra tỉ lệ mất.
//
// Chế độ "gated" là mới-nhất-thắng: chỉ cho tối đa [kAhead] ảnh đang bay (đã giao cho sóng, chưa có gói vọng); ảnh mới
// tới khi đường còn bận thì đè ảnh đang chờ (ảnh cũ bỏ, đếm `stale`). Cần vì Darwin ghi không chờ phản hồi xong ngay,
// không xét `canSendWriteWithoutResponse`: hàng chờ dồn trong CoreBluetooth, phía Dart không thấy. Chế độ "free" bắn
// thẳng như bản đầu để đối chiếu.
//
// Kết quả in dòng `PROBE ...`, ghi vào `<tmp>/ble_probe.log` ở cả hai máy (dòng RESULT gửi sang máy kia ghi luôn).
// Vai (`--dart-define=PROBE_ROLE=`): central | peripheral | auto (mặc định). Máy auto thấy máy vai p thì nối làm
// central, thấy máy vai c thì chờ; hai máy auto thì máy có tên nhỏ hơn làm central.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:flutter/material.dart';

final kProbeService = UUID.fromString('0b1ade10-7c3e-4a52-9d6f-2e8a41c5b7d0');
final kProbeRx = UUID.fromString('0b1ade12-7c3e-4a52-9d6f-2e8a41c5b7d0');
final kProbeTx = UUID.fromString('0b1ade13-7c3e-4a52-9d6f-2e8a41c5b7d0');

const kRole = String.fromEnvironment('PROBE_ROLE', defaultValue: 'auto');
const kRunSeconds = 15, kAhead = 1;

/// Chế độ đo: cỡ ảnh (byte), nhịp (ảnh mỗi giây), có hãm mới-nhất-thắng không. 160 byte: ảnh gọn (khớp, kiếm, mũ,
/// vị trí lượng tử int16); 370 byte: ảnh UDP hiện tại (`encodeShot`).
const kModes = [(160, 20, true), (160, 30, true), (370, 20, true), (370, 30, true), (160, 30, false)];

void main() => runApp(const ProbeApp());

class ProbeApp extends StatefulWidget {
  const ProbeApp({super.key});

  @override
  State<ProbeApp> createState() => _ProbeAppState();
}

class _ProbeAppState extends State<ProbeApp> {
  final probe = Probe();

  @override
  void initState() {
    super.initState();
    // lỗi ở bất kỳ bước nào cũng ghi ra log, không chết im
    unawaited(probe.start().catchError((Object e) => probe.log('start FAILED: $e')));
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: SafeArea(
        child: ValueListenableBuilder<List<String>>(
          valueListenable: probe.lines,
          builder: (_, lines, _) => ListView(
            padding: const EdgeInsets.all(12),
            children: [for (final s in lines.reversed) Text(s, style: const TextStyle(fontSize: 13))],
          ),
        ),
      ),
    ),
  );
}

/// Loại khung thử: ảnh, gói vọng, lệnh (JSON), trả lời (JSON).
enum PK { shot, echo, cmd, report }

/// Chia [data] thành khung ≤ [maxFrame] byte: loại (1), số thứ tự (4), mảnh thứ (1), số mảnh (1), dữ liệu.
List<Uint8List> split(PK k, int seq, Uint8List data, int maxFrame) {
  final room = maxFrame - 7, parts = math.max(1, (data.length + room - 1) ~/ room);
  return [
    for (var i = 0; i < parts; i++)
      (BytesBuilder()
            ..addByte(k.index)
            ..add((ByteData(4)..setUint32(0, seq)).buffer.asUint8List())
            ..addByte(i)
            ..addByte(parts)
            ..add(data.sublist(i * room, math.min(data.length, (i + 1) * room))))
          .takeBytes(),
  ];
}

/// Ghép mảnh theo (loại, số thứ tự); đủ mảnh thì trả (loại, số thứ tự, dữ liệu).
class Asm {
  final _m = <(int, int), List<Uint8List?>>{};

  (PK, int, Uint8List)? add(Uint8List f) {
    if (f.length < 7 || f[0] >= PK.values.length) return null;
    final k = f[0], seq = ByteData.sublistView(f, 1, 5).getUint32(0), i = f[5], n = f[6];
    if (n == 0 || i >= n) return null;
    final got = _m.putIfAbsent((k, seq), () => List<Uint8List?>.filled(n, null));
    if (got.length != n) return null;
    got[i] = f.sublist(7);
    if (got.any((p) => p == null)) return null;
    _m.remove((k, seq));
    // mảnh mồ côi của ảnh mất: dọn bớt
    while (_m.length > 64) {
      _m.remove(_m.keys.first);
    }
    return (PK.values[k], seq, Uint8List.fromList([for (final p in got) ...p!]));
  }
}

/// Gửi khung qua [write], tối đa [window] lần ghi chưa xong cùng lúc (1: chờ từng lần như BleLink mặc định).
class Sender {
  Sender(this.write);

  final Future<void> Function(Uint8List f) write;
  int window = 1, _busy = 0;
  final _q = <Uint8List>[];

  int get queued => _q.length;

  void add(Iterable<Uint8List> frames) {
    _q.addAll(frames);
    _pump();
  }

  void _pump() {
    while (_busy < window && _q.isNotEmpty) {
      _busy++;
      write(_q.removeAt(0)).catchError((Object e) => debugPrint('PROBE write error $e')).whenComplete(() {
        _busy--;
        _pump();
      });
    }
  }
}

class Probe {
  final lines = ValueNotifier<List<String>>(const []);
  final cm = CentralManager(), pm = PeripheralManager();
  final _clock = Stopwatch()..start();
  final _asm = Asm();
  final name = 'P${kRole[0]}${math.Random().nextInt(9000) + 1000}';
  final _log = File('${Directory.systemTemp.path}/ble_probe.log');

  double get now => _clock.elapsedMicroseconds / 1000;

  // máy kia thấy qua sóng phát
  Peripheral? _peer;
  String? _peerName;
  int _sightings = 0;

  // vai peripheral
  late final GATTCharacteristic _rxChar, _txChar;

  // đường gửi hiện tại (central: ghi; peripheral: báo)
  Sender? _out;
  int _maxFrame = 20, _msgSeq = 0;

  // lượt đo
  int _gen = 0, _sent = 0, _stale = 0, _expired = 0, _got = 0, _maxQueue = 0, _maxFlight = 0, _shotSeq = 0;
  int _flightSum = 0, _flightTicks = 0;
  final _rtts = <double>[];
  // ảnh đang bay: số thứ tự → giờ giao cho sóng; ảnh đang chờ (mới nhất) khi đường bận
  final _flight = <int, double>{};
  Uint8List? _pending;
  int _pendingSeq = 0;
  Completer<Map<String, Object?>>? _reply;

  void log(String s) {
    final line = '${(now / 1000).toStringAsFixed(1)}s $s';
    debugPrint('PROBE $line');
    lines.value = [...lines.value, line];
    try {
      _log.writeAsStringSync('$line\n', mode: FileMode.append);
    } catch (_) {}
  }

  Future<void> _waitOn(String who, BluetoothLowEnergyState Function() state, Stream<BluetoothLowEnergyState> s) async {
    if (state() != BluetoothLowEnergyState.poweredOn) {
      log('$who state ${state()}: waiting (tap Allow Bluetooth)');
      try {
        // lần đầu phải chờ người bấm Cho phép Bluetooth: chờ tới 5 phút
        await s.firstWhere((x) => x == BluetoothLowEnergyState.poweredOn).timeout(const Duration(minutes: 5));
      } on TimeoutException {
        log('$who state stays ${state()}');
      }
    }
    log('$who state ${state()}');
  }

  Future<void> start() async {
    try {
      if (_log.existsSync()) _log.deleteSync();
    } catch (_) {}
    log('probe $name role $kRole on ${Platform.operatingSystem} ${Platform.operatingSystemVersion}');
    if (Platform.isAndroid) {
      try {
        await cm.authorize();
        await pm.authorize();
      } catch (e) {
        log('authorize: $e');
      }
    }
    await _waitOn('central', () => cm.state, cm.stateChanged.map((e) => e.state));
    await _waitOn('peripheral', () => pm.state, pm.stateChanged.map((e) => e.state));
    await _serve();
    try {
      await pm.startAdvertising(Advertisement(name: name, serviceUUIDs: [kProbeService]));
      log('advertising ok');
    } catch (e) {
      log('advertising FAILED: $e');
    }
    cm.discovered.listen((e) {
      final n = e.advertisement.name ?? '';
      if (!n.startsWith('P') || n == name) return;
      _sightings++;
      _peerName = n;
      _peer = e.peripheral;
    });
    cm.characteristicNotified.listen((e) {
      if (e.characteristic.uuid == kProbeTx) _onFrame(e.value);
    });
    cm.connectionStateChanged.listen((e) => log('central link ${e.state}'));
    // Darwin không có connectionStateChanged phía peripheral (ném UnsupportedError)
    if (Platform.isAndroid) pm.connectionStateChanged.listen((e) => log('peripheral link ${e.state}'));
    await cm.startDiscovery(serviceUUIDs: [kProbeService]);
    log('scanning ok while advertising');
    await Future<void>.delayed(const Duration(seconds: 5));
    log('SIGHTINGS continuous scan: $_sightings in 5 s (peer $_peerName)');
    _sightings = 0;
    for (var i = 0; i < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2500));
      await cm.stopDiscovery();
      await cm.startDiscovery(serviceUUIDs: [kProbeService]);
    }
    log('SIGHTINGS restart every 2.5 s: $_sightings in 5 s');
    if (_iAmCentral) {
      try {
        await _connect();
      } catch (e) {
        log('central FAILED: $e');
      }
    } else {
      log('waiting as peripheral');
    }
  }

  bool get _iAmCentral {
    final p = _peerName;
    if (p == null || kRole == 'peripheral') return false;
    if (kRole == 'central') return true;
    return p[1] == 'p' || (p[1] == 'a' && name.compareTo(p) < 0);
  }

  Future<void> _serve() async {
    _rxChar = GATTCharacteristic.mutable(
        uuid: kProbeRx,
        properties: [GATTCharacteristicProperty.write, GATTCharacteristicProperty.writeWithoutResponse],
        permissions: [GATTCharacteristicPermission.write],
        descriptors: []);
    _txChar = GATTCharacteristic.mutable(
        uuid: kProbeTx, properties: [GATTCharacteristicProperty.notify], permissions: [], descriptors: []);
    await pm.removeAllServices();
    await pm.addService(
        GATTService(uuid: kProbeService, isPrimary: true, includedServices: [], characteristics: [_rxChar, _txChar]));
    pm.characteristicWriteRequested.listen((e) async {
      if (e.characteristic.uuid == kProbeRx) _onFrame(e.request.value);
      // ghi không chờ phản hồi: có nền tảng không nhận lời trả, bỏ qua lỗi
      try {
        await pm.respondWriteRequest(e.request);
      } catch (_) {}
    });
    pm.characteristicNotifyStateChanged.listen((e) async {
      if (e.characteristic.uuid != kProbeTx) return;
      if (!e.state) {
        log('peripheral: central unsubscribed');
        return;
      }
      _maxFrame = await pm.getMaximumNotifyLength(e.central);
      log('peripheral: central subscribed, max notify $_maxFrame (MTU ${_maxFrame + 3})');
      _out = Sender((f) => pm.notifyCharacteristic(e.central, _txChar, value: f));
    });
    log('GATT service added');
  }

  Future<void> _connect() async {
    final p = _peer!;
    await cm.connect(p);
    if (Platform.isAndroid) {
      try {
        await cm.requestMTU(p, mtu: 512);
      } catch (e) {
        log('requestMTU: $e');
      }
    }
    final svc = (await cm.discoverGATT(p)).firstWhere((s) => s.uuid == kProbeService);
    final rx = svc.characteristics.firstWhere((c) => c.uuid == kProbeRx);
    final tx = svc.characteristics.firstWhere((c) => c.uuid == kProbeTx);
    await cm.setCharacteristicNotifyState(p, tx, state: true);
    _maxFrame = await cm.getMaximumWriteLength(p, type: GATTCharacteristicWriteType.withoutResponse);
    log('central: connected to $_peerName, max write $_maxFrame (MTU ${_maxFrame + 3})');
    _out = Sender((f) => cm.writeCharacteristic(p, rx, value: f, type: GATTCharacteristicWriteType.withoutResponse));
    _sightings = 0;
    final t0 = now;
    for (final (bytes, hz, gated) in kModes) {
      await _runA(bytes, hz, gated);
    }
    log('SIGHTINGS of peer while connected: $_sightings in ${((now - t0) / 1000).toStringAsFixed(0)} s');
    _sendJson(PK.cmd, {'op': 'done'});
    log('ALL DONE');
  }

  void _send(PK k, int seq, Uint8List data) {
    final o = _out;
    if (o == null) return;
    o.add(split(k, seq, data, _maxFrame));
    _maxQueue = math.max(_maxQueue, o.queued);
  }

  void _sendJson(PK k, Map<String, Object?> m) => _send(k, _msgSeq++, utf8.encode(jsonEncode(m)));

  Future<Map<String, Object?>> _ask(Map<String, Object?> m) {
    final r = _reply = Completer<Map<String, Object?>>();
    _sendJson(PK.cmd, m);
    return r.future.timeout(const Duration(seconds: 5), onTimeout: () => {'got': -1});
  }

  /// Giao một ảnh cho sóng và ghi nó vào danh sách đang bay.
  void _launch(int seq, Uint8List b) {
    _flight[seq] = now;
    _send(PK.shot, seq, b);
    _sent++;
  }

  /// Gói vọng về: ảnh ra khỏi danh sách đang bay; có ảnh chờ thì giao luôn (mới nhất thắng).
  void _landed(int seq) {
    if (_flight.remove(seq) == null) return;
    _flushPending();
  }

  void _flushPending() {
    final b = _pending;
    if (b == null || _flight.length >= kAhead) return;
    _pending = null;
    _launch(_pendingSeq, b);
  }

  /// Bắn ảnh [bytes] byte, [hz] lần mỗi giây trong [kRunSeconds] giây; [gated]: mới-nhất-thắng, tối đa [kAhead] ảnh
  /// đang bay.
  Future<void> _blast(int bytes, int hz, bool gated) async {
    _gen = _sent = _stale = _expired = _maxQueue = _maxFlight = _flightSum = _flightTicks = 0;
    _rtts.clear();
    _flight.clear();
    _pending = null;
    final end = now + kRunSeconds * 1000;
    var next = now;
    while (now < end) {
      final t = now;
      if (t >= next) {
        // ảnh bay quá 300 ms chưa có gói vọng: coi như mất, nhả chỗ
        _flight.removeWhere((_, at) {
          final old = t - at > 300;
          if (old) _expired++;
          return old;
        });
        final b = Uint8List(bytes);
        ByteData.sublistView(b)
          ..setUint32(0, _shotSeq)
          ..setFloat64(4, t);
        _gen++;
        if (!gated || _flight.length < kAhead) {
          _launch(_shotSeq, b);
        } else {
          if (_pending != null) _stale++;
          _pending = b;
          _pendingSeq = _shotSeq;
        }
        _shotSeq++;
        _maxFlight = math.max(_maxFlight, _flight.length);
        _flightSum += _flight.length;
        _flightTicks++;
        next += 1000 / hz;
      }
      _flushPending();
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    if (_pending != null) _stale++;
    _pending = null;
    // chờ ảnh cuối và gói vọng
    await Future<void>.delayed(const Duration(seconds: 1));
  }

  Future<void> _runA(int bytes, int hz, bool gated) async {
    _sendJson(PK.cmd, {'op': 'reset'});
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await _blast(bytes, hz, gated);
    final rep = await _ask({'op': 'count?'});
    _result(bytes, hz, gated, rep['got']! as int);
  }

  void _result(int bytes, int hz, bool gated, int got) {
    final r = [..._rtts]..sort();
    double pct(double q) => r.isEmpty ? double.nan : r[math.min(r.length - 1, (q * r.length).floor())];
    String f(double v) => v.toStringAsFixed(1);
    String pc(double v) => '${(v * 100).toStringAsFixed(1)}%';
    final linkLoss = _sent == 0 ? 1.0 : 1 - got / _sent, freshLoss = _gen == 0 ? 1.0 : 1 - got / _gen;
    final line = 'A ${bytes}B@${hz}Hz ${gated ? 'gated' : 'free'} mtu=${_maxFrame + 3} gen=$_gen sent=$_sent '
        'stale=$_stale expired=$_expired got=$got linkLoss=${pc(linkLoss)} shotLoss=${pc(freshLoss)} '
        'age p50=${f(pct(.5))} p95=${f(pct(.95))} p99=${f(pct(.99))} ms (one-way p50~${f(pct(.5) / 2)} '
        'p99~${f(pct(.99) / 2)} ms) samples=${r.length} maxQueue=$_maxQueue maxFlight=$_maxFlight '
        'meanFlight=${f(_flightTicks == 0 ? 0 : _flightSum / _flightTicks)}';
    log('RESULT $line');
    _sendJson(PK.cmd, {'op': 'result', 'line': line});
  }

  void _onFrame(Uint8List f) {
    final r = _asm.add(f);
    if (r == null) return;
    final (k, seq, data) = r;
    switch (k) {
      case PK.shot:
        _got++;
        _send(PK.echo, seq, Uint8List.sublistView(data, 0, 12));
      case PK.echo:
        // tuổi ảnh: từ lúc tạo ảnh (giờ trong ảnh) tới khi gói vọng về, gồm cả lúc chờ đường rảnh
        _rtts.add(now - ByteData.sublistView(data).getFloat64(4));
        _landed(seq);
      case PK.report:
        final r = _reply;
        if (r != null && !r.isCompleted) r.complete((jsonDecode(utf8.decode(data)) as Map).cast<String, Object?>());
      case PK.cmd:
        final m = (jsonDecode(utf8.decode(data)) as Map).cast<String, Object?>();
        switch (m['op']) {
          case 'reset':
            _got = 0;
          case 'count?':
            _sendJson(PK.report, {'got': _got});
          case 'result':
            log('RESULT (peer) ${m['line']}');
          case 'done':
            log('ALL DONE (peer)');
        }
    }
  }
}
