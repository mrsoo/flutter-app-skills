import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/app/screens/duel_lobby_screen.dart';
import 'package:one_blade/app/screens/hero_name_field.dart';
import 'package:one_blade/app/screens/player_card_view.dart';
import 'package:one_blade/app/screens/scroll_info_card.dart' show moveScore;
import 'package:one_blade/app/strings.dart';
import 'package:one_blade/app/ui_kit.dart';
import 'package:one_blade/game/moves.dart';
import 'package:one_blade/net/ble_fake.dart';
import 'package:one_blade/net/ble_radio.dart';
import 'package:one_blade/net/ble_transport.dart';
import 'package:one_blade/net/lobby_controller.dart';
import 'package:one_blade/net/loopback_transport.dart';
import 'package:one_blade/net/net_route.dart';
import 'package:one_blade/net/protocol.dart';
import 'package:one_blade/net/transport.dart';

/// Đường truyền giả chỉ phát một danh sách người cho sẵn (gói hiện diện lạ từ mạng).
class _FixedPeers implements MatchTransport {
  _FixedPeers(this.list, {this.fails = 0});

  final List<Peer> list;

  /// Số lần mở đầu tiên hỏng (mạng tắt).
  int fails;

  @override
  Stream<List<Peer>> get peers => Stream.value(list);

  @override
  Stream<MatchLink> get incoming => const Stream.empty();

  @override
  Future<void> start(Presence me) async {
    if (fails-- > 0) throw StateError('no network');
  }

  @override
  void update(Presence me) {}

  @override
  Future<MatchLink> connect(Peer p) => Future.error(StateError('no route'));

  @override
  Future<void> stop() async {}
}

/// Hỏi Wi-Fi giả; [on] đổi được giữa chừng.
class _Wifi implements WifiProbe {
  _Wifi(this.on);

  bool on;

  @override
  Future<bool> hasWifi() async => on;
}

/// Đường Bluetooth giả bị chặn lần mở đầu ([fails] lần) với lý do [reason], sau đó như mạng giả thường.
class _Blocked extends LoopbackTransport {
  _Blocked(super.net, this.reason);

  final BleBlock reason;
  int fails = 1;

  @override
  Future<void> start(Presence me) async {
    if (fails-- > 0) throw BleBlocked(reason);
    await super.start(me);
  }
}

/// Đường Bluetooth giả chờ [gate] mới mở (máy đang hỏi quyền Bluetooth); [block]: mở xong thì bị chặn.
class _Gated extends LoopbackTransport {
  _Gated(super.net, {this.block});

  final BleBlock? block;
  final gate = Completer<void>();

  @override
  Future<void> start(Presence me) async {
    await gate.future;
    if (block != null) throw BleBlocked(block!);
    await super.start(me);
  }
}

