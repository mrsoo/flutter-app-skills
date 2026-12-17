import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/game/versus.dart';
import 'package:one_blade/net/lobby_controller.dart';
import 'package:one_blade/net/loopback_transport.dart';
import 'package:one_blade/net/protocol.dart';
import 'package:one_blade/net/transport.dart';

LobbyController ctl(LoopbackNet net, String name, {Duration timeout = const Duration(seconds: 30)}) => LobbyController(
    transport: LoopbackTransport(net), progress: Progress()..setHeroName(name), replyTimeout: timeout, id: name);

/// Lời chào của một máy lạ (đầu giả [LoopbackLink] do test cầm); [net] lệch thì là khác phiên bản.
HelloMsg hello(String name, {int net = kNetVersion}) =>
    HelloMsg(card: PlayerCard.of(Progress()..setHeroName(name)), udpPort: 0, net: net, catalog: kCatalog);

/// Đường truyền mở hỏng [fails] lần đầu (mạng tắt), sau đó như mạng giả thường.
class _Flaky extends LoopbackTransport {
  _Flaky(super.net, this.fails);

  int fails;

  @override
  Future<void> start(Presence me) async {
    if (fails-- > 0) throw StateError('no network');
    await super.start(me);
  }
}

/// Đường truyền mở chậm: [start] chờ [gate] mới mở (đang mở dở thì người dùng rời sảnh); ghi thứ tự mở, dừng.
class _Slow extends LoopbackTransport {
  _Slow(super.net);

  final gate = Completer<void>();
  final log = <String>[];

  @override
  Future<void> start(Presence me) async {
    log.add('start');
    await gate.future;
    await super.start(me);
    log.add('started');
  }

  @override
  Future<void> stop() async {
    log.add('stop');
    await super.stop();
  }
}

/// Đường truyền nối tới người ở [dead] thì hỏng (họ tắt Wi-Fi, app sập mà mạng chưa báo họ đi).
class _Unreachable extends LoopbackTransport {
  _Unreachable(super.net);

  final dead = <String>{};

  @override
  Future<MatchLink> connect(Peer p) async {
    if (dead.contains(p.presence.id)) throw StateError('no route to ${p.address}');
    return super.connect(p);
  }
}

/// Đường truyền tự báo hiện diện còn tới được máy khác không ([ok]).
class _Healthy extends LoopbackTransport implements PresenceHealth {
  _Healthy(super.net);

  final ok = ValueNotifier<bool>(true);

  @override
  ValueListenable<bool> get presenceOk => ok;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LoopbackNet net;

  Future<(LobbyController, LobbyController)> pair({Duration timeout = const Duration(seconds: 30)}) async {
    net = LoopbackNet(auto: true);
    final a = ctl(net, 'An', timeout: timeout), b = ctl(net, 'Bình', timeout: timeout);
    await a.start();
    await b.start();
    await pumpEventQueue();
    return (a, b);
  }

  /// Hai máy vào trận với nhau (a thách, b nhận lời); trả kết nối trận của a, của b.
  Future<(MatchLink, MatchLink)> intoMatch(LobbyController a, LobbyController b) async {
    final (link, _, _) = await a.open(a.peers.firstWhere((p) => p.presence.name == b.progress.heroName));
    final plans = <MatchPlan>[];
    final sub = b.starts.listen(plans.add);
    final f = a.challenge(link, bestOf: 1, region: 'dojo');
    await pumpEventQueue();
    b.accept();
    expect(await f, isNull);
    await pumpEventQueue();
    await sub.cancel();
    return (link, plans.single.link);
  }

