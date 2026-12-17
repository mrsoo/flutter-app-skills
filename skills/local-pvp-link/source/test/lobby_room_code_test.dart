import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/app/screens/duel_lobby_screen.dart';
import 'package:one_blade/net/lobby_controller.dart';
import 'package:one_blade/net/loopback_transport.dart';
import 'package:one_blade/net/net_route.dart';
import 'package:one_blade/net/transport.dart';

/// Đường Wi-Fi giả có mã phòng: ghi các mã được nhập, trả lời theo [answer].
class _Coded extends LoopbackTransport implements RoomCodes {
  _Coded(super.net);

  @override
  final ValueNotifier<String?> roomCode = ValueNotifier<String?>('02487');
  final asked = <String>[];
  bool answer = false;

  @override
  Future<bool> joinCode(String code) async {
    asked.add(code);
    return answer;
  }
}

/// Hỏi Wi-Fi giả: luôn có Wi-Fi.
class _Wifi implements WifiProbe {
  @override
  Future<bool> hasWifi() async => true;
}

void main() {
  Widget app(Widget page) => MaterialApp(home: page);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<_Coded> open(WidgetTester tester, {LoopbackNet? net}) async {
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final t = _Coded(net ?? LoopbackNet(auto: true));
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'), transport: t, onMatch: (_, _, _) async {})));
    await settle(tester);
    return t;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets('Wi-Fi with a room code shows the code button; the card shows my code', (tester) async {
    await open(tester);
    expect(find.byKey(const ValueKey('lobby_code')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('lobby_code')));
    await settle(tester);
    expect(find.text('02487'), findsOneWidget);
    await close(tester);
  });

  testWidgets('typing five digits and the seal asks that code; no answer shows the red line', (tester) async {
    final t = await open(tester);
    await tester.tap(find.byKey(const ValueKey('lobby_code')));
    await settle(tester);
    for (final d in [0, 9, 1, 8, 3, 7]) {
      await tester.tap(find.byKey(ValueKey('room_key_$d')));
      await tester.pump();
    }
    await tester.tap(find.byKey(const ValueKey('room_key_del')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('room_key_3')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('room_key_ok')));
    await settle(tester);
    expect(t.asked, ['09183']);
    expect(find.byKey(const ValueKey('room_code_error')), findsOneWidget);
    // trả lời thì thẻ đóng
    t.answer = true;
    await tester.tap(find.byKey(const ValueKey('room_key_ok')));
    await settle(tester);
    expect(find.byKey(const ValueKey('room_code_entry')), findsNothing);
    await close(tester);
  });

  testWidgets('the seal does nothing until five digits are typed', (tester) async {
    final t = await open(tester);
    await tester.tap(find.byKey(const ValueKey('lobby_code')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('room_key_1')));
    await tester.tap(find.byKey(const ValueKey('room_key_ok')));
    await settle(tester);
    expect(t.asked, isEmpty);
    await close(tester);
  });

  testWidgets('an empty Wi-Fi arena for 8 s shows the hint with Bluetooth and code; a player hides it',
      (tester) async {
    final net = LoopbackNet(auto: true);
    await open(tester, net: net);
    expect(find.byKey(const ValueKey('lobby_quiet')), findsNothing);
    await tester.pump(const Duration(seconds: 9));
    expect(find.byKey(const ValueKey('lobby_quiet')), findsOneWidget);
    expect(find.byKey(const ValueKey('lobby_quiet_ble')), findsOneWidget);
    expect(find.byKey(const ValueKey('lobby_quiet_code')), findsOneWidget);
    final b = LobbyController(transport: LoopbackTransport(net), progress: Progress()..setHeroName('Bình'), id: 'b');
    await b.start();
    await settle(tester);
    expect(find.byKey(const ValueKey('lobby_quiet')), findsNothing);
    await close(tester);
    await b.stop();
  });

  testWidgets('a room code of null hides the code button', (tester) async {
    final t = await open(tester);
    t.roomCode.value = null;
    await tester.pump();
    expect(find.byKey(const ValueKey('lobby_code')), findsNothing);
    await close(tester);
  });

  testWidgets('Bluetooth route has no code button', (tester) async {
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = Progress()
      ..setHeroName('Thanh Phong')
      ..setDuelRoute('ble');
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: p,
        routes: RouteWatch(_Wifi()),
        transportFor: (r) => r == NetRoute.wifi ? _Coded(LoopbackNet(auto: true)) : LoopbackTransport(LoopbackNet(auto: true)),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    expect(find.byKey(const ValueKey('lobby_code')), findsNothing);
    await tester.pump(const Duration(seconds: 9));
    expect(find.byKey(const ValueKey('lobby_quiet')), findsNothing);
    await close(tester);
  });
}
