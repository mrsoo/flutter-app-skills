// test/ble_radio_le_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/net/ble_advert.dart';
import 'package:one_blade/net/ble_channel.dart';
import 'package:one_blade/net/ble_frame.dart';
import 'package:one_blade/net/ble_link.dart';
import 'package:one_blade/net/ble_radio.dart';
import 'package:one_blade/net/ble_radio_le.dart';
import 'package:one_blade/net/ble_transport.dart';
import 'package:one_blade/net/protocol.dart';

/// `LeRadio` trên bộ quản lý giả (thay thư viện): gọi thư viện đúng cách, ống xếp hàng lần ghi, không tương lai nào
/// treo, hạn giờ nối, đọc. Máy thật: Task 10.
class Peer implements Peripheral, Central {
  Peer(this.n);

  final int n;

  @override
  UUID get uuid => UUID.fromString('00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}');
}

class ReadReq implements GATTReadRequest {
  ReadReq(this.offset);

  @override
  final int offset;
}

class WriteReq implements GATTWriteRequest {
  WriteReq(this.value);

  @override
  int get offset => 0;

  @override
  final Uint8List value;
}

GATTCharacteristic char(UUID u) =>
    GATTCharacteristic.mutable(uuid: u, properties: [], permissions: [], descriptors: []);

final services = [
  GATTService(
      uuid: kServiceUuid,
      isPrimary: true,
      includedServices: [],
      characteristics: [char(kPresenceUuid), char(kToPeripheralUuid), char(kToCentralUuid)]),
];

class FakeCentral implements CentralManager {
  @override
  BluetoothLowEnergyState state = BluetoothLowEnergyState.poweredOn;
  final stateCtl = StreamController<BluetoothLowEnergyStateChangedEventArgs>.broadcast(sync: true);
  final discoveredCtl = StreamController<DiscoveredEventArgs>.broadcast(sync: true);
  final notifiedCtl = StreamController<GATTCharacteristicNotifiedEventArgs>.broadcast(sync: true);
  final connCtl = StreamController<PeripheralConnectionStateChangedEventArgs>.broadcast(sync: true);
  final calls = <String>[];
  final writes = <Uint8List>[];

  /// Nối chờ tới khi xong (null: xong ngay).
  Completer<void>? connectGate;

  /// Tìm dịch vụ chờ tới khi xong (null: xong ngay).
  Completer<void>? discoverGate;

  /// Mỗi lần ghi trả tương lai này (null: xong ngay).
  Future<void> Function(Uint8List v)? writeImpl;
  int maxWrite = 182;
  Uint8List presence = Uint8List.fromList([1, 2, 3]);

  @override
  Stream<BluetoothLowEnergyStateChangedEventArgs> get stateChanged => stateCtl.stream;
  @override
  Stream<DiscoveredEventArgs> get discovered => discoveredCtl.stream;
  @override
  Stream<GATTCharacteristicNotifiedEventArgs> get characteristicNotified => notifiedCtl.stream;
  @override
  Stream<PeripheralConnectionStateChangedEventArgs> get connectionStateChanged => connCtl.stream;

  /// Thư viện không trả lời (Darwin gọi sai lúc, Bluetooth tắt): dò, thôi dò treo mãi.
  bool hang = false;

  /// Ngắt chờ tới khi xong (null: xong ngay).
  Completer<void>? disconnectGate;

  @override
  Future<void> startDiscovery({List<UUID>? serviceUUIDs}) async {
    calls.add('scan $serviceUUIDs');
    if (hang) await Completer<void>().future;
  }

  @override
  Future<void> stopDiscovery() async {
    calls.add('stopScan');
    if (hang) await Completer<void>().future;
  }
  @override
  Future<void> connect(Peripheral peripheral) async {
    calls.add('connect');
    await connectGate?.future;
  }

  @override
  Future<void> disconnect(Peripheral peripheral) async {
    calls.add('disconnect');
    await disconnectGate?.future;
  }

  @override
  Future<int> requestMTU(Peripheral peripheral, {required int mtu}) async {
    calls.add('mtu $mtu');
    return mtu;
  }

  @override
  Future<List<GATTService>> discoverGATT(Peripheral peripheral) async {
    calls.add('discover');
    await discoverGate?.future;
    return services;
  }

  @override
  Future<Uint8List> readCharacteristic(Peripheral peripheral, GATTCharacteristic characteristic) async {
    calls.add('read ${characteristic.uuid}');
    return presence;
  }

  @override
  Future<int> getMaximumWriteLength(Peripheral peripheral, {required GATTCharacteristicWriteType type}) async {
    calls.add('maxWrite $type');
    return maxWrite;
  }

  @override
  Future<void> setCharacteristicNotifyState(Peripheral peripheral, GATTCharacteristic characteristic,
      {required bool state}) async =>
      calls.add('notify ${characteristic.uuid} $state');