  test('thấy nhau; mở thẻ; thách; nhận lời: hai bên cùng vào trận, vai đúng, cùng hạt giống', () async {
    final (a, b) = await pair();
    expect(a.peers.single.presence.name, 'Bình');
    final (link, card, ok) = await a.open(a.peers.single);
    expect(card.name, 'Bình');
    expect(ok, isTrue);
    final plans = <MatchPlan>[];
    a.starts.listen(plans.add);
    b.starts.listen(plans.add);
    final f = a.challenge(link, bestOf: 3, region: 'bamboo');
    await pumpEventQueue();
    expect(b.incoming!.card.name, 'An');
    expect((b.incoming!.bestOf, b.incoming!.region), (3, 'bamboo'));
    b.accept();
    expect(await f, isNull);
    await pumpEventQueue();
    expect(plans.map((p) => p.role).toSet(), {VersusRole.host, VersusRole.guest});
    expect(plans.map((p) => p.seed).toSet(), hasLength(1));
    expect(plans.every((p) => p.region == 'bamboo' && p.bestOf == 3), isTrue);
    expect(a.busy && b.busy, isTrue);
    final host = plans.firstWhere((p) => p.role == VersusRole.host);
    final guest = plans.firstWhere((p) => p.role == VersusRole.guest);
    expect(host.them.name, 'Bình');
    expect(guest.them.name, 'An');
    // hai máy dựng cùng một người giống nhau (mẫu đầu theo hạt giống)
    expect(host.setup(PlayerCard.of(a.progress)).me.head, guest.setup(PlayerCard.of(b.progress)).them.head);
    expect(host.setup(PlayerCard.of(a.progress)).them.head, guest.setup(PlayerCard.of(b.progress)).me.head);
    // người khác trong sảnh thấy cả hai đang bận
    await pumpEventQueue();
    final c = ctl(net, 'Cường');
    await c.start();
    await pumpEventQueue();
    expect(c.peers.every((p) => p.presence.busy), isTrue);
  });

  test('sảnh không nghe lời nhắn của trận: lời nhắn tới sau khi vào trận chờ màn trận nhận', () async {
    final (a, b) = await pair();
    final (hostLink, guestLink) = await intoMatch(a, b);
    hostLink.send(const OverMsg(hostWon: true, hostScore: 1, guestScore: 0));
    await pumpEventQueue();
    final got = <NetMsg>[];
    guestLink.onMessage = got.add;
    expect(got.whereType<OverMsg>(), hasLength(1));
  });

  test('từ chối: người thách nhận lý do, hết bận', () async {
    final (a, b) = await pair();
    final (link, _, _) = await a.open(a.peers.single);
    final f = a.challenge(link, bestOf: 1, region: 'dojo');
    await pumpEventQueue();
    expect(a.busy, isTrue);
    b.decline();
    expect(await f, Notice.declined);
    expect(a.notice, Notice.declined);
    expect(a.busy, isFalse);
    expect(b.incoming, isNull);
    expect(b.busy, isFalse);
  });

  testWidgets('30 giây không trả lời (đồng hồ giả): coi như từ chối, báo không trả lời', (tester) async {
    final net = LoopbackNet(auto: true);
    final a = ctl(net, 'An'), b = ctl(net, 'Bình');
    await a.start();
    await b.start();
    await tester.pump();
    final (link, _, _) = await a.open(a.peers.single);
    Notice? got;
    var done = false;
    a.challenge(link, bestOf: 1, region: 'dojo').then((n) {
      got = n;
      done = true;
    });
    await tester.pump();
    expect(b.incoming, isNotNull);
    await tester.pump(const Duration(seconds: 29));
    expect(b.incoming, isNotNull);
    expect(done, isFalse);
    await tester.pump(const Duration(seconds: 1, milliseconds: 10));
    expect(b.incoming, isNull);
    await tester.pump();
    expect(done, isTrue);
    expect(got, Notice.timeout);
    expect((a.busy, b.busy), (false, false));
    await a.stop();
    await b.stop();
    await tester.pump();
  });

  test('đang có lời thách khác: tự từ chối, báo bận', () async {
    final net = LoopbackNet(auto: true);
    final a = ctl(net, 'An'), b = ctl(net, 'Bình'), c = ctl(net, 'Cường');
    await a.start();
    await b.start();
    await c.start();
    await pumpEventQueue();
    Peer binh(LobbyController x) => x.peers.firstWhere((p) => p.presence.name == 'Bình');
    final (la, _, _) = await a.open(binh(a));
    final (lc, _, _) = await c.open(binh(c));
    final fa = a.challenge(la, bestOf: 1, region: 'dojo');
    await pumpEventQueue();
    expect(b.incoming!.card.name, 'An');
    expect(await c.challenge(lc, bestOf: 1, region: 'dojo'), Notice.busy);
    expect(c.busy, isFalse);
    b.decline();
    expect(await fa, Notice.declined);
  });

