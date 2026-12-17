// test/loopback_test.dart
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:one_blade/app/progress.dart';
import 'package:one_blade/net/loopback_transport.dart';
import 'package:one_blade/net/protocol.dart';
import 'package:one_blade/net/transport.dart';

Presence me(String id) => Presence(id: id, name: id, crest: kPlayerCrests.first, sword: 'bamboo_sword', blade: 'x',
    catalog: kCatalog);

void main() {
  test('trễ giả: tới hạn mới giao, đúng thứ tự; lời nhắn đi qua bộ mã JSON', () {
    final net = LoopbackNet(latencyMs: 40);
    final (a, b) = net.pair();
    final got = <NetMsg>[];
    b.onMessage = got.add;
    a.send(const ChallengeMsg(bestOf: 1, region: 'dojo'));
    a.send(const StartMsg(seed: 3));
    net
      ..now = 39
      ..flush();
    expect(got, isEmpty);
    net
      ..now = 40
      ..flush();
    expect(got.map((m) => m.runtimeType), [ChallengeMsg, StartMsg]);
    expect((got[0] as ChallengeMsg).bestOf, 1);
    expect((got[0] as ChallengeMsg).region, 'dojo');
    expect((got[1] as StartMsg).seed, 3);
  });

  test('lời nhắn tới trước khi có người nhận thì chờ; gói nhanh thì không', () {
    final net = LoopbackNet();
    final (a, b) = net.pair();
    a.send(const ByeMsg());
    a.sendFast(Uint8List.fromList([2, 0]));
    net.flush();
    final got = <NetMsg>[];
    final fast = <Uint8List>[];
    b
      ..onDatagram = fast.add
      ..onMessage = got.add;
    expect(got.single, isA<ByeMsg>());
    expect(fast, isEmpty);
  });

  test('rơi gói giả chỉ rơi gói nhanh; cắt mạng thì không gì tới', () {
    final net = LoopbackNet(loss: 1);
    final (a, b) = net.pair();
    final got = <Object>[];
    b
      ..onMessage = got.add
      ..onDatagram = got.add;
    a
      ..sendFast(Uint8List.fromList([2, 0]))
      ..send(const ByeMsg());
    net.flush();
    expect(got.single, isA<ByeMsg>());
    net.cut = true;
    a.send(const ByeMsg());
    net.flush();
    expect(got.length, 1);
  });

  test('đóng một đầu thì đầu kia biết', () async {
    final net = LoopbackNet();
    final (a, b) = net.pair();
    await a.close();
    expect(a.closed, isTrue);
    net.flush();
    expect(b.closed, isTrue);
  });

  test('sảnh giả: hai máy thấy nhau, nối được, máy kia nhận đầu nối', () async {
    final net = LoopbackNet(auto: true);
    final t1 = LoopbackTransport(net), t2 = LoopbackTransport(net);
    final seen1 = <List<Peer>>[];
    t1.peers.listen(seen1.add);
    final incoming = <MatchLink>[];
    t2.incoming.listen(incoming.add);
    await t1.start(me('one'));
    await t2.start(me('two'));
    await pumpEventQueue();
    expect(seen1.last.single.presence.name, 'two');
    final link = await t1.connect(seen1.last.single);
    await pumpEventQueue();
    expect(incoming, hasLength(1));
    final got = <NetMsg>[];
    incoming.single.onMessage = got.add;
    link.send(const StartMsg(seed: 9));
    await pumpEventQueue();
    expect((got.single as StartMsg).seed, 9);
    await t2.stop();
    await pumpEventQueue();
    expect(seen1.last, isEmpty);
  });

  test('lời nhắn hỏng trên đường truyền bị bỏ, không ném lỗi, lời nhắn sau vẫn tới', () {
    final net = LoopbackNet();
    final (a, b) = net.pair();
    final got = <NetMsg>[];
    b.onMessage = got.add;
    a
      ..sendRaw({'t': 'nope'})
      ..sendRaw('rác')
      ..send(const StartMsg(seed: 5));
    expect(net.flush, returnsNormally);
    expect((got.single as StartMsg).seed, 5);
  });

  test('lời nhắn gửi trước khi đóng vẫn tới trước lúc đầu kia biết đóng (có trễ)', () async {
    final net = LoopbackNet(latencyMs: 20);
    final (a, b) = net.pair();
    final events = <String>[];
    b.onMessage = (m) => events.add('msg');
    unawaited(b.done.then((_) => events.add('closed')));
    a.send(const ByeMsg());
    await a.close();
    net
      ..now = 20
      ..flush();
    await pumpEventQueue();
    expect(events, ['msg', 'closed']);
  });

  test('đổi người nhận giữa lúc xả hàng chờ: phần còn lại đi theo người nhận mới', () {
    final net = LoopbackNet();
    final (a, b) = net.pair();
    a
      ..send(const StartMsg(seed: 1))
      ..send(const StartMsg(seed: 2))
      ..send(const StartMsg(seed: 3));
    net.flush();
    final first = <int>[], second = <int>[];
    b.onMessage = (m) {
      first.add((m as StartMsg).seed);
      b.onMessage = (m2) => second.add((m2 as StartMsg).seed);
    };
    expect(first, [1]);
    expect(second, [2, 3]);
  });

  test('connect tới địa chỉ không có máy: lỗi rõ ràng', () async {
    final net = LoopbackNet();
    final t = LoopbackTransport(net);
    await expectLater(t.connect(Peer(me('x'), 'loop:99', 0)), throwsStateError);
  });
}
