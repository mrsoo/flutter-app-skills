import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/app/screens/duel_lobby_screen.dart';
import 'package:one_blade/app/screens/versus_screen.dart';
import 'package:one_blade/app/ui_kit.dart';
import 'package:one_blade/game/duel_game.dart';
import 'package:one_blade/game/versus.dart';
import 'package:one_blade/net/lobby_controller.dart';
import 'package:one_blade/net/loopback_transport.dart';

/// Một máy trong test hai máy: tiến trình, số lần sảnh mở màn trận ([calls]) và số lần màn trận đóng hẳn ([done]).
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

void main() {
  Widget app(Widget w) => MaterialApp(home: Scaffold(body: w));

  testWidgets('thẻ kết quả: tên người thắng, tỉ số, không thưởng; hai nút gọi đúng', (tester) async {
    var rematch = 0, leave = 0;
    await tester.pumpWidget(app(VersusResultCard(
      result: const VersusResult(won: false, myScore: 1, theirScore: 2),
      me: 'Thanh Phong',
      them: 'Hắc Long',
      progress: Progress(),
      onRematch: () => rematch++,
      onLeave: () => leave++,
    )));
    expect(find.text('Hắc Long wins'), findsOneWidget);
    expect(find.text('1 – 2'), findsOneWidget);
    expect(find.text('Friendly duel: no rewards'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('versus_rematch')));
    await tester.tap(find.byKey(const ValueKey('versus_leave')));
    await tester.pump(const Duration(milliseconds: 300));
    expect((rematch, leave), (1, 1));
  });

  testWidgets('đang chờ trả lời đấu lại: nút đấu lại tắt, ghi đang chờ; bị từ chối thì báo', (tester) async {
    var rematch = 0;
    await tester.pumpWidget(app(VersusResultCard(
      result: const VersusResult(won: true, myScore: 1, theirScore: 0),
      me: 'Thanh Phong',
      them: 'Hắc Long',
      progress: Progress(),
      asking: true,
      notice: Notice.declined,
      onRematch: () => rematch++,
      onLeave: () {},
    )));
    expect(find.text('Thanh Phong wins'), findsOneWidget);
    expect(find.text('Waiting for an answer…'), findsOneWidget);
    expect(find.text('Challenge declined'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('versus_rematch')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(rematch, 0);
  });

  testWidgets('kết nối đã đứt khi đang xem kết quả: báo mất kết nối, nút đấu lại tắt', (tester) async {
    var rematch = 0;
    await tester.pumpWidget(app(VersusResultCard(
      result: const VersusResult(won: true, myScore: 2, theirScore: 1),
      me: 'Thanh Phong',
      them: 'Hắc Long',
      progress: Progress(),
      notice: Notice.lost,
      canRematch: false,
      onRematch: () => rematch++,
      onLeave: () {},
    )));
    expect(find.text('Connection lost'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('versus_rematch')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(rematch, 0);
  });

  testWidgets('thẻ kết quả đầu hàng: ghi bên thua đầu hàng (bên kia đầu hàng hay chính mình)', (tester) async {
    Widget card(bool won) => app(VersusResultCard(
      result: VersusResult(won: won, myScore: 0, theirScore: 1, surrendered: true),
      me: 'Thanh Phong',
      them: 'Hắc Long',
      progress: Progress(),
      onRematch: () {},
      onLeave: () {},
    ));
    await tester.pumpWidget(card(true));
    expect(find.text('Thanh Phong wins'), findsOneWidget);
    expect(find.text('Hắc Long surrendered'), findsOneWidget);
    await tester.pumpWidget(card(false));
    expect(find.text('Hắc Long wins'), findsOneWidget);
    expect(find.text('Thanh Phong surrendered'), findsOneWidget);
    // trận kết thường: không có dòng đầu hàng
    await tester.pumpWidget(app(VersusResultCard(
      result: const VersusResult(won: true, myScore: 1, theirScore: 0),
      me: 'Thanh Phong',
      them: 'Hắc Long',
      progress: Progress(),
      left: true,
      canRematch: false,
      onRematch: () {},
      onLeave: () {},
    )));
    expect(find.byKey(const ValueKey('versus_surrendered')), findsNothing);
    expect(find.text('Hắc Long left'), findsOneWidget);
    expect(find.text('Connection lost'), findsNothing);
  });

  testWidgets('thẻ hỏi đầu hàng: tiêu đề hỏi, hai nút gọi đúng', (tester) async {
    var yes = 0, no = 0;
    await tester.pumpWidget(app(SurrenderCard(progress: Progress(), onConfirm: () => yes++, onCancel: () => no++)));
    expect(find.text('Surrender?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('surrender_cancel')));
    await tester.tap(find.byKey(const ValueKey('surrender_confirm')));
    await tester.pump(const Duration(milliseconds: 300));
    expect((yes, no), (1, 1));
  });

  testWidgets('thẻ mất kết nối: báo mất kết nối, về sảnh', (tester) async {
    var leave = 0;
    await tester.pumpWidget(app(VersusLostCard(progress: Progress(), onLeave: () => leave++)));
    expect(find.text('Connection lost'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('versus_lost_leave')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(leave, 1);
  });

  group('hai máy qua mạng giả', () {
    late LoopbackNet net;
    late Phone a, b;

    /// Hai màn điện thoại 390×844 đặt cạnh nhau, mỗi bên một sảnh thật; sảnh mở màn trận thật ([VersusDuelScreen.open])
    /// với đồng hồ giả của test.
    Future<void> boot(WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(780, 844)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      net = LoopbackNet(auto: true);
      a = Phone('An');
      b = Phone('Bình');
      double clock() => tester.binding.clock.now().microsecondsSinceEpoch / 1000;
      Widget side(Phone p) => Expanded(
        child: KeyedSubtree(
          key: ValueKey('phone_${p.name}'),
          child: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => DuelLobbyScreen(
                progress: p.progress,
                transport: LoopbackTransport(net),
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
      await frames(tester, 30);
    }

    Future<void> shutdown(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await frames(tester, 10);
    }

    VersusDuelScreenState screen(WidgetTester tester, Phone p) =>
        tester.state<VersusDuelScreenState>(p.within(find.byType(VersusDuelScreen)));

    /// [from] thách [to] (một hiệp, võ đường), [to] nhận lời: hai bên vào màn trận.
    Future<void> challenge(WidgetTester tester, Phone from, Phone to) async {
      await tester.tap(from.within(find.text(to.name)));
      await frames(tester, 30);
      await tester.tap(find.byKey(const ValueKey('challenge')));
      await frames(tester, 30);
      expect(find.text('${from.name} sends a challenge'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('incoming_accept')));
      await frames(tester, 40);
      expect(from.within(find.byType(VersusDuelScreen)), findsOneWidget);
      expect(to.within(find.byType(VersusDuelScreen)), findsOneWidget);
    }

    /// Chạy tới khi chủ phòng vào đánh, đặt hai người trong tầm nhau.
    Future<DuelGame> toFight(WidgetTester tester, Phone hostPhone) async {
      final g = screen(tester, hostPhone).game;
      for (var i = 0; i < 600 && g.phase != Phase.fight; i++) {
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

    /// Khách vuốt tới trên màn của mình (qua lớp mạng thật), chủ phòng còn một máu: khách thắng hiệp.
    Future<void> guestWins(WidgetTester tester, Phone hostPhone, Phone guestPhone) async {
      final h = await toFight(tester, hostPhone);
      final g = screen(tester, guestPhone).game, c = g.ringCenter;
      h.pl.hp = 1;
      g.pointerDown(9, c * g.scale);
      for (var k = 1; k <= 4; k++) {
        g.pointerMove(9, (c + Offset(DuelGame.ringR * k / 4, 0)) * g.scale);
      }
      g.pointerUp(9);
    }

    Future<void> untilFound(WidgetTester tester, Finder f, {int max = 900}) async {
      for (var i = 0; i < max && f.evaluate().isEmpty; i++) {
        await frames(tester, 1);
      }
      expect(f, findsOneWidget);
    }

    testWidgets('trọn trận: thẻ kết quả ở cả hai máy, độ trễ trên HUD cả hai; về sảnh thì máy kia ghi đã rời',
        (tester) async {
      await boot(tester);
      await challenge(tester, a, b);
      final ha = screen(tester, a), hb = screen(tester, b);
      expect((ha.role, hb.role), (VersusRole.host, VersusRole.guest));
      await guestWins(tester, a, b);
      // độ trễ đo được hiện ở HUD cả hai máy trong trận
      expect(ha.game.pingMs, isNotNull);
      expect(hb.game.pingMs, isNotNull);
      await untilFound(tester, a.within(find.text('Bình wins')));
      await untilFound(tester, b.within(find.text('Bình wins')));
      expect(a.within(find.text('0 – 1')), findsOneWidget);
      expect(b.within(find.text('1 – 0')), findsOneWidget);
      expect(a.within(find.text('Friendly duel: no rewards')), findsOneWidget);
      // hết trận: thôi nối trận ở cả hai máy (sảnh nhận lại kết nối)
      expect((ha.game.onTick, hb.game.onTick), (null, null));
      expect((a.calls, a.done, b.calls, b.done), (1, 0, 1, 0));
      // trận kết thường: không dòng đầu hàng; hết trận thì hết nút đầu hàng
      expect(find.byKey(const ValueKey('versus_surrendered')), findsNothing);
      expect(find.byKey(const ValueKey('versus_surrender')), findsNothing);
      // An về sảnh: sảnh An không báo gì; Bình vẫn giữ kết quả, ghi An đã rời (chào về, không phải mất kết nối), không
      // đấu lại được nữa
      await tester.tap(a.within(find.byKey(const ValueKey('versus_leave'))));
      await frames(tester, 40);
      expect(a.within(find.byType(VersusDuelScreen)), findsNothing);
      expect(a.within(find.byKey(const ValueKey('lobby_notice'))), findsNothing);
      expect((a.calls, a.done), (1, 1));
      expect(b.within(find.text('Bình wins')), findsOneWidget);
      expect(b.within(find.text('An left')), findsOneWidget);
      expect(b.within(find.text('Connection lost')), findsNothing);
      await tester.tap(b.within(find.byKey(const ValueKey('versus_leave'))));
      await frames(tester, 40);
      expect((b.calls, b.done), (1, 1));
      expect(b.within(find.byKey(const ValueKey('lobby_notice'))), findsNothing);
      await shutdown(tester);
    });

    testWidgets('mất kết nối giữa trận: thẻ mất kết nối ở cả hai máy, không kết quả, vòng game dừng; về sảnh báo mất '
        'kết nối', (tester) async {
      await boot(tester);
      await challenge(tester, a, b);
      final ha = screen(tester, a), hb = screen(tester, b);
      await toFight(tester, a);
      net.cut = true;
      await frames(tester, (3300 / 16).ceil());
      expect(a.within(find.text('Connection lost')), findsOneWidget);
      expect(b.within(find.text('Connection lost')), findsOneWidget);
      expect(find.textContaining('wins'), findsNothing);
      expect((ha.game.versusResult.value, hb.game.versusResult.value), (null, null));
      // thôi nối trận, dừng hẳn vòng game (chủ phòng không tự đánh tiếp sau khi gỡ móc)
      expect((ha.game.onTick, hb.game.onTick), (null, null));
      expect((ha.game.paused, hb.game.paused), (true, true));
      final gt = ha.game.gt;
      await frames(tester, 60);
      expect(ha.game.gt, gt);
      await tester.tap(a.within(find.byKey(const ValueKey('versus_lost_leave'))));
      await tester.tap(b.within(find.byKey(const ValueKey('versus_lost_leave'))));
      await frames(tester, 40);
      expect(a.within(find.text('Connection lost')), findsOneWidget);
      expect(a.within(find.byKey(const ValueKey('lobby_notice'))), findsOneWidget);
      expect(b.within(find.byKey(const ValueKey('lobby_notice'))), findsOneWidget);
      expect((a.calls, a.done, b.calls, b.done), (1, 1, 1, 1));
      await shutdown(tester);
    });

    testWidgets('đấu lại: lời thách hiện trên màn kết quả máy kia; nhận lời thì trận mới, chủ phòng và khách mới, '
        'cùng màn; về sảnh thì màn trận đóng đúng một lần', (tester) async {
      await boot(tester);
      await challenge(tester, a, b);
      final ha = screen(tester, a), hb = screen(tester, b);
      final oldA = ha.game, oldB = hb.game, link = ha.plan.link;
      await guestWins(tester, a, b);
      await untilFound(tester, a.within(find.text('Bình wins')));
      await untilFound(tester, b.within(find.text('Bình wins')));
      // Bình thách lại từ thẻ kết quả: An thấy lời thách ngay trên màn kết quả
      await tester.tap(b.within(find.byKey(const ValueKey('versus_rematch'))));
      await frames(tester, 30);
      expect(b.within(find.text('Waiting for an answer…')), findsOneWidget);
      expect(find.text('Bình sends a challenge'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('incoming_accept')));
      await frames(tester, 40);
      expect(find.text('Bình sends a challenge'), findsNothing);
      // cùng màn (sảnh không mở màn mới, màn trận chưa đóng), trận mới: người thách lại là chủ phòng
      expect((a.calls, a.done, b.calls, b.done), (1, 0, 1, 0));
      expect(identical(screen(tester, a), ha), isTrue);
      expect((ha.role, hb.role), (VersusRole.guest, VersusRole.host));
      expect(identical(ha.game, oldA) || identical(hb.game, oldB), isFalse);
      expect(identical(ha.plan.link, link), isTrue);
      expect(find.textContaining('wins'), findsNothing);
      // trận cũ đã gỡ hẳn; trận mới nối mạng
      expect((oldA.onTick, oldB.onTick), (null, null));
      expect(ha.game.onTick, isNotNull);
      expect(hb.game.onTick, isNotNull);
      // trận mới đánh được tới kết quả: An (khách lần này) thắng
      await guestWins(tester, b, a);
      await untilFound(tester, a.within(find.text('An wins')));
      await untilFound(tester, b.within(find.text('An wins')));
      await tester.tap(a.within(find.byKey(const ValueKey('versus_leave'))));
      await tester.tap(b.within(find.byKey(const ValueKey('versus_leave'))));
      await frames(tester, 40);
      expect((a.calls, a.done, b.calls, b.done), (1, 1, 1, 1));
      expect(link.closed, isTrue);
      await shutdown(tester);
    });

    testWidgets('cùng bấm đấu lại một lúc: một máy nhường, trận mới ở cả hai máy (một chủ phòng, một khách), không ai '
        'bị báo bận, không hiện thẻ lời thách', (tester) async {
      await boot(tester);
      await challenge(tester, a, b);
      final ha = screen(tester, a), hb = screen(tester, b);
      final oldA = ha.game, oldB = hb.game;
      await guestWins(tester, a, b);
      await untilFound(tester, a.within(find.text('Bình wins')));
      await untilFound(tester, b.within(find.text('Bình wins')));
      // hai lời thách cùng đi trước khi lời nào tới máy kia (bấm trong cùng một lượt, chưa giao gói)
      VoidCallback again(Phone p) =>
          tester.widget<InkButton>(p.within(find.byKey(const ValueKey('versus_rematch')))).onTap!;
      final ta = again(a), tb = again(b);
      ta();
      tb();
      await frames(tester, 40);
      expect(find.textContaining('sends a challenge'), findsNothing);
      expect(find.textContaining('wins'), findsNothing);
      expect(identical(ha.game, oldA) || identical(hb.game, oldB), isFalse);
      expect({ha.role, hb.role}, {VersusRole.host, VersusRole.guest});
      expect((a.calls, a.done, b.calls, b.done), (1, 0, 1, 0));
      await shutdown(tester);
    });

    testWidgets('nút quay lại hệ thống giữa trận: mở thẻ hỏi đầu hàng (không rời), bấm lại thì đóng thẻ; có kết quả '
        'thì về sảnh như cũ', (tester) async {
      await boot(tester);
      await challenge(tester, a, b);
      final ha = screen(tester, a);
      await toFight(tester, a);
      final nav = tester.state<NavigatorState>(a.within(find.byType(Navigator)).first);
      await nav.maybePop();
      await frames(tester, 10);
      expect(a.within(find.byType(VersusDuelScreen)), findsOneWidget);
      expect(a.within(find.byType(SurrenderCard)), findsOneWidget);
      // trận không dừng trong lúc hỏi; máy kia không thấy gì
      expect(ha.game.paused, isFalse);
      expect(ha.game.onTick, isNotNull);
      expect(b.within(find.byType(SurrenderCard)), findsNothing);
      expect(find.byType(VersusLostCard), findsNothing);
      await nav.maybePop();
      await frames(tester, 10);
      expect(a.within(find.byType(SurrenderCard)), findsNothing);
      expect(a.within(find.byKey(const ValueKey('versus_surrender'))), findsOneWidget);
      // quay lại lần nữa rồi xác nhận: An thua cả trận
      await nav.maybePop();
      await frames(tester, 10);
      await tester.tap(a.within(find.byKey(const ValueKey('surrender_confirm'))));
      await untilFound(tester, a.within(find.text('Bình wins')));
      await untilFound(tester, b.within(find.text('Bình wins')));
      // có kết quả: nút quay lại về sảnh như nút trên thẻ
      await nav.maybePop();
      await frames(tester, 40);
      expect(a.within(find.byType(VersusDuelScreen)), findsNothing);
      expect(a.within(find.byKey(const ValueKey('lobby_notice'))), findsNothing);
      expect((a.calls, a.done), (1, 1));
      expect(b.within(find.text('An left')), findsOneWidget);
      await shutdown(tester);
    });

    testWidgets('chủ phòng đầu hàng (nút trên HUD, xác nhận): khách thắng ở cả hai máy, thẻ ghi chủ phòng đầu hàng; '
        'đấu lại được', (tester) async {
      await boot(tester);
      await challenge(tester, a, b);
      final ha = screen(tester, a), hb = screen(tester, b);
      await toFight(tester, a);
      // tiến trình bỏ chiến tích giao hữu (chỉ hai bộ đếm thắng, thua của mình được ghi)
      String bare(Progress p) => ({...p.toJson()}..remove('duelW')..remove('duelL')).toString();
      final hb0 = bare(a.progress), gb0 = bare(b.progress);
      expect(a.within(find.byKey(const ValueKey('versus_surrender'))), findsOneWidget);
      expect(b.within(find.byKey(const ValueKey('versus_surrender'))), findsOneWidget);
      await tester.tap(a.within(find.byKey(const ValueKey('versus_surrender'))));
      await frames(tester, 10);
      // huỷ: thẻ đóng, trận chạy tiếp
      await tester.tap(a.within(find.byKey(const ValueKey('surrender_cancel'))));
      await frames(tester, 10);
      expect(find.byType(SurrenderCard), findsNothing);
      expect(ha.game.versusResult.value, isNull);
      await tester.tap(a.within(find.byKey(const ValueKey('versus_surrender'))));
      await frames(tester, 10);
      await tester.tap(a.within(find.byKey(const ValueKey('surrender_confirm'))));
      await untilFound(tester, a.within(find.text('Bình wins')));
      await untilFound(tester, b.within(find.text('Bình wins')));
      expect(a.within(find.text('An surrendered')), findsOneWidget);
      expect(b.within(find.text('An surrendered')), findsOneWidget);
      expect((ha.game.versusResult.value!.won, hb.game.versusResult.value!.won), (false, true));
      expect(find.byKey(const ValueKey('versus_surrender')), findsNothing);
      // không thưởng, không ghi tiến trình; chỉ đếm chiến tích: chủ phòng đầu hàng là thua, khách thắng
      expect((bare(a.progress), bare(b.progress)), (hb0, gb0));
      expect((a.progress.duelWins, a.progress.duelLosses, b.progress.duelWins, b.progress.duelLosses), (0, 1, 1, 0));
      // đấu lại như sau trận thường: trận mới có lại nút đầu hàng, không còn dòng đầu hàng
      await tester.tap(b.within(find.byKey(const ValueKey('versus_rematch'))));
      await frames(tester, 30);
      await tester.tap(find.byKey(const ValueKey('incoming_accept')));
      await frames(tester, 40);
      expect(find.byKey(const ValueKey('versus_surrendered')), findsNothing);
      expect(a.within(find.byKey(const ValueKey('versus_surrender'))), findsOneWidget);
      expect(b.within(find.byKey(const ValueKey('versus_surrender'))), findsOneWidget);
      await shutdown(tester);
    });

    testWidgets('khách đầu hàng: chủ phòng thắng ở cả hai máy, thẻ ghi khách đầu hàng; về sảnh như thường',
        (tester) async {
      await boot(tester);
      await challenge(tester, a, b);
      final ha = screen(tester, a), hb = screen(tester, b);
      await toFight(tester, a);
      await tester.tap(b.within(find.byKey(const ValueKey('versus_surrender'))));
      await frames(tester, 10);
      await tester.tap(b.within(find.byKey(const ValueKey('surrender_confirm'))));
      await frames(tester, 1);
      // đã đầu hàng, chờ tin hết trận: hết nút, không hỏi lại
      expect(b.within(find.byKey(const ValueKey('versus_surrender'))), findsNothing);
      await untilFound(tester, a.within(find.text('An wins')));
      await untilFound(tester, b.within(find.text('An wins')));
      expect(a.within(find.text('Bình surrendered')), findsOneWidget);
      expect(b.within(find.text('Bình surrendered')), findsOneWidget);
      expect((ha.game.versusResult.value!.won, hb.game.versusResult.value!.won), (true, false));
      await tester.tap(a.within(find.byKey(const ValueKey('versus_leave'))));
      await tester.tap(b.within(find.byKey(const ValueKey('versus_leave'))));
      await frames(tester, 40);
      expect((a.calls, a.done, b.calls, b.done), (1, 1, 1, 1));
      expect(find.byKey(const ValueKey('lobby_notice')), findsNothing);
      await shutdown(tester);
    });

    testWidgets('đầu hàng lúc lễ mở màn: được', (tester) async {
      await boot(tester);
      await challenge(tester, a, b);
      expect(screen(tester, a).game.phase, isNot(Phase.fight));
      await tester.tap(b.within(find.byKey(const ValueKey('versus_surrender'))));
      await frames(tester, 4);
      await tester.tap(b.within(find.byKey(const ValueKey('surrender_confirm'))));
      await untilFound(tester, a.within(find.text('Bình surrendered')));
      await untilFound(tester, b.within(find.text('Bình surrendered')));
      await shutdown(tester);
    });

    testWidgets('khách mất kết nối trước khi tin hết trận tới: chủ phòng có kết quả, khách thẻ mất kết nối',
        (tester) async {
      await boot(tester);
      await challenge(tester, a, b);
      final ha = screen(tester, a), hb = screen(tester, b);
      await guestWins(tester, a, b);
      // nhát kết hiệp đã tính ở chủ phòng, dấu kết trận đã đóng, kết quả chưa ra (2,4 giây sau dấu): rớt mạng
      for (var i = 0; i < 900 && !ha.game.stampShown; i++) {
        await frames(tester, 1);
      }
      expect(ha.game.versusResult.value, isNull);
      net.cut = true;
      await untilFound(tester, a.within(find.text('Bình wins')));
      await untilFound(tester, b.within(find.text('Connection lost')));
      expect(b.within(find.textContaining('wins')), findsNothing);
      expect(hb.game.versusResult.value, isNull);
      await frames(tester, 240);
      // thẻ mỗi bên giữ nguyên, không đổi qua lại
      expect(a.within(find.text('Bình wins')), findsOneWidget);
      expect(b.within(find.byType(VersusLostCard)), findsOneWidget);
      expect(b.within(find.byType(VersusResultCard)), findsNothing);
      await shutdown(tester);
    });

    testWidgets('chỉ thoáng mất focus (inactive: kéo Trung tâm điều khiển quá 3 giây): trận vẫn chạy, không mất '
        'kết nối',
        (tester) async {
      await boot(tester);
      await challenge(tester, a, b);
      final ha = screen(tester, a), hb = screen(tester, b);
      await toFight(tester, a);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await frames(tester, 2);
      expect((ha.game.paused, hb.game.paused), (false, false));
      final gt = ha.game.gt;
      await frames(tester, (3500 / 16).ceil());
      expect(ha.game.gt, greaterThan(gt));
      expect(find.text('Connection lost'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await frames(tester, 4);
      expect(find.text('Connection lost'), findsNothing);
      expect((ha.game.paused, hb.game.paused), (false, false));
      await shutdown(tester);
    });

    testWidgets('app xuống nền: vòng game dừng; lên lại mà kết nối đã chết thì thẻ mất kết nối', (tester) async {
      await boot(tester);
      await challenge(tester, a, b);
      final ha = screen(tester, a), hb = screen(tester, b);
      await toFight(tester, a);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await frames(tester, 2);
      expect((ha.game.paused, hb.game.paused), (true, true));
      final gt = ha.game.gt;
      net.cut = true;
      await frames(tester, (3500 / 16).ceil());
      expect(ha.game.gt, gt);
      expect(find.text('Connection lost'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await frames(tester, 4);
      expect(a.within(find.text('Connection lost')), findsOneWidget);
      expect(b.within(find.text('Connection lost')), findsOneWidget);
      // đã mất kết nối: xuống nền rồi lên lại không chạy lại vòng game
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await frames(tester, 2);
      expect((ha.game.paused, hb.game.paused), (true, true));
      await shutdown(tester);
    });
  });
}

Future<void> frames(WidgetTester tester, int n) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}