  test('đang chờ trả lời lời thách của chính mình: lời thách đến tự bị từ chối, báo bận', () async {
    final net = LoopbackNet(auto: true);
    final a = ctl(net, 'An'), b = ctl(net, 'Bình'), c = ctl(net, 'Cường');
    await a.start();
    await b.start();
    await c.start();
    await pumpEventQueue();
    Peer by(LobbyController x, String n) => x.peers.firstWhere((p) => p.presence.name == n);
    final (lb, _, _) = await b.open(by(b, 'An'));
    final (lc, _, _) = await c.open(by(c, 'Bình'));
    final fb = b.challenge(lb, bestOf: 1, region: 'dojo');
    await pumpEventQueue();
    expect(await c.challenge(lc, bestOf: 1, region: 'dojo'), Notice.busy);
    expect(b.incoming, isNull);
    a.decline();
    expect(await fb, Notice.declined);
  });

  test('đang trong trận: lời thách của người khác tự bị từ chối, báo bận', () async {
    final net = LoopbackNet(auto: true);
    final a = ctl(net, 'An'), b = ctl(net, 'Bình'), c = ctl(net, 'Cường');
    await a.start();
    await b.start();
    await c.start();
    await pumpEventQueue();
    await intoMatch(a, b);
    final (lc, _, _) = await c.open(c.peers.firstWhere((p) => p.presence.name == 'Bình'));
    expect(await c.challenge(lc, bestOf: 1, region: 'dojo'), Notice.busy);
    expect(b.incoming, isNull);
  });

  test('khác phiên bản: tự từ chối, báo khác phiên bản', () async {
    final net = LoopbackNet(auto: true);
    final b = ctl(net, 'Bình');
    await b.start();
    final (x, y) = net.pair();
    final got = <NetMsg>[];
    x.onMessage = got.add;
    b.adopt(y);
    x
      ..send(hello('Lạ', net: kNetVersion + 1))
      ..send(const ChallengeMsg(bestOf: 1, region: 'dojo'));
    await pumpEventQueue();
    final r = got.whereType<ReplyMsg>().single;
    expect((r.accept, r.reason), (false, 'version'));
    expect(b.incoming, isNull);
  });

  test('khác phiên bản ở phía người thách: không gửi lời thách, báo khác phiên bản', () async {
    final net = LoopbackNet(auto: true);
    final a = ctl(net, 'An');
    await a.start();
    final (x, y) = net.pair();
    final got = <NetMsg>[];
    x.onMessage = got.add;
    a.adopt(y);
    x.send(hello('Lạ', net: kNetVersion + 1));
    await pumpEventQueue();
    expect(await a.challenge(y, bestOf: 1, region: 'dojo'), Notice.version);
    await pumpEventQueue();
    expect(got.whereType<ChallengeMsg>(), isEmpty);
    expect(a.busy, isFalse);
  });

  test('lời thách hỏng (thể thức lạ, sân lạ): không hiện, trả khác phiên bản', () async {
    final net = LoopbackNet(auto: true);
    final b = ctl(net, 'Bình');
    await b.start();
    final (x, y) = net.pair();
    final got = <NetMsg>[];
    x.onMessage = got.add;
    b.adopt(y);
    x
      ..send(hello('Lạ'))
      ..send(const ChallengeMsg(bestOf: 99, region: 'dojo'))
      ..send(const ChallengeMsg(bestOf: 1, region: 'atlantis'));
    await pumpEventQueue();
    expect([for (final r in got.whereType<ReplyMsg>()) (r.accept, r.reason)], [(false, 'version'), (false, 'version')]);
    expect(b.incoming, isNull);
  });