void main() {
  Widget app(Widget page) => MaterialApp(home: page);

  LobbyController other(LoopbackNet net, String name) =>
      LobbyController(transport: LoopbackTransport(net), progress: Progress()..setHeroName(name), id: name);

  /// Khung màn điện thoại (390×844 điểm) như ảnh soi: thẻ nổi đủ chỗ như trên máy thật.
  void phone(WidgetTester tester) {
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// Chọn sân [id] trên thẻ trang bị: lật dải sân tới nút đó (chữ font test rộng hơn font thật) rồi chạm.
  Future<void> pickArena(WidgetTester tester, String id) async {
    for (var i = 0; i < 50 && find.byKey(ValueKey('arena_$id')).evaluate().isEmpty; i++) {
      await tester.tap(find.byKey(const ValueKey('arena_next')));
      await tester.pump();
    }
    await tester.tap(find.byKey(ValueKey('arena_$id')));
    await tester.pump();
  }

  /// Chạy vài khung để lời nhắn qua mạng giả (giao ở microtask) tới nơi và thẻ nổi hiện xong.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  testWidgets('chưa có tên: sảnh mở ô đặt tên trước; đặt xong mới hiện danh sách', (tester) async {
    final net = LoopbackNet(auto: true);
    final b = other(net, 'Bình');
    await b.start();
    final p = Progress();
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: p, transport: LoopbackTransport(net), onMatch: (_, _, _) async {})));
    await settle(tester);
    expect(find.byType(HeroNameRow), findsOneWidget);
    expect(find.text('Bình'), findsNothing);
    // chưa có ai thấy máy này (chưa báo hiện diện khi chưa có tên)
    expect(b.peers, isEmpty);
    await tester.enterText(find.byType(TextField), 'Thanh Phong');
    await tester.tap(find.byKey(const ValueKey('lobby_name_ok')));
    await settle(tester);
    expect(p.heroName, 'Thanh Phong');
    expect(find.text('Bình'), findsOneWidget);
    expect(b.peers.single.presence.name, 'Thanh Phong');
    await tester.pumpWidget(const SizedBox());
    await b.stop();
    await tester.pump();
  });

  testWidgets('cổng đặt tên: ô trống mà bấm triện thì nhận tên gợi ý đang hiện', (tester) async {
    final p = Progress();
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: p, transport: LoopbackTransport(LoopbackNet(auto: true)), onMatch: (_, _, _) async {}, seed: 2)));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('lobby_name_ok')));
    await tester.pump();
    expect(p.heroName, isNotEmpty);
    expect(find.byType(HeroNameRow), findsNothing);
    expect(find.byKey(const ValueKey('lobby_me')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('không ai gần: lời dặn cùng Wi-Fi', (tester) async {
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: LoopbackTransport(LoopbackNet(auto: true)),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    expect(find.byKey(const ValueKey('lobby_empty')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('chạm một người: thẻ trang bị; thách ba hiệp; bị từ chối thì báo trên thẻ; đóng thẻ thì đóng kết nối',
      (tester) async {
    phone(tester);
    final net = LoopbackNet(auto: true);
    final b = other(net, 'Bình');
    await b.start();
    final me = Progress()
      ..setHeroName('Thanh Phong')
      ..winBout('bamboo', 3);
    await tester.pumpWidget(
        app(DuelLobbyScreen(progress: me, transport: LoopbackTransport(net), onMatch: (_, _, _) async {})));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('peer_Bình')));
    await settle(tester);
    expect(find.byType(PlayerCardView), findsOneWidget);
    // máu hai bên (họ, mình) ở đầu thẻ
    expect(
        find.descendant(of: find.byKey(const ValueKey('card_hp')), matching: find.textContaining(RegExp(r'^HP \d+$'))),
        findsOneWidget);
    expect(find.byKey(const ValueKey('card_my_hp')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('format_3')));
    await pickArena(tester, 'bamboo');
    await tester.tap(find.byKey(const ValueKey('challenge')));
    await settle(tester);
    expect((b.incoming!.bestOf, b.incoming!.region, b.incoming!.card.name), (3, 'bamboo', 'Thanh Phong'));
    b.decline();
    await settle(tester);
    expect(tester.widget<Text>(find.byKey(const ValueKey('card_notice'))).data, 'Bình declined.');
    expect(b.incoming, isNull);
    expect(b.busy, isFalse);
    // đóng thẻ (nút quay lại của thẻ): chào về, kết nối đóng ở cả hai đầu
    await tester.tap(find.byKey(const ValueKey('card_close')));
    await settle(tester);
    expect(find.byType(PlayerCardView), findsNothing);
    expect(find.text('Bình declined.'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await b.stop();
    await tester.pump();
  });

  testWidgets('đóng thẻ khi lời thách đang chờ: rút lời thách, không báo mất kết nối', (tester) async {
    phone(tester);
    final net = LoopbackNet(auto: true);
    final b = other(net, 'Bình');
    await b.start();
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: LoopbackTransport(net),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('peer_Bình')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('challenge')));
    await settle(tester);
    expect(b.incoming, isNotNull);
    await tester.tap(find.byKey(const ValueKey('card_close')));
    await settle(tester);
    expect(find.byType(PlayerCardView), findsNothing);
    expect(find.text('Connection lost'), findsNothing);
    expect(find.byKey(const ValueKey('lobby_notice')), findsNothing);
    expect(b.incoming, isNull);
    await tester.pumpWidget(const SizedBox());
    await b.stop();
    await tester.pump();
  });

  testWidgets('dải sân: vừa khung thì đứng yên, không mũi tên; nhiều vùng thì lật theo nút trọn, chọn vùng nào '
      'cũng hiện trọn nút đó', (tester) async {
    phone(tester);
    final net = LoopbackNet(auto: true);
    final b = other(net, 'Bình');
    await b.start();
    final few = Progress()..setHeroName('Thanh Phong');
    await tester.pumpWidget(
        app(DuelLobbyScreen(progress: few, transport: LoopbackTransport(net), onMatch: (_, _, _) async {})));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('peer_Bình')));
    await settle(tester);
    expect(find.byKey(const ValueKey('arena_dojo')), findsOneWidget);
    expect(find.byKey(const ValueKey('arena_next')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    // cả miền 1 đã thắng: bảy vùng, không vừa khung
    final many = Progress()..setHeroName('Thanh Phong');
    for (final id in ['bamboo', 'ferry', 'terraces', 'pass', 'market', 'temple']) {
      many.winBout(id, 1);
    }
    await tester.pumpWidget(
        app(DuelLobbyScreen(progress: many, transport: LoopbackTransport(net), onMatch: (_, _, _) async {})));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('peer_Bình')));
    await settle(tester);
    final strip = tester.getRect(find.byKey(const ValueKey('arena_prev'))).right;
    final stripEnd = tester.getRect(find.byKey(const ValueKey('arena_next'))).left;
    void wholeChipsOnly() {
      for (final e in find.byWidgetPredicate((w) => w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('arena_') &&
          !['arena_prev', 'arena_next'].contains((w.key! as ValueKey<String>).value)).evaluate()) {
        final r = tester.getRect(find.byWidget(e.widget));
        expect(r.left, greaterThanOrEqualTo(strip));
        expect(r.right, lessThanOrEqualTo(stripEnd));
      }
    }

    wholeChipsOnly();
    expect(find.byKey(const ValueKey('arena_temple')), findsNothing);
    // lật tới vùng cuối, chọn nó: nút đó trọn trong khung
    for (var i = 0; i < 7 && find.byKey(const ValueKey('arena_temple')).evaluate().isEmpty; i++) {
      await tester.tap(find.byKey(const ValueKey('arena_next')));
      await tester.pump();
      wholeChipsOnly();
    }
    await tester.tap(find.byKey(const ValueKey('arena_temple')));
    await tester.pump();
    wholeChipsOnly();
    await tester.tap(find.byKey(const ValueKey('challenge')));
    await settle(tester);
    expect(b.incoming!.region, 'temple');
    b.decline();
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    await b.stop();
    await tester.pump();
  });

  testWidgets('nút "?" theo nền tảng: iPhone chỉ đường Mạng cục bộ, Android dặn mạng khách; võ đài vắng chỉ một câu',
      (tester) async {
    Future<void> show(TargetPlatform platform) async {
      debugDefaultTargetPlatformOverride = platform;
      await tester.pumpWidget(app(DuelLobbyScreen(
          progress: Progress()..setHeroName('Thanh Phong'),
          transport: LoopbackTransport(LoopbackNet(auto: true)),
          onMatch: (_, _, _) async {})));
      await settle(tester);
      // chi tiết kỹ thuật chỉ có trong nút "?"
      expect(find.textContaining('Mobile data'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('lobby_help')));
      await tester.pump();
      expect(find.textContaining('Both phones on the same Wi-Fi, both in the Arena. Mobile data does not work.'),
          findsOneWidget);
    }

    await show(TargetPlatform.iOS);
    expect(tester.widget<Text>(find.byKey(const ValueKey('lobby_empty'))).data,
        'The arena is empty. Wait for a swordsman.');
    expect(find.textContaining('Local Network'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await show(TargetPlatform.android);
    expect(find.textContaining('Local Network'), findsNothing);
    expect(find.textContaining('Guest networks'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('app xuống nền: rời sảnh (máy khác thôi thấy); lên lại thì mở lại sảnh', (tester) async {
    final net = LoopbackNet(auto: true);
    final b = other(net, 'Bình');
    await b.start();
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: LoopbackTransport(net),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    expect(b.peers.single.presence.name, 'Thanh Phong');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await settle(tester);
    // chỉ thoáng mất focus (kéo Trung tâm điều khiển): vẫn trong sảnh
    expect(b.peers, hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await settle(tester);
    // nằm nền không vẽ khung nào: chỉ kiểm phía máy kia
    expect(b.peers, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(b.peers.single.presence.name, 'Thanh Phong');
    expect(find.text('Bình'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await b.stop();
    await tester.pump();
  });

  testWidgets('ô đặt tên: gõ xong rồi rời màn ngay (chưa mất focus) thì tên vẫn được ghi', (tester) async {
    final p = Progress();
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: p, transport: LoopbackTransport(LoopbackNet(auto: true)), onMatch: (_, _, _) async {})));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Thanh Phong');
    await tester.pump();
    expect(p.heroName, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(p.heroName, 'Thanh Phong');
  });

  testWidgets('mở đường truyền hỏng: báo không kết nối được, nút thử lại mở được sảnh', (tester) async {
    phone(tester);
    final p = Peer(
        Presence(id: 'Bình', name: 'Bình', crest: 'x', sword: 'x', blade: 'x', catalog: kCatalog), '10.0.0.9', 0);
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: _FixedPeers([p], fails: 1),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    expect(tester.widget<Text>(find.byKey(const ValueKey('lobby_notice'))).data, 'Could not connect');
    await tester.tap(find.byKey(const ValueKey('lobby_retry')));
    await settle(tester);
    expect(find.byKey(const ValueKey('lobby_notice')), findsNothing);
    expect(find.text('Bình'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('lời thách đến: nút quay lại hệ thống là từ chối, thẻ không hiện lại', (tester) async {
    phone(tester);
    final net = LoopbackNet(auto: true);
    final h = other(net, 'Hắc Long');
    await h.start();
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: LoopbackTransport(net),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    final (link, _, _) = await h.open(h.peers.single);
    Notice? got;
    h.challenge(link, bestOf: 1, region: 'dojo').then((n) => got = n);
    await settle(tester);
    expect(find.text('Hắc Long sends a challenge'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('Hắc Long sends a challenge'), findsNothing);
    expect(got, Notice.declined);
    // sảnh vẫn mở (nút quay lại không thoát sảnh khi đang có lời thách)
    expect(find.byKey(const ValueKey('lobby_me')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await h.stop();
    await tester.pump();
  });

  testWidgets('lời thách đến: hiện thẻ người thách; nhận lời thì vào trận', (tester) async {
    phone(tester);
    final net = LoopbackNet(auto: true);
    final h = other(net, 'Hắc Long');
    await h.start();
    final plans = <MatchPlan>[];
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: LoopbackTransport(net),
        onMatch: (_, _, m) async => plans.add(m))));
    await settle(tester);
    final (link, _, _) = await h.open(h.peers.single);
    final f = h.challenge(link, bestOf: 3, region: 'dojo');
    await settle(tester);
    expect(find.text('Hắc Long sends a challenge'), findsOneWidget);
    expect(find.byKey(const ValueKey('incoming_left')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('incoming_accept')));
    await settle(tester);
    expect(await f, isNull);
    await settle(tester);
    expect(find.text('Hắc Long sends a challenge'), findsNothing);
    expect(plans.single.them.name, 'Hắc Long');
    expect(plans.single.bestOf, 3);
    // màn trận (ở đây xong ngay) đóng: sảnh tự về sảnh, đóng kết nối trận
    await settle(tester);
    expect(plans.single.link.closed, isTrue);
    await tester.pumpWidget(const SizedBox());
    await h.stop();
    await tester.pump();
  });

  testWidgets('lời thách đến hết 30 giây: thẻ tự đóng, người thách nhận "không trả lời"', (tester) async {
    final net = LoopbackNet(auto: true);
    final h = other(net, 'Hắc Long');
    await h.start();
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: LoopbackTransport(net),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    final (link, _, _) = await h.open(h.peers.single);
    Notice? got;
    h.challenge(link, bestOf: 1, region: 'dojo').then((n) => got = n);
    await settle(tester);
    expect(find.text('Hắc Long sends a challenge'), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);
    expect(find.text('Hắc Long sends a challenge'), findsNothing);
    expect(got, Notice.timeout);
    await tester.pumpWidget(const SizedBox());
    await h.stop();
    await tester.pump();
  });

  testWidgets('quyền phổ trên thẻ: một hàng gọn (nút giá phổ kèm số), chạm mở thẻ đủ danh sách; lời thách hết hạn '
      'khi thẻ danh sách đang mở thì đóng cả hai', (tester) async {
    phone(tester);
    final net = LoopbackNet(auto: true);
    final h = other(net, 'Hắc Long');
    for (final m in kMoves.take(20)) {
      for (var i = 0; i < kMastery; i++) {
        h.progress.practice(m.id);
      }
    }
    await h.start();
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: LoopbackTransport(net),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    final (link, _, _) = await h.open(h.peers.single);
    h.challenge(link, bestOf: 1, region: 'dojo');
    await settle(tester);
    // hàng quyền phổ một hàng: số quyển trên nút, cạnh đó các cuộn phổ mạnh nhất (không chữ) cao bằng nút
    expect(tester.widget<InkButton>(find.byKey(const ValueKey('card_scrolls_more'))).label, '20');
    final line = tester.getSize(find.byKey(const ValueKey('card_scrolls')));
    expect(line.height, lessThanOrEqualTo(46));
    await tester.tap(find.byKey(const ValueKey('card_scrolls_more')));
    await settle(tester);
    expect(find.byKey(const ValueKey('scrolls_card')), findsOneWidget);
    // xếp từ mạnh tới yếu: hàng đầu là quyển điểm cao nhất
    final best = (kMoves.take(20).toList()..sort((a, b) => moveScore(b).compareTo(moveScore(a)))).first;
    expect(find.byKey(ValueKey('scrolls_row_${best.id}')), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);
    expect(find.text('Hắc Long sends a challenge'), findsNothing);
    expect(find.byKey(const ValueKey('scrolls_card')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await h.stop();
    await tester.pump();
  });

  testWidgets('kết nối của thẻ đóng khi thẻ đang mở (người kia rời sảnh): báo mất kết nối ngay, khoá nút thách',
      (tester) async {
    phone(tester);
    final net = LoopbackNet(auto: true);
    final b = other(net, 'Bình');
    await b.start();
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: LoopbackTransport(net),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('peer_Bình')));
    await settle(tester);
    expect(find.byKey(const ValueKey('card_notice')), findsNothing);
    expect(tester.widget<InkButton>(find.byKey(const ValueKey('challenge'))).onTap, isNotNull);
    await b.stop();
    await settle(tester);
    expect(tester.widget<Text>(find.byKey(const ValueKey('card_notice'))).data, 'Connection lost');
    expect(tester.widget<InkButton>(find.byKey(const ValueKey('challenge'))).onTap, isNull);
    await tester.tap(find.byKey(const ValueKey('challenge')));
    await settle(tester);
    expect(find.byKey(const ValueKey('card_waiting')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('đang chờ trả lời: nút thách giữ nhãn ngắn thành chấm mực, lời chờ là dòng chữ ngoài nút',
      (tester) async {
    phone(tester);
    final net = LoopbackNet(auto: true);
    final b = other(net, 'Bình');
    await b.start();
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: LoopbackTransport(net),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('peer_Bình')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ink_wait_dots')), findsNothing);
    expect(find.byKey(const ValueKey('card_waiting')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('challenge')));
    await settle(tester);
    expect(find.descendant(of: find.byKey(const ValueKey('challenge')), matching: find.byType(InkWaitDots)),
        findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('card_waiting'))).data, 'Waiting for Bình…');
    b.decline();
    await settle(tester);
    expect(find.byKey(const ValueKey('card_waiting')), findsNothing);
    expect(find.byType(InkWaitDots), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await b.stop();
    await tester.pump();
  });

  testWidgets('gói hiện diện lạ (gia huy, kiếm không có trong bản này; khác phiên bản): vẫn vẽ được, khoá hàng; '
      'nối hỏng thì thẻ báo không kết nối được', (tester) async {
    phone(tester);
    Peer peer(String id, {int net = kNetVersion}) => Peer(
        Presence(id: id, name: id, crest: '../x', sword: 'laser_sword', blade: '?', net: net, catalog: kCatalog),
        '10.0.0.9',
        0);
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: _FixedPeers([peer('Lạ'), peer('Cũ', net: kNetVersion - 1)]),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Lạ'), findsOneWidget);
    expect(find.text('Cũ'), findsOneWidget);
    // khác phiên bản: chạm không mở thẻ
    await tester.tap(find.byKey(const ValueKey('peer_Cũ')));
    await settle(tester);
    expect(find.byType(GearCardSheet), findsNothing);
    // nối hỏng: thẻ báo không kết nối được
    await tester.tap(find.byKey(const ValueKey('peer_Lạ')));
    await settle(tester);
    expect(tester.widget<Text>(find.byKey(const ValueKey('card_connecting'))).data, 'Could not connect');
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('người đang bận: hàng mờ, chạm không mở thẻ', (tester) async {
    final net = LoopbackNet(auto: true);
    final b = other(net, 'Bình'), c = other(net, 'Cường');
    await b.start();
    await c.start();
    await tester.pumpWidget(app(DuelLobbyScreen(
        progress: Progress()..setHeroName('Thanh Phong'),
        transport: LoopbackTransport(net),
        onMatch: (_, _, _) async {})));
    await settle(tester);
    // Bình thách Cường: cả hai bận khi chờ trả lời
    final (link, _, _) = await b.open(b.peers.firstWhere((p) => p.presence.name == 'Cường'));
    b.challenge(link, bestOf: 1, region: 'dojo');
    await settle(tester);
    expect(find.text('Busy right now'), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('peer_Bình')));
    await settle(tester);
    expect(find.byType(PlayerCardView), findsNothing);
    c.decline();
    await settle(tester);
    expect(find.text('Busy right now'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await b.stop();
    await c.stop();
    await tester.pump();
  });

  group('chọn đường theo Wi-Fi (spec Bluetooth mục 2, 5)', () {
    late LoopbackNet wifiNet, bleNet;
    late _Wifi wifi;

    setUp(() {
      wifiNet = LoopbackNet(auto: true);
      bleNet = LoopbackNet(auto: true);
      wifi = _Wifi(true);
    });

    Widget lobby({MatchTransport? ble, Future<void> Function(BuildContext, LobbyController, MatchPlan)? onMatch}) =>
        app(DuelLobbyScreen(
            progress: Progress()..setHeroName('Thanh Phong'),
            transportFor: (r) => r == NetRoute.wifi ? LoopbackTransport(wifiNet) : ble ?? LoopbackTransport(bleNet),
            routes: RouteWatch(wifi, forced: ''),
            onMatch: onMatch ?? (_, _, _) async {}));

    Future<void> done(WidgetTester tester, List<LobbyController> others) async {
      await tester.pumpWidget(const SizedBox());
      for (final c in others) {
        await c.stop();
      }
      await tester.pump();
    }

    testWidgets('không có Wi-Fi: sảnh chạy Bluetooth, đầu sảnh icon Bluetooth, chỉ thấy người bên Bluetooth',
        (tester) async {
      phone(tester);
      wifi.on = false;
      final b = other(bleNet, 'Bình'), w = other(wifiNet, 'Wi');
      await b.start();
      await w.start();
      await tester.pumpWidget(lobby());
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_route_ble')), findsOneWidget);
      expect(find.text('Bình'), findsOneWidget);
      expect(find.text('Wi'), findsNothing);
      await done(tester, [b, w]);
    });

    testWidgets('Wi-Fi tắt khi đang ở sảnh: tự chuyển Bluetooth, danh sách làm mới; bật lại thì về Wi-Fi',
        (tester) async {
      phone(tester);
      final b = other(bleNet, 'Bình'), w = other(wifiNet, 'Wi');
      await b.start();
      await w.start();
      await tester.pumpWidget(lobby());
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_route_wifi')), findsOneWidget);
      expect(find.text('Wi'), findsOneWidget);
      wifi.on = false;
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_route_ble')), findsOneWidget);
      expect(find.text('Bình'), findsOneWidget);
      expect(find.text('Wi'), findsNothing);
      expect(w.peers, isEmpty, reason: 'máy bên Wi-Fi thôi thấy mình');
      wifi.on = true;
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_route_wifi')), findsOneWidget);
      expect(find.text('Wi'), findsOneWidget);
      await done(tester, [b, w]);
    });

    testWidgets('Wi-Fi mất một nhịp hỏi (chập chờn): không đổi đường, không mở Bluetooth, lời thách qua Wi-Fi đang chờ '
        'còn nguyên', (tester) async {
      phone(tester);
      var bleMade = 0;
      final h = other(wifiNet, 'Hắc Long');
      await h.start();
      await tester.pumpWidget(app(DuelLobbyScreen(
          progress: Progress()..setHeroName('Thanh Phong'),
          transportFor: (r) {
            if (r == NetRoute.ble) bleMade++;
            return r == NetRoute.wifi ? LoopbackTransport(wifiNet) : LoopbackTransport(bleNet);
          },
          routes: RouteWatch(wifi, forced: ''),
          onMatch: (_, _, _) async {})));
      await settle(tester);
      final (link, _, _) = await h.open(h.peers.single);
      Notice? answer;
      var answered = false;
      unawaited(h.challenge(link, bestOf: 1, region: 'dojo').then((n) {
        answer = n;
        answered = true;
      }));
      await settle(tester);
      expect(find.byKey(const ValueKey('incoming_accept')), findsOneWidget);
      wifi.on = false;
      await tester.pump(const Duration(seconds: 2));
      wifi.on = true;
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_route_wifi')), findsOneWidget);
      expect(bleMade, 0);
      expect(find.byKey(const ValueKey('incoming_accept')), findsOneWidget);
      expect((answered, link.closed), (false, false));
      await tester.tap(find.byKey(const ValueKey('incoming_decline')));
      await settle(tester);
      expect(answer, Notice.declined);
      await done(tester, [h]);
    });

    testWidgets('đang trong trận: Wi-Fi tắt không đổi đường; trận xong mới đổi', (tester) async {
      phone(tester);
      final match = Completer<void>();
      final h = other(wifiNet, 'Hắc Long');
      await h.start();
      await tester.pumpWidget(lobby(onMatch: (_, _, _) => match.future));
      await settle(tester);
      final (link, _, _) = await h.open(h.peers.single);
      final f = h.challenge(link, bestOf: 1, region: 'dojo');
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('incoming_accept')));
      await settle(tester);
      expect(await f, isNull);
      wifi.on = false;
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_route_wifi')), findsOneWidget, reason: 'đang trong trận: không chuyển');
      match.complete();
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_route_ble')), findsOneWidget);
      await done(tester, [h]);
    });

    group('người chơi chọn đường (chạm icon đường ở đầu sảnh)', () {
      testWidgets('chạm: đổi sang đường kia đúng một lần, ghi lại; Wi-Fi bật tắt thôi tự đổi; mở lại sảnh vẫn theo '
          'lựa chọn; chạm nữa thì về Wi-Fi', (tester) async {
        phone(tester);
        final made = <NetRoute>[];
        final me = Progress()..setHeroName('Thanh Phong');
        expect(me.duelRoute, 'auto');
        Widget open() => app(DuelLobbyScreen(
            progress: me,
            transportFor: (r) {
              made.add(r);
              return r == NetRoute.wifi ? LoopbackTransport(wifiNet) : LoopbackTransport(bleNet);
            },
            routes: RouteWatch(wifi, forced: ''),
            onMatch: (_, _, _) async {}));
        final b = other(bleNet, 'Bình'), w = other(wifiNet, 'Wi');
        await b.start();
        await w.start();
        await tester.pumpWidget(open());
        await settle(tester);
        expect(find.text('Wi'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lobby_route_wifi')));
        await settle(tester);
        expect(find.byKey(const ValueKey('lobby_route_ble')), findsOneWidget);
        expect(find.text('Bình'), findsOneWidget);
        expect(find.text('Wi'), findsNothing);
        expect(made, [NetRoute.wifi, NetRoute.ble], reason: 'đổi đường truyền đúng một lần');
        expect(me.duelRoute, 'ble');
        expect(w.peers, isEmpty, reason: 'máy bên Wi-Fi thôi thấy mình');
        // Wi-Fi vẫn bật (tự chọn thì là Wi-Fi), tắt rồi bật: không tự đổi nữa
        await tester.pump(const Duration(seconds: 6));
        wifi.on = false;
        await tester.pump(const Duration(seconds: 6));
        wifi.on = true;
        await tester.pump(const Duration(seconds: 6));
        await settle(tester);
        expect(find.byKey(const ValueKey('lobby_route_ble')), findsOneWidget);
        expect(made, hasLength(2));
        // mở lại sảnh (Wi-Fi đang bật): vào thẳng Bluetooth
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        made.clear();
        await tester.pumpWidget(open());
        await settle(tester);
        expect(find.byKey(const ValueKey('lobby_route_ble')), findsOneWidget);
        expect(made, [NetRoute.wifi, NetRoute.ble], reason: 'đường Wi-Fi dựng sẵn nhưng không mở');
        expect(find.text('Bình'), findsOneWidget);
        expect(w.peers, isEmpty);
        await tester.tap(find.byKey(const ValueKey('lobby_route_ble')));
        await settle(tester);
        expect(find.byKey(const ValueKey('lobby_route_wifi')), findsOneWidget);
        expect(me.duelRoute, 'wifi');
        wifi.on = false;
        await tester.pump(const Duration(seconds: 8));
        await settle(tester);
        expect(find.byKey(const ValueKey('lobby_route_wifi')), findsOneWidget, reason: 'chọn Wi-Fi: không tự sang '
            'Bluetooth khi mất Wi-Fi');
        await done(tester, [b, w]);
      });

      testWidgets('chọn Wi-Fi khi không có Wi-Fi: sảnh trống với lời dặn Wi-Fi; chọn Bluetooth khi Bluetooth tắt: màn '
          'chặn', (tester) async {
        phone(tester);
        wifi.on = false;
        await tester.pumpWidget(lobby(ble: _Blocked(bleNet, BleBlock.off)..fails = 99));
        await settle(tester);
        expect(find.byKey(const ValueKey('lobby_ble_block')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lobby_route_ble')));
        await settle(tester);
        expect(find.byKey(const ValueKey('lobby_route_wifi')), findsOneWidget);
        expect(find.byKey(const ValueKey('lobby_ble_block')), findsNothing);
        expect(find.byKey(const ValueKey('lobby_empty')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lobby_route_wifi')));
        await settle(tester);
        expect(find.byKey(const ValueKey('lobby_ble_block')), findsOneWidget);
        await done(tester, []);
      });

      testWidgets('đang trong trận: chạm icon đường không đổi ngay; trận xong mới đổi', (tester) async {
        phone(tester);
        final match = Completer<void>();
        final me = Progress()..setHeroName('Thanh Phong');
        final h = other(wifiNet, 'Hắc Long');
        await h.start();
        await tester.pumpWidget(app(DuelLobbyScreen(
            progress: me,
            transportFor: (r) => r == NetRoute.wifi ? LoopbackTransport(wifiNet) : LoopbackTransport(bleNet),
            routes: RouteWatch(wifi, forced: ''),
            onMatch: (_, _, _) => match.future)));
        await settle(tester);
        final (link, _, _) = await h.open(h.peers.single);
        final f = h.challenge(link, bestOf: 1, region: 'dojo');
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('incoming_accept')));
        await settle(tester);
        expect(await f, isNull);
        await tester.tap(find.byKey(const ValueKey('lobby_route_wifi')));
        await settle(tester);
        expect(find.byKey(const ValueKey('lobby_route_wifi')), findsOneWidget, reason: 'đang trong trận: không đổi');
        expect((link.closed, me.duelRoute), (false, 'ble'));
        match.complete();
        await settle(tester);
        expect(find.byKey(const ValueKey('lobby_route_ble')), findsOneWidget);
        await done(tester, [h]);
      });
    });

    testWidgets('Bluetooth tắt (iPhone): lời dặn bật ở Cài đặt, nút thử lại; bật rồi thử lại thì vào sảnh',
        (tester) async {
      phone(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      wifi.on = false;
      final b = other(bleNet, 'Bình');
      await b.start();
      await tester.pumpWidget(lobby(ble: _Blocked(bleNet, BleBlock.off)));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsOneWidget);
      expect(find.textContaining('Settings › Bluetooth'), findsOneWidget);
      expect(find.text('Bình'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('lobby_ble_retry')));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsNothing);
      expect(find.text('Bình'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
      await done(tester, [b]);
    });

    testWidgets('máy không có Bluetooth: báo, không có nút thử lại', (tester) async {
      phone(tester);
      wifi.on = false;
      await tester.pumpWidget(lobby(ble: _Blocked(bleNet, BleBlock.unsupported)));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsOneWidget);
      expect(find.byKey(const ValueKey('lobby_ble_retry')), findsNothing);
      await done(tester, []);
    });

    test('cách bật lại theo lý do và loại máy, đủ EN và VI', () {
      for (final lang in ['en', 'vi']) {
        S.lang = lang;
        final texts = {
          for (final b in BleBlock.values)
            for (final p in [TargetPlatform.iOS, TargetPlatform.android, TargetPlatform.macOS]) bleBlockText(b, p),
        };
        expect(texts.every((t) => t.isNotEmpty), isTrue);
      }
      S.lang = 'en';
      expect(bleBlockText(BleBlock.off, TargetPlatform.iOS), contains('Settings › Bluetooth'));
      expect(bleBlockText(BleBlock.denied, TargetPlatform.android), contains('Nearby devices'));
      expect(bleBlockText(BleBlock.denied, TargetPlatform.macOS), contains('Privacy & Security'));
      expect(bleBlockText(BleBlock.locationOff, TargetPlatform.android), contains('Location'));
      S.lang = 'vi';
      expect(bleBlockText(BleBlock.denied, TargetPlatform.android), contains('Thiết bị lân cận'));
      S.lang = 'en';
    });

    testWidgets('đang chờ Bluetooth (lần đầu hỏi quyền): hiện đang chờ, không phải sảnh trống hay màn chặn; xong thì '
        'vào sảnh', (tester) async {
      phone(tester);
      wifi.on = false;
      final b = other(bleNet, 'Bình');
      await b.start();
      final g = _Gated(bleNet);
      await tester.pumpWidget(lobby(ble: g));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_ble_wait')), findsOneWidget);
      expect(find.byKey(const ValueKey('lobby_empty')), findsNothing);
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsNothing);
      g.gate.complete();
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_ble_wait')), findsNothing);
      expect(find.text('Bình'), findsOneWidget);
      await done(tester, [b]);
    });

    testWidgets('quyền Bluetooth bị từ chối: thêm nút mở Cài đặt của app; Bluetooth tắt thì chỉ có nút thử lại',
        (tester) async {
      phone(tester);
      wifi.on = false;
      var opened = 0;
      await tester.pumpWidget(app(DuelLobbyScreen(
          progress: Progress()..setHeroName('Thanh Phong'),
          transportFor: (r) => r == NetRoute.wifi ? LoopbackTransport(wifiNet) : _Blocked(bleNet, BleBlock.denied),
          routes: RouteWatch(wifi, forced: ''),
          openSettings: () async => opened++,
          onMatch: (_, _, _) async {})));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_ble_retry')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('lobby_ble_settings')));
      await settle(tester);
      expect(opened, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pumpWidget(lobby(ble: _Blocked(bleNet, BleBlock.off)));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsOneWidget);
      expect(find.byKey(const ValueKey('lobby_ble_settings')), findsNothing);
      await done(tester, []);
    });

    testWidgets('Bluetooth bị chặn tới muộn sau khi Wi-Fi đã bật lại: sảnh chạy Wi-Fi, không hiện màn chặn',
        (tester) async {
      phone(tester);
      wifi.on = false;
      final w = other(wifiNet, 'Wi');
      await w.start();
      final g = _Gated(bleNet, block: BleBlock.off);
      await tester.pumpWidget(lobby(ble: g));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_ble_wait')), findsOneWidget);
      wifi.on = true;
      await tester.pump(const Duration(seconds: 2));
      g.gate.complete();
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_route_wifi')), findsOneWidget);
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsNothing);
      expect(find.text('Wi'), findsOneWidget);
      await done(tester, [w]);
    });

    testWidgets('màn chặn Bluetooth: xuống nền thì thôi canh Wi-Fi; lên lại (vừa bật Bluetooth) thì tự mở lại',
        (tester) async {
      phone(tester);
      wifi.on = false;
      final b = other(bleNet, 'Bình');
      await b.start();
      await tester.pumpWidget(lobby(ble: _Blocked(bleNet, BleBlock.off)));
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await settle(tester);
      wifi.on = true;
      await tester.pump(const Duration(seconds: 6));
      wifi.on = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(find.byKey(const ValueKey('lobby_route_ble')), findsOneWidget);
      expect(find.byKey(const ValueKey('lobby_ble_block')), findsNothing);
      expect(find.text('Bình'), findsOneWidget);
      await done(tester, [b]);
    });

    testWidgets('sảnh Bluetooth (BLE giả) xuống nền: thôi dò, thôi phát; lên lại thì dò, phát lại', (tester) async {
      phone(tester);
      wifi.on = false;
      final air = FakeBleAir(auto: true);
      final mine = air.radio(), theirs = air.radio();
      final them = LobbyController(
          transport: BleTransport(radio: theirs, timers: false),
          progress: Progress()..setHeroName('Bình'),
          id: 'Bình');
      await them.start();
      await tester.pumpWidget(lobby(ble: BleTransport(radio: mine, timers: false)));
      await settle(tester);
      expect(find.text('Bình'), findsOneWidget);
      expect((mine.scanning, mine.advert != null), (true, true));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await settle(tester);
      expect((mine.scanning, mine.advert), (false, null));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect((mine.scanning, mine.advert != null), (true, true));
      expect(find.text('Bình'), findsOneWidget);
      await done(tester, [them]);
    });
  });
}
