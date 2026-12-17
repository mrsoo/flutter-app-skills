// test/ble_versus_test.dart
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/app/screens/duel_lobby_screen.dart';
import 'package:one_blade/app/screens/versus_screen.dart';
import 'package:one_blade/game/duel_game.dart';
import 'package:one_blade/game/versus.dart';
import 'package:one_blade/net/ble_fake.dart';
import 'package:one_blade/net/ble_frame.dart';
import 'package:one_blade/net/ble_link.dart';
import 'package:one_blade/net/ble_transport.dart';
import 'package:one_blade/net/protocol.dart';

/// Một máy: tiến trình, số lần sảnh mở màn trận ([calls]) và số lần màn trận đóng hẳn ([done]).
class Phone {
  Phone(this.name) : progress = Progress()
    ..setHeroName(name)
    ..setHaptics(false);

  final String name;
  final Progress progress;
  int calls = 0, done = 0;

  Finder get root => find.byKey(ValueKey('phone_$name'));
  Finder within(Finder f) => find.descendant(of: root, matching: f);
}

Future<void> frames(WidgetTester tester, int n) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  late FakeBleAir air;
  late Phone a, b;
  late Timer drive;

  /// Hai màn điện thoại cạnh nhau, mỗi bên một sảnh thật trên [BleTransport] với BLE giả kiểu spec mục 8 (MTU 185,
  /// trễ 30 ms, rơi 10% khung); sảnh mở màn trận thật. Giờ của không khí theo đồng hồ giả của test: mỗi 5 ms giao khung
  /// tới hạn, mỗi nửa giây một lượt phát sóng.
  Future<void> boot(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(780, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    double clock() => tester.binding.clock.now().microsecondsSinceEpoch / 1000;
    air = FakeBleAir(latencyMs: 30, loss: .1, maxFrame: 182, seed: 7, auto: true)..now = clock();
    var n = 0;
    drive = Timer.periodic(const Duration(milliseconds: 5), (_) {
      air
        ..now = clock()
        ..flush();
      if (++n % 100 == 0) air.beacon();
    });
    a = Phone('An');
    b = Phone('Bình');
    Widget side(Phone p) => Expanded(
      child: KeyedSubtree(
        key: ValueKey('phone_${p.name}'),
        child: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => DuelLobbyScreen(
              progress: p.progress,
              transport: BleTransport(radio: air.radio(), clock: clock),
              onMatch: (ctx, c, m) async {
                p.calls++;
                await VersusDuelScreen.open(ctx, c, m, clock: clock);
                p.done++;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(MaterialApp(home: Row(children: [side(a), side(b)])));
    await frames(tester, 60);
  }

  /// Gỡ hai sảnh (đóng kết nối, thôi phát): chờ lời chào về, khung chào đóng qua dây trễ, rồi thôi giao khung.
  Future<void> shutdown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await frames(tester, 200);
    drive.cancel();
  }

  VersusDuelScreenState screen(WidgetTester tester, Phone p) =>
      tester.state<VersusDuelScreenState>(p.within(find.byType(VersusDuelScreen)));

  Future<void> untilFound(WidgetTester tester, Finder f, {int max = 900}) async {
    for (var i = 0; i < max && f.evaluate().isEmpty; i++) {
      await frames(tester, 1);
    }
    expect(f, findsOneWidget);
  }

  /// Chạy tới khi chủ phòng vào đánh, đặt hai người trong tầm nhau.
  Future<DuelGame> toFight(WidgetTester tester, Phone hostPhone) async {
    final g = screen(tester, hostPhone).game;
    for (var i = 0; i < 900 && g.phase != Phase.fight; i++) {
      await frames(tester, 1);
    }
    expect(g.phase, Phase.fight);
    g.pl
      ..x = -60
      ..dir = 1;
    g.en
      ..x = 60
      ..dir = -1;
    await frames(tester, 30);
    return g;
  }

  /// Số ảnh chụp đã ghi ra không khí: đầy đủ và gọn (mảnh đầu của gói nhanh mang loại gói ở byte đầu dữ liệu).
  (int, int) shotsOnAir() {
    var full = 0, compact = 0;
    for (final p in air.pipes) {
      for (final f in p.written) {
        if (f.length <= kBleHeader || f[kBleKindAt] != BleKind.fast.index || f[kBlePartAt] != 0) continue;
        if (f[kBleHeader] == DgKind.shot.index) full++;
        if (f[kBleHeader] == DgKind.shotCompact.index) compact++;
      }
    }
    return (full, compact);
  }

  testWidgets('giao hữu trọn qua BLE giả (MTU 185, trễ 30 ms, rơi 10%) bằng sảnh và màn trận thật: thấy nhau, thách, '
      'nhận lời, đánh tới kết quả, độ trễ trên HUD cả hai, ảnh gọn; đấu lại; đầu hàng; về sảnh; không thưởng',
      (tester) async {
    await boot(tester);
    // tiến trình bỏ chiến tích giao hữu (chỉ hai bộ đếm thắng, thua của mình được ghi)
    String bare(Progress p) => jsonEncode({...p.toJson()}..remove('duelW')..remove('duelL'));
    final pa0 = bare(a.progress), pb0 = bare(b.progress);
    // thấy nhau qua sóng, mở thẻ, thách, nhận lời
    await untilFound(tester, a.within(find.text('Bình')));
    await tester.tap(a.within(find.text('Bình')));
    await untilFound(tester, find.byKey(const ValueKey('challenge')));
    await tester.tap(find.byKey(const ValueKey('challenge')));
    await untilFound(tester, find.text('An sends a challenge'));
    await tester.tap(find.byKey(const ValueKey('incoming_accept')));
    await untilFound(tester, a.within(find.byType(VersusDuelScreen)));
    await untilFound(tester, b.within(find.byType(VersusDuelScreen)));
    final ha = screen(tester, a), hb = screen(tester, b);
    expect((ha.role, hb.role), (VersusRole.host, VersusRole.guest));
    final link = ha.plan.link;
    expect(link, isA<BleLink>());
    expect(hb.plan.link, isA<BleLink>());
    expect((link.udpPort, link.compactShots), (0, true));

    // trận một: Bình (khách) vuốt trúng An còn một máu
    final h = await toFight(tester, a);
    final g = hb.game, c = g.ringCenter;
    h.pl.hp = 1;
    g.pointerDown(9, c * g.scale);
    for (var k = 1; k <= 4; k++) {
      g.pointerMove(9, (c + Offset(DuelGame.ringR * k / 4, 0)) * g.scale);
      await frames(tester, 1);
    }
    g.pointerUp(9);
    await untilFound(tester, a.within(find.text('Bình wins')));
    await untilFound(tester, b.within(find.text('Bình wins')));
    expect(a.within(find.text('0 – 1')), findsOneWidget);
    expect(b.within(find.text('1 – 0')), findsOneWidget);
    // độ trễ đo qua BLE hiện ở HUD cả hai máy (chủ phòng đo bằng ping, khách lấy từ ảnh chụp)
    expect(ha.game.pingMs, greaterThan(0));
    expect(hb.game.pingMs, greaterThan(0));
    // BLE đòi ảnh gọn: chủ phòng không gửi ảnh đầy đủ nào
    final (full, compact) = shotsOnAir();
    expect((full, compact > 30), (0, true));
    expect(find.text('Friendly duel: no rewards'), findsNWidgets(2));

    // đấu lại từ thẻ kết quả: Bình thách, An nhận; Bình làm chủ phòng, cùng kết nối, cùng màn
    await tester.tap(b.within(find.byKey(const ValueKey('versus_rematch'))));
    await untilFound(tester, find.text('Bình sends a challenge'));
    await tester.tap(find.byKey(const ValueKey('incoming_accept')));
    for (var i = 0; i < 300 && ha.role != VersusRole.guest; i++) {
      await frames(tester, 1);
    }
    await frames(tester, 30);
    expect((ha.role, hb.role), (VersusRole.guest, VersusRole.host));
    expect(identical(ha.plan.link, link), isTrue);
    expect((a.calls, a.done, b.calls, b.done), (1, 0, 1, 0));
    expect(find.textContaining('wins'), findsNothing);

    // An (khách lần này) đầu hàng giữa trận: Bình thắng ở cả hai máy, thẻ ghi An đầu hàng
    await toFight(tester, b);
    await tester.tap(a.within(find.byKey(const ValueKey('versus_surrender'))));
    await frames(tester, 10);
    await tester.tap(a.within(find.byKey(const ValueKey('surrender_confirm'))));
    await untilFound(tester, a.within(find.text('Bình wins')));
    await untilFound(tester, b.within(find.text('Bình wins')));
    expect(a.within(find.text('An surrendered')), findsOneWidget);
    expect(b.within(find.text('An surrendered')), findsOneWidget);
    expect((ha.game.versusResult.value!.won, hb.game.versusResult.value!.won), (false, true));

    // thẻ kết quả mở lâu: kết nối BLE vẫn sống (giữ nhịp), không ai báo mất
    await frames(tester, 400);
    expect(link.closed, isFalse);
    expect(find.text('Connection lost'), findsNothing);

    // An về sảnh: Bình ghi An đã rời (chào về), không phải mất kết nối; Bình về sảnh
    await tester.tap(a.within(find.byKey(const ValueKey('versus_leave'))));
    await untilFound(tester, b.within(find.text('An left')));
    await frames(tester, 40);
    expect(a.within(find.byType(VersusDuelScreen)), findsNothing);
    expect(b.within(find.text('Connection lost')), findsNothing);
    await tester.tap(b.within(find.byKey(const ValueKey('versus_leave'))));
    await frames(tester, 60);
    expect((a.calls, a.done, b.calls, b.done), (1, 1, 1, 1));
    expect(find.byKey(const ValueKey('lobby_notice')), findsNothing);
    expect(link.closed, isTrue);
    // giao hữu không thưởng, không ghi tiến trình; chỉ đếm chiến tích, hai máy khớp nhau (bên này thắng là bên kia
    // thua)
    expect((bare(a.progress), bare(b.progress)), (pa0, pb0));
    final (pa, pb) = (a.progress, b.progress);
    expect(pa.duelWins + pa.duelLosses, greaterThan(0));
    expect((pa.duelWins, pa.duelLosses), (pb.duelLosses, pb.duelWins));
    await shutdown(tester);
  });

  testWidgets('mất sóng giữa trận qua BLE giả: thẻ mất kết nối ở cả hai máy, không kết quả; về sảnh báo mất kết nối',
      (tester) async {
    await boot(tester);
    await untilFound(tester, a.within(find.text('Bình')));
    await tester.tap(a.within(find.text('Bình')));
    await untilFound(tester, find.byKey(const ValueKey('challenge')));
    await tester.tap(find.byKey(const ValueKey('challenge')));
    await untilFound(tester, find.text('An sends a challenge'));
    await tester.tap(find.byKey(const ValueKey('incoming_accept')));
    await untilFound(tester, a.within(find.byType(VersusDuelScreen)));
    await untilFound(tester, b.within(find.byType(VersusDuelScreen)));
    final ha = screen(tester, a), hb = screen(tester, b);
    await toFight(tester, a);
    air.cut = true;
    await frames(tester, (3400 / 16).ceil());
    expect(a.within(find.text('Connection lost')), findsOneWidget);
    expect(b.within(find.text('Connection lost')), findsOneWidget);
    expect((ha.game.versusResult.value, hb.game.versusResult.value), (null, null));
    await tester.tap(a.within(find.byKey(const ValueKey('versus_lost_leave'))));
    await tester.tap(b.within(find.byKey(const ValueKey('versus_lost_leave'))));
    await frames(tester, 60);
    expect(a.within(find.byKey(const ValueKey('lobby_notice'))), findsOneWidget);
    expect(b.within(find.byKey(const ValueKey('lobby_notice'))), findsOneWidget);
    expect((a.calls, a.done, b.calls, b.done), (1, 1, 1, 1));
    await shutdown(tester);
  });
}