  test('người thách đi mất khi lời thách đang chờ: lời thách đến biến mất', () async {
    final net = LoopbackNet(auto: true);
    final b = ctl(net, 'Bình');
    await b.start();
    final (x, y) = net.pair();
    b.adopt(y);
    x
      ..send(hello('Lạ'))
      ..send(const ChallengeMsg(bestOf: 1, region: 'dojo'));
    await pumpEventQueue();
    expect(b.incoming, isNotNull);
    await x.close();
    await pumpEventQueue();
    expect(b.incoming, isNull);
    expect(b.busy, isFalse);
  });

  test('người được thách đi mất khi đang chờ trả lời: báo mất kết nối, hết bận', () async {
    final net = LoopbackNet(auto: true);
    final a = ctl(net, 'An');
    await a.start();
    final (x, y) = net.pair();
    a.adopt(y);
    x.send(hello('Lạ'));
    await pumpEventQueue();
    final f = a.challenge(y, bestOf: 1, region: 'dojo');
    await pumpEventQueue();
    await x.close();
    expect(await f, Notice.lost);
    expect(a.busy, isFalse);
  });

  test('thẻ đang mở mà máy kia rời sảnh (iPhone khoá màn, app xuống nền): thách báo mất kết nối, không báo khác '
      'phiên bản', () async {
    // lỗi máy thật 2026-11-01: Mac mở thẻ iPhone, iPhone tự khoá màn (sảnh dừng, đóng kết nối), Mac bấm thách thì
    // thẻ báo "khác phiên bản" vì kết nối đóng đã xoá cờ cùng phiên bản
    final (a, b) = await pair();
    final (link, _, ok) = await a.open(a.peers.single);
    expect(ok, isTrue);
    await b.stop();
    await pumpEventQueue();
    expect(link.closed, isTrue);
    expect(await a.challenge(link, bestOf: 1, region: 'dojo'), Notice.lost);
    expect(a.notice, Notice.lost);
    expect(a.busy, isFalse);
  });

  test('lời thách tới mà lời chào không đọc được (thẻ hỏng, cùng phiên bản): trả không kết nối được, không phải '
      'khác phiên bản', () async {
    final net = LoopbackNet(auto: true);
    final b = ctl(net, 'Bình');
    await b.start();
    final (x, y) = net.pair();
    final got = <NetMsg>[];
    x.onMessage = got.add;
    b.adopt(y);
    final bad = hello('Lạ').toJson()..['card'] = {'name': 'Lạ'};
    x
      ..sendRaw(bad)
      ..send(const ChallengeMsg(bestOf: 1, region: 'dojo'));
    await pumpEventQueue();
    final r = got.whereType<ReplyMsg>().single;
    expect((r.accept, r.reason), (false, 'failed'));
    expect(noticeOf(r.reason), Notice.failed);
    expect(b.incoming, isNull);
  });

  test('thách qua kết nối chưa nhận lời chào: báo không kết nối được, không gửi lời thách', () async {
    final net = LoopbackNet(auto: true);
    final a = ctl(net, 'An');
    await a.start();
    final (x, y) = net.pair();
    final got = <NetMsg>[];
    x.onMessage = got.add;
    a.adopt(y);
    await pumpEventQueue();
    expect(await a.challenge(y, bestOf: 1, region: 'dojo'), Notice.failed);
    await pumpEventQueue();
    expect(got.whereType<ChallengeMsg>(), isEmpty);
    expect(a.busy, isFalse);
  });

  testWidgets('đã nhận lời mà người thách không bắt đầu trận: hết bận sau 5 giây, báo không kết nối được',
      (tester) async {
    final net = LoopbackNet(auto: true);
    final b = ctl(net, 'Bình');
    await b.start();
    final (x, y) = net.pair();
    b.adopt(y);
    x
      ..send(hello('Lạ'))
      ..send(const ChallengeMsg(bestOf: 1, region: 'dojo'));
    await tester.pump();
    b.accept();
    expect(b.busy, isTrue);
    await tester.pump(const Duration(seconds: 4));
    expect(b.busy, isTrue);
    await tester.pump(const Duration(seconds: 1, milliseconds: 10));
    expect(b.busy, isFalse);
    expect(b.notice, Notice.failed);
    await b.stop();
    await tester.pump();
  });