  @override
  Future<void> writeCharacteristic(Peripheral peripheral, GATTCharacteristic characteristic,
      {required Uint8List value, required GATTCharacteristicWriteType type}) {
    calls.add('write ${characteristic.uuid} $type');
    writes.add(value);
    return writeImpl?.call(value) ?? Future.value();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakePeripheral implements PeripheralManager {
  FakePeripheral({this.apple = true});

  final bool apple;
  @override
  BluetoothLowEnergyState state = BluetoothLowEnergyState.poweredOn;
  final stateCtl = StreamController<BluetoothLowEnergyStateChangedEventArgs>.broadcast(sync: true);
  final readCtl = StreamController<GATTCharacteristicReadRequestedEventArgs>.broadcast(sync: true);
  final writeCtl = StreamController<GATTCharacteristicWriteRequestedEventArgs>.broadcast(sync: true);
  final subCtl = StreamController<GATTCharacteristicNotifyStateChangedEventArgs>.broadcast(sync: true);
  final connCtl = StreamController<CentralConnectionStateChangedEventArgs>.broadcast(sync: true);
  final calls = <String>[];
  final adverts = <Advertisement>[];
  final replies = <Uint8List>[];
  final notified = <Uint8List>[];
  final added = <GATTService>[];
  Future<void> Function(Uint8List v)? notifyImpl;
  int maxNotify = 182;

  /// Thư viện không trả lời: thêm dịch vụ, phát, thôi phát treo mãi.
  bool hang = false;

  /// Hỏi độ dài báo: chờ tới khi xong (null: xong ngay); hỏng chừng này lần đầu.
  Completer<void>? notifyLenGate;
  int notifyLenFails = 0;

  /// Ngắt central (Android) chờ tới khi xong (null: xong ngay).
  Completer<void>? disconnectGate;

  Future<void> _maybeHang() async {
    if (hang) await Completer<void>().future;
  }

  @override
  Stream<BluetoothLowEnergyStateChangedEventArgs> get stateChanged => stateCtl.stream;
  @override
  Stream<GATTCharacteristicReadRequestedEventArgs> get characteristicReadRequested => readCtl.stream;
  @override
  Stream<GATTCharacteristicWriteRequestedEventArgs> get characteristicWriteRequested => writeCtl.stream;
  @override
  Stream<GATTCharacteristicNotifyStateChangedEventArgs> get characteristicNotifyStateChanged => subCtl.stream;

  /// Như thư viện: Darwin không có sự kiện nối ngắt phía peripheral (ném lỗi).
  @override
  Stream<CentralConnectionStateChangedEventArgs> get connectionStateChanged =>
      apple ? throw UnsupportedError('connectionStateChanged is not supported on Darwin.') : connCtl.stream;

  @override
  Future<void> disconnect(Central central) async {
    if (apple) throw UnsupportedError('disconnect is not supported on Darwin.');
    calls.add('disconnect');
    await disconnectGate?.future;
  }

  @override
  Future<void> removeAllServices() async {
    calls.add('removeAll');
    await _maybeHang();
  }

  @override
  Future<void> addService(GATTService service) async {
    added.add(service);
    await _maybeHang();
  }

  @override
  Future<void> startAdvertising(Advertisement advertisement) async {
    adverts.add(advertisement);
    await _maybeHang();
  }

  @override
  Future<void> stopAdvertising() async {
    calls.add('stopAdvertising');
    await _maybeHang();
  }

  @override
  Future<int> getMaximumNotifyLength(Central central) async {
    await notifyLenGate?.future;
    if (notifyLenFails > 0) {
      notifyLenFails--;
      throw StateError('no MTU');
    }
    return maxNotify;
  }
  @override
  Future<void> respondReadRequestWithValue(GATTReadRequest request, {required Uint8List value}) async =>
      replies.add(value);
  @override
  Future<void> respondWriteRequest(GATTWriteRequest request) async {}
  @override
  Future<void> notifyCharacteristic(Central central, GATTCharacteristic characteristic,
      {required Uint8List value}) {
    notified.add(value);
    return notifyImpl?.call(value) ?? Future.value();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Một máy: radio thật trên bộ quản lý giả.
class Rig {
  Rig({bool apple = true, this.sdk = 0, this.permitted = true, this.locationOn = true})
    : c = FakeCentral(),
      p = FakePeripheral(apple: apple) {
    radio = LeRadio(
        central: () {
          made++;
          return c;
        },
        peripheral: () {
          made++;
          return p;
        },
        apple: apple,
        android: !apple,
        sdk: () async => sdk,
        permissions: () async => permitted,
        location: () async => locationOn);
  }

  final FakeCentral c;
  final FakePeripheral p;
  final int sdk;
  final bool permitted, locationOn;
  late final LeRadio radio;
  int made = 0;

  Future<void> up() async {
    expect(await radio.ready(), isNull);
    await radio.serve(() => Uint8List.fromList(List.generate(10, (i) => i)));
  }

  /// Central [who] đăng ký báo `toCentral`: ống đến.
  Future<BlePipe> subscribe(Peer who) async {
    final got = radio.accepted.first;
    p.subCtl.add(GATTCharacteristicNotifyStateChangedEventArgs(who, char(kToCentralUuid), true));
    return got;
  }
}

Uint8List b(List<int> v) => Uint8List.fromList(v);

void main() {
  group('ready', () {
    test('Apple: bật cả hai vai thì chạy được; tắt, chưa cấp quyền, không hỗ trợ thì báo đúng lý do', () async {
      expect(await Rig().radio.ready(), isNull);
      final off = Rig()..c.state = BluetoothLowEnergyState.poweredOff;
      expect(await off.radio.ready(), BleBlock.off);
      final denied = Rig()..p.state = BluetoothLowEnergyState.unauthorized;
      expect(await denied.radio.ready(), BleBlock.denied);
      final none = Rig()..c.state = BluetoothLowEnergyState.unsupported;
      expect(await none.radio.ready(), BleBlock.unsupported);
    });

    test('Apple: trạng thái "chưa biết" (chờ người dùng trả lời quyền) thì chờ trạng thái thật', () async {
      final r = Rig()
        ..c.state = BluetoothLowEnergyState.unknown
        ..p.state = BluetoothLowEnergyState.unknown;
      var done = false;
      final f = r.radio.ready().then((v) {
        done = true;
        return v;
      });
      await pumpEventQueue();
      expect(done, isFalse);
      r.c.state = BluetoothLowEnergyState.poweredOn;
      r.c.stateCtl.add(BluetoothLowEnergyStateChangedEventArgs(BluetoothLowEnergyState.poweredOn));
      await pumpEventQueue();
      r.p.stateCtl.add(BluetoothLowEnergyStateChangedEventArgs(BluetoothLowEnergyState.unauthorized));
      expect(await f, BleBlock.denied);
    });

    test('Apple: không nghe sự kiện nối ngắt phía peripheral (thư viện ném lỗi trên Darwin)', () async {
      await Rig().up();
    });

    test('nền tảng không có bản thư viện (tạo bộ quản lý ném lỗi): không hỗ trợ, không ném', () async {
      final r = LeRadio(central: () => throw UnimplementedError('no BLE'), apple: true, android: false);
      expect(await r.ready(), BleBlock.unsupported);
    });

    test('Android: thiếu quyền thì báo chặn mà không tạo bộ quản lý; 12 trở lên "Thiết bị lân cận", 11 trở xuống vị '
        'trí; 11 trở xuống tắt định vị thì báo bật định vị', () async {
      final a12 = Rig(apple: false, sdk: 33, permitted: false);
      expect(await a12.radio.ready(), BleBlock.denied);
      expect(a12.made, 0);
      final a11 = Rig(apple: false, sdk: 30, permitted: false);
      expect(await a11.radio.ready(), BleBlock.locationDenied);
      expect(await Rig(apple: false, sdk: 29, locationOn: false).radio.ready(), BleBlock.locationOff);
      // 12 trở lên không cần định vị
      expect(await Rig(apple: false, sdk: 31, locationOn: false).radio.ready(), isNull);
      final off = Rig(apple: false, sdk: 33)..p.state = BluetoothLowEnergyState.poweredOff;
      expect(await off.radio.ready(), BleBlock.off);
    });
  });

  group('dò, phát', () {
    test('thấy gói phát sóng: Apple theo tên 8 ký tự, Android theo dữ liệu hãng; gói lạ bỏ qua', () async {
      final r = Rig();
      await r.up();
      final seen = <BleSighting>[];
      r.radio.sightings.listen(seen.add);
      const a = BleAdvert(12345, 7);
      r.c.discoveredCtl
        ..add(DiscoveredEventArgs(Peer(1), -50, Advertisement(name: a.toName(), serviceUUIDs: [kServiceUuid])))
        ..add(DiscoveredEventArgs(
            Peer(2),
            -50,
            Advertisement(
                serviceUUIDs: [kServiceUuid],
                manufacturerSpecificData: [ManufacturerSpecificData(id: kManufacturerId, data: a.toManufacturer())])))
        ..add(DiscoveredEventArgs(Peer(3), -50, Advertisement(name: 'iPhone của An')))
        ..add(DiscoveredEventArgs(
            Peer(4),
            -50,
            Advertisement(
                manufacturerSpecificData: [ManufacturerSpecificData(id: 0x004C, data: a.toManufacturer())])));
      await pumpEventQueue();
      expect(seen.map((s) => (s.advert, (s.handle as Peer).n)), [(a, 1), (a, 2)]);
    });

    test('dò theo UUID dịch vụ, liên tục (Apple không dò lại: thư viện cho phép gói trùng)', () async {
      final r = Rig();
      await r.up();
      await r.radio.startScan();
      expect(r.c.calls.last, 'scan [$kServiceUuid]');
      expect(r.radio.rescans, isFalse);
      expect(LeRadio.appleRescan, isFalse);
    });

    test('phát: Apple tên 8 ký tự, không dữ liệu hãng; Android dữ liệu hãng 6 byte, không tên (không đổi tên máy)',
        () async {
      const a = BleAdvert(999, 3);
      final apple = Rig();
      await apple.up();
      await apple.radio.advertise(a);
      final x = apple.p.adverts.single;
      expect(x.name, a.toName());
      expect(x.serviceUUIDs, [kServiceUuid]);
      expect(x.manufacturerSpecificData, isEmpty);
      final android = Rig(apple: false, sdk: 34);
      await android.up();
      await android.radio.advertise(a);
      final y = android.p.adverts.single;
      expect(y.name, isNull);
      expect(y.serviceUUIDs, [kServiceUuid]);
      expect(y.manufacturerSpecificData.single.id, kManufacturerId);
      expect(y.manufacturerSpecificData.single.data, a.toManufacturer());
    });

    test('máy chủ GATT: một dịch vụ ba đặc tính; đọc hiện diện theo offset', () async {
      final r = Rig();
      await r.up();
      expect(r.p.added.single.uuid, kServiceUuid);
      expect(r.p.added.single.characteristics.map((c) => c.uuid),
          [kPresenceUuid, kToPeripheralUuid, kToCentralUuid]);
      for (final o in [0, 4, 10, 99]) {
        r.p.readCtl.add(GATTCharacteristicReadRequestedEventArgs(Peer(1), char(kPresenceUuid), ReadReq(o)));
      }
      await pumpEventQueue();
      expect(r.p.replies, [List.generate(10, (i) => i), [4, 5, 6, 7, 8, 9], <int>[], <int>[]]);
    });
  });

  group('ống phía peripheral', () {
    test('central đăng ký báo: ống đến, khung ghi tới (cả khung tới trong lúc hỏi độ dài báo, trước khi có ống), độ '
        'dài khung theo độ dài báo; thôi đăng ký thì ống đóng', () async {
      final r = Rig()..p.maxNotify = 509;
      await r.up();
      final gate = r.p.notifyLenGate = Completer<void>();
      final got0 = r.radio.accepted.first;
      r.p.subCtl.add(GATTCharacteristicNotifyStateChangedEventArgs(Peer(7), char(kToCentralUuid), true));
      // central ghi ngay sau khi đăng ký, trước khi máy này kịp dựng ống
      r.p.writeCtl.add(GATTCharacteristicWriteRequestedEventArgs(Peer(7), char(kToPeripheralUuid), WriteReq(b([9]))));
      gate.complete();
      final pipe = await got0;
      expect(pipe.maxFrame, 509);
      final got = <List<int>>[];
      pipe.frames.listen(got.add);
      r.p.writeCtl.add(GATTCharacteristicWriteRequestedEventArgs(Peer(7), char(kToPeripheralUuid), WriteReq(b([1]))));
      // máy khác ghi: không vào ống này
      r.p.writeCtl.add(GATTCharacteristicWriteRequestedEventArgs(Peer(8), char(kToPeripheralUuid), WriteReq(b([2]))));
      await pumpEventQueue();
      expect(got, [
        [9],
        [1],
      ]);
      await pipe.write(b([5]));
      expect(r.p.notified, [
        [5],
      ]);
      var closed = false;
      unawaited(pipe.closed.then((_) => closed = true));
      r.p.subCtl.add(GATTCharacteristicNotifyStateChangedEventArgs(Peer(7), char(kToCentralUuid), false));
      await pumpEventQueue();
      expect(closed, isTrue);
    });

    test('ghi chồng (khung chào đóng lúc lần báo trước chưa xong): xếp hàng, đúng thứ tự, mỗi lúc một lần báo',
        () async {
      final r = Rig();
      await r.up();
      final gates = <Completer<void>>[];
      r.p.notifyImpl = (_) {
        final g = Completer<void>();
        gates.add(g);
        return g.future;
      };
      final pipe = await r.subscribe(Peer(7));
      final done = <int>[];
      for (var i = 0; i < 3; i++) {
        unawaited(Future.value(pipe.write(b([i]))).then((_) => done.add(i)));
      }
      await pumpEventQueue();
      expect(r.p.notified, [
        [0],
      ]);
      gates[0].complete();
      await pumpEventQueue();
      expect(r.p.notified, [
        [0],
        [1],
      ]);
      gates[1].complete();
      await pumpEventQueue();
      gates[2].complete();
      await pumpEventQueue();
      expect(r.p.notified, [
        [0],
        [1],
        [2],
      ]);
      expect(done, [0, 1, 2]);
    });

    test('lần báo treo (central đi im lặng): đóng ống thì lần đang chờ và lần xếp hàng báo lỗi ngay, không treo; '
        'Apple không cắt central (thư viện không có), Android cắt', () async {
      for (final apple in [true, false]) {
        final r = Rig(apple: apple, sdk: 33);
        await r.up();
        r.p.notifyImpl = (_) => Completer<void>().future;
        final pipe = await r.subscribe(Peer(7));
        final errs = <Object>[];
        final a = Future.value(pipe.write(b([1]))).catchError(errs.add);
        final c = Future.value(pipe.write(b([2]))).catchError(errs.add);
        await pumpEventQueue();
        await pipe.close();
        await Future.wait([a, c]);
        expect(errs, hasLength(2), reason: 'apple $apple');
        expect(r.p.notified, hasLength(1));
        expect(r.p.calls.contains('disconnect'), !apple);
        // ghi sau khi đóng: lỗi ngay
        await expectLater(Future.value(pipe.write(b([3]))), throwsStateError);
      }
    });

    test('Android: central ngắt thì ống đóng', () async {
      final r = Rig(apple: false, sdk: 33);
      await r.up();
      final pipe = await r.subscribe(Peer(7));
      var closed = false;
      unawaited(pipe.closed.then((_) => closed = true));
      r.p.connCtl.add(CentralConnectionStateChangedEventArgs(Peer(7), ConnectionState.disconnected));
      await pumpEventQueue();
      expect(closed, isTrue);
    });
  });

  group('ống phía central', () {
    test('mở: nối, tìm dịch vụ, độ dài ghi không chờ phản hồi, đăng ký báo; Android xin MTU 512, Apple không; nhận '
        'báo, ghi không chờ phản hồi; peripheral ngắt thì ống đóng', () async {
      for (final apple in [true, false]) {
        final r = Rig(apple: apple, sdk: 34)..c.maxWrite = 509;
        await r.up();
        final pipe = await r.radio.open(Peer(5));
        expect(pipe.maxFrame, 509);
        expect(r.c.calls, [
          'connect',
          if (!apple) 'mtu 512',
          'discover',
          'maxWrite ${GATTCharacteristicWriteType.withoutResponse}',
          'notify $kToCentralUuid true',
        ]);
        final got = <List<int>>[];
        pipe.frames.listen(got.add);
        r.c.notifiedCtl.add(GATTCharacteristicNotifiedEventArgs(Peer(5), char(kToCentralUuid), b([4])));
        await pumpEventQueue();
        expect(got, [
          [4],
        ]);
        await pipe.write(b([6]));
        expect(r.c.calls.last, 'write $kToPeripheralUuid ${GATTCharacteristicWriteType.withoutResponse}');
        var closed = false;
        unawaited(pipe.closed.then((_) => closed = true));
        r.c.connCtl.add(PeripheralConnectionStateChangedEventArgs(Peer(5), ConnectionState.disconnected));
        await pumpEventQueue();
        expect(closed, isTrue);
      }
    });

    test('đọc hiện diện của máy đang có ống trận: đọc qua kết nối đó, không nối, không ngắt', () async {
      final r = Rig();
      await r.up();
      await r.radio.open(Peer(5));
      r.c.calls.clear();
      expect(await r.radio.readPresence(Peer(5)), [1, 2, 3]);
      expect(r.c.calls, ['read $kPresenceUuid']);
    });

    test('đọc hiện diện: nối, tìm dịch vụ, đọc, ngắt', () async {
      final r = Rig();
      await r.up();
      expect(await r.radio.readPresence(Peer(5)), [1, 2, 3]);
      expect(r.c.calls, ['connect', 'discover', 'read $kPresenceUuid', 'disconnect']);
    });

    testWidgets('đọc hiện diện treo (CoreBluetooth nối không quá hạn): quá 3 giây thì lỗi và tự ngắt; nối xong muộn '
        'mà tìm dịch vụ treo cũng vậy', (tester) async {
      final r = Rig();
      await r.up();
      r.c.connectGate = Completer<void>();
      Object? err;
      unawaited(r.radio.readPresence(Peer(5)).then((_) {}, onError: (Object e) => err = e));
      await tester.pump(const Duration(milliseconds: 2900));
      expect(err, isNull);
      await tester.pump(const Duration(milliseconds: 200));
      expect(err, isA<TimeoutException>());
      expect(r.c.calls, ['connect', 'disconnect']);
      r.c
        ..calls.clear()
        ..connectGate = null
        ..discoverGate = Completer<void>();
      err = null;
      unawaited(r.radio.readPresence(Peer(5)).then((_) {}, onError: (Object e) => err = e));
      await tester.pump(const Duration(milliseconds: 3100));
      expect(err, isA<TimeoutException>());
      expect(r.c.calls, ['connect', 'discover', 'disconnect']);
    });

    testWidgets('mở ống treo: quá 4,5 giây thì lỗi, ngắt (dưới hạn 5 giây của BleTransport)', (tester) async {
      final r = Rig();
      await r.up();
      r.c.discoverGate = Completer<void>();
      Object? err;
      unawaited(r.radio.open(Peer(5)).then((_) {}, onError: (Object e) => err = e));
      await tester.pump(const Duration(milliseconds: 4400));
      expect(err, isNull);
      await tester.pump(const Duration(milliseconds: 200));
      expect(err, isA<TimeoutException>());
      expect(r.c.calls.last, 'disconnect');
    });

    test('thao tác trên cùng một máy nối đuôi nhau: mở ống đợi lượt đọc hiện diện xong (đọc ngắt kết nối xong mới '
        'nối lại)', () async {
      final r = Rig();
      await r.up();
      r.c.discoverGate = Completer<void>();
      final read = r.radio.readPresence(Peer(5));
      final open = r.radio.open(Peer(5));
      await pumpEventQueue();
      expect(r.c.calls, ['connect', 'discover']);
      r.c.discoverGate!.complete();
      await read;
      final pipe = await open;
      expect(r.c.calls.take(6), ['connect', 'discover', 'read $kPresenceUuid', 'disconnect', 'connect', 'discover']);
      expect(pipe.maxFrame, 182);
    });

    test('ống central treo khi ghi (radio không trả lời): đóng thì lần ghi báo lỗi ngay, ngắt peripheral', () async {
      final r = Rig();
      await r.up();
      r.c.writeImpl = (_) => Completer<void>().future;
      final pipe = await r.radio.open(Peer(5));
      final errs = <Object>[];
      final a = Future.value(pipe.write(b([1]))).catchError(errs.add);
      final c = Future.value(pipe.write(b([2]))).catchError(errs.add);
      await pumpEventQueue();
      expect(r.c.writes, hasLength(1));
      await pipe.close();
      await Future.wait([a, c]);
      expect(errs, hasLength(2));
      expect(r.c.calls.last, 'disconnect');
    });
  });

  group('sửa vòng 1', () {
    test('đọc hiện diện qua ống trận xếp hàng sau lần ghi đang chờ (Android không xếp hàng thao tác GATT)', () async {
      final r = Rig();
      await r.up();
      final gate = Completer<void>();
      r.c.writeImpl = (_) => gate.future;
      final pipe = await r.radio.open(Peer(5));
      r.c.calls.clear();
      final w = Future.value(pipe.write(b([1])));
      final read = r.radio.readPresence(Peer(5));
      await pumpEventQueue();
      expect(r.c.calls, ['write $kToPeripheralUuid ${GATTCharacteristicWriteType.withoutResponse}']);
      gate.complete();
      await w;
      expect(await read, [1, 2, 3]);
      expect(r.c.calls.last, 'read $kPresenceUuid');
    });

    testWidgets('thư viện không trả lời (Darwin gọi sai lúc, Bluetooth tắt): mở máy chủ, phát, dò báo lỗi quá hạn; '
        'thôi phát, thôi dò, đóng máy chủ vẫn xong (không treo sảnh)', (tester) async {
      final r = Rig();
      expect(await r.radio.ready(), isNull);
      r.p.hang = true;
      r.c.hang = true;
      Object? res;
      void track(Future<void> f) {
        res = 'pending';
        unawaited(f.then((_) => res = null, onError: (Object e) => res = e));
      }

      track(r.radio.serve(() => Uint8List(0)));
      await tester.pump(const Duration(milliseconds: 1900));
      expect(res, 'pending');
      await tester.pump(const Duration(milliseconds: 200));
      expect(res, isA<TimeoutException>());
      // thôi phát cũ (đi tiếp sau 2 giây) rồi phát mới (quá hạn sau 2 giây)
      track(r.radio.advertise(const BleAdvert(1, 1)));
      await tester.pump(const Duration(milliseconds: 4100));
      expect(res, isA<TimeoutException>());
      track(r.radio.startScan());
      await tester.pump(const Duration(milliseconds: 2100));
      expect(res, isA<TimeoutException>());
      for (final stop in [r.radio.stopScan, r.radio.stopAdvertise, r.radio.unserve]) {
        track(stop());
        await tester.pump(const Duration(milliseconds: 2100));
        expect(res, isNull);
      }
    });

    test('một radio cả app: BleTransport mặc định dùng LeRadio.shared; mở, dừng sảnh rồi mở lại: đọc hiện diện có '
        'đúng một lời trả, gói của lần mở sau', () async {
      expect(identical(BleTransport().debugRadio, LeRadio.shared), isTrue);
      expect(identical(BleTransport().debugRadio, BleTransport().debugRadio), isTrue);
      Presence pres(String id) =>
          Presence(id: id, name: 'N$id', crest: 'c', sword: 's', blade: 'b', catalog: kCatalog);
      final r = Rig();
      final t1 = BleTransport(radio: r.radio, timers: false);
      await t1.start(pres('1'));
      await t1.stop();
      final t2 = BleTransport(radio: r.radio, timers: false);
      await t2.start(pres('2'));
      r.p.readCtl.add(GATTCharacteristicReadRequestedEventArgs(Peer(1), char(kPresenceUuid), ReadReq(0)));
      await pumpEventQueue();
      expect(r.p.replies, hasLength(1));
      expect(Presence.tryFromJson(jsonDecode(utf8.decode(r.p.replies.single)))!.id, '2');
      await t2.stop();
    });

    testWidgets('ngắt quá hạn, sự kiện ngắt của lần đó tới muộn: không đóng ống mới tới cùng máy; sự kiện ngắt sau '
        'đó thì đóng', (tester) async {
      final r = Rig();
      await r.up();
      r.c.disconnectGate = Completer<void>();
      Object? res;
      unawaited(r.radio.readPresence(Peer(5)).then((v) => res = v));
      await tester.pump(const Duration(milliseconds: 2100));
      expect(res, [1, 2, 3]);
      r.c.disconnectGate = null;
      BlePipe? pipe;
      unawaited(r.radio.open(Peer(5)).then((p) => pipe = p));
      await tester.pump();
      var closed = false;
      unawaited(pipe!.closed.then((_) => closed = true));
      r.c.connCtl.add(PeripheralConnectionStateChangedEventArgs(Peer(5), ConnectionState.disconnected));
      await tester.pump();
      expect(closed, isFalse);
      r.c.connCtl.add(PeripheralConnectionStateChangedEventArgs(Peer(5), ConnectionState.disconnected));
      await tester.pump();
      expect(closed, isTrue);
    });

    testWidgets('Android: cắt central quá hạn, sự kiện ngắt tới muộn: không đóng ống mới của central đó',
        (tester) async {
      final r = Rig(apple: false, sdk: 33);
      await r.up();
      final first = await r.subscribe(Peer(7));
      r.p.disconnectGate = Completer<void>();
      unawaited(first.close());
      await tester.pump(const Duration(milliseconds: 2100));
      r.p.disconnectGate = null;
      final second = await r.subscribe(Peer(7));
      var closed = false;
      unawaited(second.closed.then((_) => closed = true));
      r.p.connCtl.add(CentralConnectionStateChangedEventArgs(Peer(7), ConnectionState.disconnected));
      await tester.pump();
      expect(closed, isFalse);
      r.p.connCtl.add(CentralConnectionStateChangedEventArgs(Peer(7), ConnectionState.disconnected));
      await tester.pump();
      expect(closed, isTrue);
    });

    test('đóng máy chủ: ống đến đóng hẳn (Android cắt central)', () async {
      final r = Rig(apple: false, sdk: 33);
      await r.up();
      final pipe = await r.subscribe(Peer(7));
      await r.radio.unserve();
      expect(r.p.calls, contains('disconnect'));
      var closed = false;
      await pipe.closed.then((_) => closed = true);
      expect(closed, isTrue);
    });

    test('hỏi độ dài báo hỏng: thử lại một lần; hỏng cả hai thì không trao ống (Android cắt central)', () async {
      final r = Rig(apple: false, sdk: 33);
      await r.up();
      final got = <BlePipe>[];
      r.radio.accepted.listen(got.add);
      r.p.notifyLenFails = 1;
      r.p.subCtl.add(GATTCharacteristicNotifyStateChangedEventArgs(Peer(7), char(kToCentralUuid), true));
      await pumpEventQueue();
      expect(got.single.maxFrame, 182);
      r.p.notifyLenFails = 2;
      r.p.subCtl.add(GATTCharacteristicNotifyStateChangedEventArgs(Peer(8), char(kToCentralUuid), true));
      await pumpEventQueue();
      expect(got, hasLength(1));
      expect(r.p.calls, contains('disconnect'));
    });

    test('đăng ký rồi thôi trong lúc đang hỏi độ dài báo: không trao ống; đăng ký lại thì trao đúng một ống', () async {
      final r = Rig();
      await r.up();
      final got = <BlePipe>[];
      r.radio.accepted.listen(got.add);
      final gate = r.p.notifyLenGate = Completer<void>();
      r.p.subCtl
        ..add(GATTCharacteristicNotifyStateChangedEventArgs(Peer(7), char(kToCentralUuid), true))
        ..add(GATTCharacteristicNotifyStateChangedEventArgs(Peer(7), char(kToCentralUuid), false));
      gate.complete();
      await pumpEventQueue();
      expect(got, isEmpty);
      final gate2 = r.p.notifyLenGate = Completer<void>();
      r.p.subCtl
        ..add(GATTCharacteristicNotifyStateChangedEventArgs(Peer(7), char(kToCentralUuid), true))
        ..add(GATTCharacteristicNotifyStateChangedEventArgs(Peer(7), char(kToCentralUuid), false))
        ..add(GATTCharacteristicNotifyStateChangedEventArgs(Peer(7), char(kToCentralUuid), true));
      gate2.complete();
      await pumpEventQueue();
      expect(got, hasLength(1));
    });
  });

  group('rà soát cuối', () {
    void write(Rig r, int who, Uint8List v) =>
        r.p.writeCtl.add(GATTCharacteristicWriteRequestedEventArgs(Peer(who), char(kToPeripheralUuid), WriteReq(v)));

    /// Như thư viện Darwin 6.2.1 (`didReceiveWrite`): các lần ghi tới cùng lúc gộp thành một giá trị, mỗi lần chèn ở
    /// offset 0 (lần sau đứng trước).
    Uint8List darwinCoalesce(List<Uint8List> writes) =>
        Uint8List.fromList(writes.fold(<int>[], (acc, v) => acc..insertAll(0, v)));

    test('Bluetooth tắt rồi bật khi đang chạy: báo chặn (tắt), rồi báo chạy được; chỉ báo khi đổi; bị chặn lúc mở '
        'cũng báo khi bật lại', () async {
      final r = Rig();
      await r.up();
      final got = <BleBlock?>[];
      r.radio.blocks.listen(got.add);
      r.c.stateCtl.add(BluetoothLowEnergyStateChangedEventArgs(BluetoothLowEnergyState.poweredOff));
      r.p.stateCtl.add(BluetoothLowEnergyStateChangedEventArgs(BluetoothLowEnergyState.poweredOff));
      await pumpEventQueue();
      expect(got, [BleBlock.off]);
      r.c.stateCtl.add(BluetoothLowEnergyStateChangedEventArgs(BluetoothLowEnergyState.poweredOn));
      await pumpEventQueue();
      expect(got, [BleBlock.off], reason: 'vai peripheral còn tắt');
      r.p.stateCtl.add(BluetoothLowEnergyStateChangedEventArgs(BluetoothLowEnergyState.poweredOn));
      await pumpEventQueue();
      expect(got, [BleBlock.off, null]);
      r.p.stateCtl.add(BluetoothLowEnergyStateChangedEventArgs(BluetoothLowEnergyState.unauthorized));
      await pumpEventQueue();
      expect(got, [BleBlock.off, null, BleBlock.denied]);

      final off = Rig()..c.state = BluetoothLowEnergyState.poweredOff;
      expect(await off.radio.ready(), BleBlock.off);
      final got2 = <BleBlock?>[];
      off.radio.blocks.listen(got2.add);
      off.c.stateCtl.add(BluetoothLowEnergyStateChangedEventArgs(BluetoothLowEnergyState.poweredOn));
      await pumpEventQueue();
      expect(got2, [null]);
    });

    test('khung tới trước lần đăng ký báo (của ống cũ: peripheral Apple không cắt được central) không lọt vào ống mới',
        () async {
      final r = Rig();
      await r.up();
      final old = await r.subscribe(Peer(7));
      r.p.subCtl.add(GATTCharacteristicNotifyStateChangedEventArgs(Peer(7), char(kToCentralUuid), false));
      await old.closed;
      // central cũ còn ghi tới sau khi ống cũ đóng
      write(r, 7, b([66]));
      final gate = r.p.notifyLenGate = Completer<void>();
      final next = r.radio.accepted.first;
      r.p.subCtl.add(GATTCharacteristicNotifyStateChangedEventArgs(Peer(7), char(kToCentralUuid), true));
      write(r, 7, b([1]));
      gate.complete();
      final pipe = await next;
      final got = <List<int>>[];
      pipe.frames.listen(got.add);
      await pumpEventQueue();
      expect(got, [
        [1],
      ]);
    });

    test('đóng ống phía central: thôi đăng ký báo (có hạn) rồi mới ngắt, peripheral luôn biết ống đóng', () async {
      final r = Rig();
      await r.up();
      final pipe = await r.radio.open(Peer(5));
      r.c.calls.clear();
      await pipe.close();
      expect(r.c.calls, ['notify $kToCentralUuid false', 'disconnect']);
    });

    test('Darwin gộp hai, ba lần ghi thành một: tách ra đủ khung, đúng thứ tự ghi; ống ghi ra khung có độ dài',
        () async {
      for (final apple in [true, false]) {
        final r = Rig(apple: apple, sdk: 33);
        await r.up();
        final pipe = await r.subscribe(Peer(7));
        final got = <Uint8List>[];
        pipe.frames.listen(got.add);
        final fs = [
          BleFrame(BleKind.fast, 1, 0, 1, b([1, 2, 3])).encode(),
          BleFrame(BleKind.reliable, 0, 0, 1, b([4])).encode(),
          BleFrame(BleKind.ack, 9, 0, 0, b([1, 0])).encode(),
        ];
        // Android không gộp: mỗi lần ghi một sự kiện; giá trị gộp (nếu có) theo thứ tự ghi
        Uint8List one(List<Uint8List> w) => apple ? darwinCoalesce(w) : Uint8List.fromList([for (final f in w) ...f]);
        write(r, 7, one(fs.sublist(0, 2)));
        write(r, 7, one(fs));
        await pumpEventQueue();
        expect(got, [...fs.sublist(0, 2), ...fs], reason: 'apple $apple');
      }
    });

    test('lời nhắn tin cậy ghi ngay sau một gói nhanh, Darwin gộp chung một lần: không mất', () async {
      final r = Rig();
      await r.up();
      final pipe = await r.subscribe(Peer(7));
      var now = 0.0;
      final link = BleLink(pipe, clock: () => now, autoTick: false);
      final msgs = <NetMsg>[], fasts = <Uint8List>[];
      link
        ..onMessage = msgs.add
        ..onDatagram = fasts.add;
      // bên kia: kênh của central gửi một gói nhanh rồi một lời nhắn
      final ch = BleChannel(maxFrame: 182, onMessage: (_) {}, onFast: (_) {}, onClosed: (_) {});
      ch.sendFast(b([DgKind.shotCompact.index, 7, 7]));
      ch.send(Uint8List.fromList(utf8.encode(jsonEncode(const StartMsg(seed: 4).toJson()))), now);
      final out = <Uint8List>[];
      for (Uint8List? f; (f = ch.take(now)) != null;) {
        out.add(f!);
      }
      expect(out, hasLength(2));
      write(r, 7, darwinCoalesce(out));
      await pumpEventQueue();
      expect((msgs.single as StartMsg).seed, 4);
      expect(fasts.single, [DgKind.shotCompact.index, 7, 7]);
      await link.close();
    });
  });
}