  test('tự rút lời thách (đóng thẻ khi đang chờ): không báo mất kết nối, hết bận; bên kia lời thách biến mất',
      () async {
    final (a, b) = await pair();
    final (link, _, _) = await a.open(a.peers.single);
    final f = a.challenge(link, bestOf: 1, region: 'dojo');
    await pumpEventQueue();
    expect(b.incoming, isNotNull);
    await a.close(link);
    await f;
    expect(a.notice, isNull);
    expect(a.busy, isFalse);
    await pumpEventQueue();
    expect(b.incoming, isNull);
    expect(b.notice, isNull);
    expect(b.busy, isFalse);
  });

  test('mở đường truyền hỏng: ném lỗi, gọi lại start thì sảnh chạy', () async {
    final net = LoopbackNet(auto: true);
    final a = LobbyController(transport: _Flaky(net, 1), progress: Progress()..setHeroName('An'), id: 'An');
    final b = ctl(net, 'Bình');
    await b.start();
    await expectLater(a.start(), throwsStateError);
    await a.start();
    await pumpEventQueue();
    expect(a.peers.single.presence.name, 'Bình');
    expect(b.peers.single.presence.name, 'An');
  });

  test('đấu lại qua kết nối trận cũ: người đang bận vì chính trận đó vẫn nhận lời được', () async {
    final (a, b) = await pair();
    final (link, guestLink) = await intoMatch(a, b);
    // hết trận: hai bên nhận lại kết nối (sau khi màn trận gọi stop() của MatchHost / MatchGuest), bên kia thách lại
    a.reclaim(link);
    b.reclaim(guestLink);
    final plans = <MatchPlan>[];
    a.starts.listen(plans.add);
    final g = b.challenge(guestLink, bestOf: 1, region: 'dojo');
    await pumpEventQueue();
    expect(a.incoming!.card.name, 'Bình');
    a.accept();
    expect(await g, isNull);
    await pumpEventQueue();
    // trận mới: vai đổi (người thách lại là chủ phòng), cùng kết nối
    expect(plans.single.role, VersusRole.guest);
    expect(identical(plans.single.link, link), isTrue);
  });

  test('mất kết nối giữa trận rồi về sảnh: báo mất kết nối, hết bận, kết nối trận đóng', () async {
    final (a, b) = await pair();
    final (hostLink, guestLink) = await intoMatch(a, b);
    // máy khách: chủ phòng rớt trước khi tin hết trận tới, màn trận báo mất kết nối rồi về sảnh
    b.lost();
    expect(b.notice, Notice.lost);
    await b.endMatch(guestLink);
    expect(b.busy, isFalse);
    expect(guestLink.closed, isTrue);
    await pumpEventQueue();
    expect(hostLink.closed, isTrue);
    b.clearNotice();
    expect(b.notice, isNull);
  });

  test('rời sảnh khi đường truyền còn đang mở: chờ mở xong rồi dừng, không còn quảng bá (máy khác không thấy bóng ma)',
      () async {
    net = LoopbackNet(auto: true);
    final slow = _Slow(net);
    final a = LobbyController(transport: slow, progress: Progress()..setHeroName('An'), id: 'An');
    final b = ctl(net, 'Bình');
    await b.start();
    final started = a.start();
    await pumpEventQueue();
    expect(slow.log, ['start']);
    final stopped = a.stop();
    await pumpEventQueue();
    // dừng chưa chạy khi mở còn dở
    expect(slow.log, ['start']);
    slow.gate.complete();
    await started;
    await stopped;
    await pumpEventQueue();
    expect(slow.log, ['start', 'started', 'stop']);
    expect(b.peers, isEmpty);
    expect(a.peers, isEmpty);
  });

  test('dừng rồi mở lại ngay (app xuống nền rồi lên): mở sau khi dừng xong, sảnh chạy; lệnh mở bị lệnh dừng sau nó '
      'vượt thì bỏ', () async {
    final (a, b) = await pair();
    final stopped = a.stop(), started = a.start();
    await stopped;
    await started;
    await pumpEventQueue();
    expect(b.peers.single.presence.name, 'An');
    expect(a.peers.single.presence.name, 'Bình');
    // mở rồi dừng liền (lệnh mở còn xếp hàng sau lệnh dừng trước): không mở
    final s1 = a.stop(), s2 = a.start(), s3 = a.stop();
    await Future.wait([s1, s2, s3]);
    await pumpEventQueue();
    expect(b.peers, isEmpty);
  });

  for (final first in ['An', 'Bình']) {
    test('cùng bấm đấu lại (máy $first gửi trước): máy id nhỏ hơn nhường, nhận lời máy kia; một trận, vai khớp, không '
        'ai bị báo bận', () async {
      final (a, b) = await pair();
      final (aLink, bLink) = await intoMatch(a, b);
      a.reclaim(aLink);
      b.reclaim(bLink);
      final plans = <String, MatchPlan>{};
      a.starts.listen((p) => plans['An'] = p);
      b.starts.listen((p) => plans['Bình'] = p);
      final Future<Notice?> fa, fb;
      if (first == 'An') {
        fa = a.challenge(aLink, bestOf: 1, region: 'dojo');
        fb = b.challenge(bLink, bestOf: 3, region: 'dojo');
      } else {
        fb = b.challenge(bLink, bestOf: 3, region: 'dojo');
        fa = a.challenge(aLink, bestOf: 1, region: 'dojo');
      }
      // id 'An' < 'Bình': An nhường, nhận lời thách của Bình (ba hiệp); Bình là chủ phòng
      expect(await fa, isNull);
      expect(await fb, isNull);
      await pumpEventQueue();
      expect(plans['An']!.role, VersusRole.guest);
      expect(plans['Bình']!.role, VersusRole.host);
      expect(plans['An']!.seed, plans['Bình']!.seed);
      expect((plans['An']!.bestOf, plans['Bình']!.bestOf), (3, 3));
      expect((a.notice, b.notice), (null, null));
      expect((a.incoming, b.incoming), (null, null));
    });
  }

  test('cùng bấm đấu lại, id ngược (máy id lớn hơn là chủ phòng trận trước): vẫn một trận, người nhường làm khách',
      () async {
    net = LoopbackNet(auto: true);
    final a = ctl(net, 'Zan'), b = ctl(net, 'Bình');
    await a.start();
    await b.start();
    await pumpEventQueue();
    final (aLink, bLink) = await intoMatch(a, b);
    a.reclaim(aLink);
    b.reclaim(bLink);
    final plans = <String, MatchPlan>{};
    a.starts.listen((p) => plans['Zan'] = p);
    b.starts.listen((p) => plans['Bình'] = p);
    final fa = a.challenge(aLink, bestOf: 1, region: 'dojo'), fb = b.challenge(bLink, bestOf: 1, region: 'dojo');
    expect((await fa, await fb), (null, null));
    await pumpEventQueue();
    expect((plans['Zan']!.role, plans['Bình']!.role), (VersusRole.host, VersusRole.guest));
  });

  test('nối tới một người hỏng (họ đã đi mà mạng chưa báo): người đó rời danh sách; họ báo hiện diện lại thì hiện lại',
      () async {
    net = LoopbackNet(auto: true);
    final t = _Unreachable(net);
    final a = LobbyController(transport: t, progress: Progress()..setHeroName('An'), id: 'An');
    final b = ctl(net, 'Bình'), c = ctl(net, 'Chi');
    await a.start();
    await b.start();
    await c.start();
    await pumpEventQueue();
    expect(a.peers.map((p) => p.presence.name), unorderedEquals(['Bình', 'Chi']));
    t.dead.add('Bình');
    await expectLater(a.open(a.peers.firstWhere((p) => p.presence.name == 'Bình')), throwsStateError);
    expect(a.peers.single.presence.name, 'Chi');
    // người khác đổi hiện diện (cùng giờ nghe cũ của Bình): Bình vẫn ẩn
    c.transport.update(c.me.copyWith(busy: true));
    await pumpEventQueue();
    expect(a.peers.single.presence.name, 'Chi');
    // Bình báo hiện diện lại (nghe thấy mới hơn): hiện lại
    t.dead.clear();
    net.now = 1000;
    b.transport.update(b.me);
    await pumpEventQueue();
    expect(a.peers.map((p) => p.presence.name), unorderedEquals(['Bình', 'Chi']));
    final (link, card, _) = await a.open(a.peers.firstWhere((p) => p.presence.name == 'Bình'));
    expect(card.name, 'Bình');
    await a.close(link);
  });

  test('dừng sảnh: đóng mọi kết nối, người khác không còn thấy', () async {
    final (a, b) = await pair();
    final (link, _, _) = await a.open(a.peers.single);
    await a.stop();
    await pumpEventQueue();
    expect(link.closed, isTrue);
    expect(b.peers, isEmpty);
  });

  group('đổi đường truyền (spec Bluetooth mục 2)', () {
    test('sảnh đang mở: dừng đường cũ (người bên đó thôi thấy mình), mở đường mới, danh sách làm mới', () async {
      final wifi = LoopbackNet(auto: true), ble = LoopbackNet(auto: true);
      final me = ctl(wifi, 'An'), w = ctl(wifi, 'Wi'), b = ctl(ble, 'Bê');
      for (final c in [me, w, b]) {
        await c.start();
      }
      await pumpEventQueue();
      expect(me.peers.map((p) => p.presence.name), ['Wi']);
      await me.useTransport(LoopbackTransport(ble));
      await pumpEventQueue();
      expect(me.peers.map((p) => p.presence.name), ['Bê']);
      expect(w.peers, isEmpty);
      expect(b.peers.map((p) => p.presence.name), ['An']);
      for (final c in [me, w, b]) {
        await c.stop();
      }
    });

    test('sảnh chưa mở: chỉ ghi lại; start mở trên đường mới', () async {
      final wifi = LoopbackNet(auto: true), ble = LoopbackNet(auto: true);
      final me = ctl(wifi, 'An'), b = ctl(ble, 'Bê');
      await b.start();
      final t = LoopbackTransport(ble);
      await me.useTransport(t);
      expect(me.transport, same(t));
      expect(me.peers, isEmpty);
      await me.start();
      await pumpEventQueue();
      expect(me.peers.map((p) => p.presence.name), ['Bê']);
      await me.stop();
      await b.stop();
    });

    test('đang trong trận: không đổi được (StateError); trận xong thì đổi được', () async {
      final (a, b) = await pair();
      final (la, lb) = await intoMatch(a, b);
      expect(a.inMatch, isTrue);
      await expectLater(a.useTransport(LoopbackTransport(LoopbackNet(auto: true))), throwsStateError);
      await a.endMatch(la);
      await b.endMatch(lb);
      expect(a.inMatch, isFalse);
      await a.useTransport(LoopbackTransport(LoopbackNet(auto: true)));
      await a.stop();
      await b.stop();
    });

    test('đường mới mở hỏng (Bluetooth tắt): ném lỗi, sảnh coi như chưa mở; start lại thì chạy', () async {
      final wifi = LoopbackNet(auto: true), ble = LoopbackNet(auto: true);
      final me = ctl(wifi, 'An'), b = ctl(ble, 'Bê');
      await me.start();
      await b.start();
      await expectLater(me.useTransport(_Flaky(ble, 1)), throwsStateError);
      expect(me.peers, isEmpty);
      await me.start();
      await pumpEventQueue();
      expect(me.peers.map((p) => p.presence.name), ['Bê']);
      await me.stop();
      await b.stop();
    });
  });

  test('đường truyền báo hiện diện hỏng (phát sóng Bluetooth): sảnh báo máy khác có thể chưa thấy mình; báo được lại '
      'thì thôi báo; dừng sảnh thì thôi nghe', () async {
    final t = _Healthy(LoopbackNet(auto: true));
    final a = LobbyController(transport: t, progress: Progress()..setHeroName('An'), id: 'An');
    await a.start();
    t.ok.value = false;
    expect(a.notice, Notice.unseen);
    t.ok.value = true;
    expect(a.notice, isNull);
    t.ok.value = false;
    await a.stop();
    expect(a.notice, isNull, reason: 'lời báo của đường truyền cũ không còn đúng');
    t.ok.value = true;
    t.ok.value = false;
    expect(a.notice, isNull, reason: 'đã thôi nghe');
  });
}
