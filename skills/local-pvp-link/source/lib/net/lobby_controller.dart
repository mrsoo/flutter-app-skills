// lib/net/lobby_controller.dart
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../app/progress.dart';
import '../game/attributes.dart' show applyAttrs;
import '../game/fighter.dart' show kPlayerStats;
import '../game/versus.dart';
import '../game/world.dart' show kRealmRegions;
import 'protocol.dart';
import 'transport.dart';

/// Lý do báo ở sảnh: bận, bị từ chối, không trả lời, khác phiên bản, mất kết nối, không kết nối được, máy khác có thể
/// không thấy mình (đường truyền báo hiện diện hỏng, đang thử lại).
enum Notice { busy, declined, timeout, version, lost, failed, unseen }

/// Lý do trong lời trả lời ([ReplyMsg.reason]) thành lời báo; lý do lạ là bị từ chối.
Notice noticeOf(String? reason) => switch (reason) {
  'busy' => Notice.busy,
  'timeout' => Notice.timeout,
  'version' => Notice.version,
  'lost' => Notice.lost,
  'failed' => Notice.failed,
  _ => Notice.declined,
};

/// Lời thách đang chờ máy này trả lời: kết nối, thẻ trang bị người thách, thể thức, sân, trời (đêm, mưa).
class Incoming {
  const Incoming(this.link, this.card, this.bestOf, this.region, {this.night = false, this.rain = false});

  final MatchLink link;
  final PlayerCard card;
  final int bestOf;
  final String region;
  final bool night, rain;
}

/// Trận sắp vào: vai của máy này, kết nối, thẻ người kia, thể thức, sân, hạt giống cầu.
class MatchPlan {
  const MatchPlan(
      {required this.role,
      required this.link,
      required this.them,
      required this.bestOf,
      required this.region,
      required this.seed,
      this.night = false,
      this.rain = false});

  final VersusRole role;
  final MatchLink link;
  final PlayerCard them;
  final int bestOf;
  final String region;
  final int seed;

  /// Trời của trận: đêm, mưa (người thách chọn, hai máy cùng thấy).
  final bool night, rain;

  /// Cấu hình trận cho `DuelGame`, [me] là thẻ của máy này. Mẫu đầu ensō theo hạt giống: chủ phòng bit 0, khách bit 1,
  /// hai máy tính như nhau nên mỗi người trông giống nhau trên cả hai màn.
  VersusSetup setup(PlayerCard me) {
    final hostHead = seed & 1, guestHead = (seed >> 1) & 1;
    final host = role == VersusRole.host;
    return VersusSetup(
        role: role,
        me: me.side(head: host ? hostHead : guestHead),
        them: them.side(head: host ? guestHead : hostHead),
        bestOf: bestOf,
        seed: seed);
  }
}

/// Lý do nội bộ (không gửi qua dây): máy này tự đóng kết nối khi lời thách của mình đang chờ.
const _withdrawn = '_withdrawn';

/// Lý do nội bộ (không gửi qua dây): hai máy cùng thách nhau qua một kết nối (cùng bấm đấu lại), máy này id nhỏ hơn
/// nên nhường: rút lời thách của mình, nhận lời thách của máy kia.
const _yielded = '_yielded';

/// Mọi vùng có trong bản này (sân hợp lệ của lời thách nhận từ dây).
final _knownRegions = {for (final r in kRealmRegions) ...r};

/// Sảnh đấu giao hữu (spec giao hữu, mục 2): báo hiện diện, danh sách người gần, mở thẻ trang bị (nối và chào bằng
/// thẻ), thách đấu, nhận hay từ chối ([replyTimeout] không trả lời là từ chối), tự từ chối khi bận hay khác phiên bản,
/// khởi động trận ở cả hai máy ([starts]), đấu lại qua kết nối trận cũ.
///
/// Bận ([busy]): đang chờ trả lời lời thách của mình, đang có lời thách đến, đã nhận lời chờ bắt đầu, hay đang trong
/// trận. Lời thách tới lúc bận tự bị từ chối "busy", trừ lời thách đấu lại qua chính kết nối của trận đang có.
class LobbyController extends ChangeNotifier {
  LobbyController(
      {required this._transport,
      required this.progress,
      this.replyTimeout = const Duration(seconds: 30),
      this.startTimeout = const Duration(seconds: 5),
      String? id})
    : id = id ?? '${math.Random().nextInt(1 << 32)}';

  MatchTransport _transport;

  /// Đường truyền đang dùng (Wi-Fi hay Bluetooth; đổi bằng [useTransport]).
  MatchTransport get transport => _transport;
  final Progress progress;

  /// Thời hạn trả lời một lời thách (spec: 30 giây); quá hạn là từ chối, báo không trả lời.
  final Duration replyTimeout;

  /// Đã nhận lời mà quá chừng này người thách chưa bắt đầu trận thì thôi chờ (hết bận, báo không kết nối được).
  final Duration startTimeout;

  /// Id máy trong sảnh (ngẫu nhiên mỗi lần mở sảnh).
  final String id;

  List<Peer> peers = const [];
  Incoming? incoming;
  Notice? notice;

  /// Màn trận giao hữu đang mở (màn trận tự tăng, giảm): sảnh không tự mở màn trận, không tự hiện lời thách đến khi
  /// có màn trận ở trên (màn kết quả tự hiện lời thách đấu lại).
  int matchScreens = 0;

  bool _started = false, _disposed = false, _sentBusy = false;

  /// Việc mở, dừng đường truyền nối đuôi nhau: dừng lúc đang mở thì chờ mở xong rồi mới dừng (không thì cổng nghe và
  /// quảng bá mở xong sau lệnh dừng, không ai dừng nữa: máy khác thấy "bóng ma").
  Future<void> _ops = Future.value();

  /// Tăng mỗi lần gọi [stop]: lệnh [start] đang xếp hàng mà đã có lệnh dừng gọi sau nó thì bỏ, không mở.
  int _stops = 0;

  /// Id máy kia theo kết nối (trong lời chào), để phân xử hai máy cùng thách nhau qua một kết nối.
  final _ids = <MatchLink, String>{};

  /// Người nối hỏng (rớt mạng đột ngột, tắt Wi-Fi, app sập) và lúc nghe thấy họ khi nối hỏng: ẩn khỏi danh sách tới khi
  /// họ báo hiện diện lại (lúc nghe thấy mới hơn).
  final _gone = <String, double>{};

  /// Danh sách người từ đường truyền gần nhất (chưa lọc người nối hỏng).
  List<Peer> _heard = const [];

  /// Kết nối của trận đang có (từ lúc bắt đầu tới khi [endMatch]).
  MatchLink? _match;

  /// Lời thách của mình đang chờ trả lời.
  MatchLink? _asking;
  Completer<ReplyMsg>? _reply;

  /// Lời thách đã nhận lời, chờ người thách bắt đầu trận.
  Incoming? _accepted;
  Timer? _replyTimer, _startTimer;
  StreamSubscription<List<Peer>>? _peerSub;

  /// Đường truyền đang mở dở ([MatchTransport.start] chưa xong).
  MatchTransport? _opening;
  ValueListenable<bool>? _health;
  StreamSubscription<MatchLink>? _inSub;
  final _links = <MatchLink>{};
  final _cards = <MatchLink, PlayerCard>{};
  final _compatible = <MatchLink, bool>{};
  final _hello = <MatchLink, Completer<HelloMsg>>{};

  /// Kết nối máy này tự đóng ([close]): rút lời thách, đóng thẻ, rời sảnh. Đóng như vậy không báo mất kết nối.
  final _leaving = Expando<bool>();

  /// Kết nối máy kia chào về ([ByeMsg]) rồi đóng: họ tự rời, không phải rớt mạng.
  final _byes = Expando<bool>();

  /// Máy kia đã chào về qua [link] (rời đi đàng hoàng, như về sảnh từ thẻ kết quả); đóng mà chưa chào là rớt mạng.
  bool saidBye(MatchLink link) => _byes[link] ?? false;
  final _starts = StreamController<MatchPlan>.broadcast();

  /// Trận bắt đầu (cả khi máy này thách, cả khi máy này nhận lời).
  Stream<MatchPlan> get starts => _starts.stream;

  bool get busy => _match != null || _asking != null || _accepted != null || incoming != null;

  /// Đang có trận (từ lúc bắt đầu tới [endMatch]): không đổi đường truyền.
  bool get inMatch => _match != null;

  /// Đổi đường truyền (Wi-Fi bật, tắt; spec Bluetooth mục 2): sảnh đang mở thì dừng đường cũ (đóng mọi kết nối, chào
  /// về, danh sách trống) rồi mở đường mới; sảnh chưa mở thì chỉ ghi lại, [start] mở đường mới. Đang có trận thì không
  /// đổi (ném [StateError]); màn sảnh hoãn tới khi trận xong. Mở đường mới hỏng thì ném lỗi như [start], sảnh coi như
  /// chưa mở (gọi [start] để thử lại).
  Future<void> useTransport(MatchTransport next) {
    if (_match != null) return Future.error(StateError('LobbyController.useTransport: đang trong trận'));
    if (!identical(next, _transport)) _abortOpening();
    return _serial(() async {
      // trận bắt đầu trong lúc chờ lượt: không đổi
      if (_match != null) throw StateError('LobbyController.useTransport: đang trong trận');
      if (identical(next, _transport)) return;
      final on = _started;
      if (on) await _close();
      _transport = next;
      if (on && !_disposed) await _open();
    });
  }

  /// Bận với lời thách qua [link]: lời thách đấu lại qua kết nối của trận đang có thì không tính trận đó.
  bool _busyFor(MatchLink link) =>
      _asking != null || _accepted != null || incoming != null || (_match != null && !identical(_match, link));

  Presence get me => Presence(
      id: id,
      name: progress.heroName,
      crest: progress.crest,
      sword: progress.sword.id,
      blade: progress.bladeName(progress.sword.id),
      busy: busy,
      catalog: kCatalog,
      hp: applyAttrs(kPlayerStats, progress.attrs()).maxHp.round(),
      scrolls: progress.masteredMoves.length);

  /// Trạng thái đổi: báo lại hiện diện nếu cờ bận đổi, rồi báo người nghe.
  void _changed() {
    final b = busy;
    if (_started && b != _sentBusy) {
      _sentBusy = b;
      transport.update(me);
    }
    if (!_disposed) notifyListeners();
  }

  /// Xếp [f] sau việc mở, dừng trước đó; lỗi của [f] trả cho người gọi, không chặn việc sau.
  Future<void> _serial(Future<void> Function() f) {
    final r = _ops.then((_) => f());
    _ops = r.then((_) {}, onError: (Object _) {});
    return r;
  }

  /// Báo hiện diện, nghe danh sách người và kết nối đến. Đường truyền không mở được (mạng tắt...) thì nhả hết rồi ném
  /// lại lỗi: gọi lại [start] để thử lại. Gọi lúc đang dừng thì mở sau khi dừng xong.
  Future<void> start() {
    final stops = _stops;
    return _serial(() async {
      // đã có lệnh dừng gọi sau lệnh mở này: thôi mở
      if (_started || stops != _stops || _disposed) return;
      await _open();
    });
  }

  Future<void> _open() async {
    _started = true;
    _sentBusy = busy;
    _peerSub = transport.peers.listen((p) {
      _heard = p;
      _filterPeers();
      _changed();
    });
    _health = transport is PresenceHealth ? (transport as PresenceHealth).presenceOk : null;
    _health?.addListener(_onHealth);
    _inSub = transport.incoming.listen(_wire);
    final t = _opening = transport;
    try {
      await t.start(me);
    } catch (_) {
      _started = false;
      _unhealth();
      unawaited(_peerSub?.cancel());
      unawaited(_inSub?.cancel());
      _peerSub = _inSub = null;
      rethrow;
    } finally {
      if (identical(_opening, t)) _opening = null;
    }
  }

  /// Danh sách hiện: bỏ chính mình, bỏ người nối hỏng chưa báo hiện diện lại (báo lại thì thôi ẩn).
  void _filterPeers() {
    _gone.removeWhere((gid, at) => _heard.any((x) => x.presence.id == gid && x.seenMs > at));
    peers = [
      for (final x in _heard)
        if (x.presence.id != id && !_gone.containsKey(x.presence.id)) x,
    ];
  }

  /// Rời sảnh: thôi nghe, đóng mọi kết nối (chào về), thôi báo hiện diện. Gọi lúc đang mở thì chờ mở xong rồi dừng.
  Future<void> stop() {
    _stops++;
    _abortOpening();
    return _serial(_close);
  }

  /// Đường truyền đang mở dở mà cắt ngang được ([CancellableStart]: Bluetooth chờ lời xin quyền): dừng nó ngay, lần mở
  /// ném lỗi, việc sau (dừng, đổi đường) khỏi chờ.
  void _abortOpening() {
    final t = _opening;
    if (t != null && t is CancellableStart) unawaited(t.stop());
  }

  /// Đường truyền báo hiện diện hỏng (phát sóng Bluetooth hỏng liền mấy lần, vẫn thử lại): máy khác có thể không thấy
  /// mình; báo được lại thì thôi báo.
  void _onHealth() {
    if (!(_health?.value ?? true)) {
      _say(Notice.unseen);
    } else if (notice == Notice.unseen) {
      clearNotice();
    }
  }

  void _unhealth() {
    _health?.removeListener(_onHealth);
    _health = null;
  }

  Future<void> _close() async {
    _unhealth();
    _replyTimer?.cancel();
    _startTimer?.cancel();
    // không chờ huỷ đăng ký: luồng phát chung huỷ ngay, còn tương lai nó trả về hoàn tất ở vùng gốc (đồng hồ giả của
    // test không đẩy tới)
    unawaited(_peerSub?.cancel());
    unawaited(_inSub?.cancel());
    _peerSub = _inSub = null;
    for (final l in [..._links]) {
      await close(l);
    }
    if (_started) await transport.stop();
    _started = false;
    _heard = peers = const [];
    _gone.clear();
    // lời báo của đường truyền cũ không còn đúng
    if (notice == Notice.unseen) notice = null;
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _replyTimer?.cancel();
    _startTimer?.cancel();
    unawaited(_starts.close());
    super.dispose();
  }

  /// Chỉ cho test: nhận một kết nối như kết nối đến.
  @visibleForTesting
  void adopt(MatchLink link) => _wire(link);

  /// Nối một kết nối (đến hay đi): nghe lời nhắn, chào bằng thẻ trang bị, dọn khi đóng.
  void _wire(MatchLink link) {
    _links.add(link);
    link.onMessage = (m) => _onMessage(link, m);
    link.send(HelloMsg(
        card: PlayerCard.of(progress), udpPort: link.udpPort, net: kNetVersion, catalog: kCatalog, id: id));
    unawaited(link.done.then((_) => _drop(link)));
  }

  /// Kết nối đóng: dọn mọi thứ gắn với nó (lời thách đi thì báo mất kết nối, lời thách đến thì biến mất).
  void _drop(MatchLink link) {
    _links.remove(link);
    _cards.remove(link);
    _compatible.remove(link);
    _ids.remove(link);
    _hello.remove(link)?.completeError(StateError('link closed'));
    if (identical(_asking, link)) {
      _replied(ReplyMsg(accept: false, reason: _leaving[link] == true ? _withdrawn : 'lost'));
    }
    if (identical(_accepted?.link, link)) {
      _startTimer?.cancel();
      _accepted = null;
    }
    if (identical(incoming?.link, link)) {
      _replyTimer?.cancel();
      incoming = null;
    }
    _changed();
  }

  /// Phân xử hai lời thách chéo qua [link]: âm là máy này nhường (id nhỏ hơn), dương là máy kia nhường; null khi
  /// không biết id máy kia (bản cũ không gửi) hay trùng id: khi đó như cũ, tự từ chối "bận".
  int? _tie(MatchLink link) {
    final them = _ids[link];
    if (them == null || them == id) return null;
    return id.compareTo(them);
  }

  void _onMessage(MatchLink link, NetMsg m) {
    switch (m) {
      case HelloMsg():
        _cards[link] = m.card;
        _compatible[link] = m.compatible;
        if (m.id.isNotEmpty) _ids[link] = m.id;
        _hello.remove(link)?.complete(m);
      case ChallengeMsg(:final bestOf, :final region, :final night, :final rain):
        final card = _cards[link];
        if (card == null) {
          // chưa nhận lời chào đọc được (lời chào hỏng bị bỏ ở đường truyền, có ghi log): không biết phiên bản bên kia,
          // không được báo "khác phiên bản"; báo không kết nối được
          debugPrint('LobbyController: challenge before a readable hello, refused as failed');
          link.send(const ReplyMsg(accept: false, reason: 'failed'));
        } else if (!(_compatible[link] ?? false) || (bestOf != 1 && bestOf != 3) || !_knownRegions.contains(region)) {
          // khác phiên bản, hay lời thách không đọc được (thể thức, sân lạ): coi như khác phiên bản
          link.send(const ReplyMsg(accept: false, reason: 'version'));
        } else if (identical(_asking, link) && _tie(link) != null) {
          // hai máy cùng thách nhau qua một kết nối (cùng bấm đấu lại): máy id nhỏ hơn rút lời thách của mình (không
          // báo gì) và nhận lời thách của máy kia; máy id lớn hơn bỏ qua lời thách tới, chờ lời nhận
          if (_tie(link)! < 0) {
            _asking = null;
            _replied(const ReplyMsg(accept: false, reason: _yielded));
            incoming = Incoming(link, card, bestOf, region, night: night, rain: rain);
            _answer(true, null);
          }
        } else if (_busyFor(link)) {
          link.send(const ReplyMsg(accept: false, reason: 'busy'));
        } else {
          incoming = Incoming(link, card, bestOf, region, night: night, rain: rain);
          _replyTimer = Timer(replyTimeout, () => _answer(false, 'timeout'));
          _changed();
        }
      case ReplyMsg():
        if (identical(_asking, link)) _replied(m);
      case StartMsg(:final seed):
        final inc = _accepted;
        if (inc != null && identical(inc.link, link)) {
          _startTimer?.cancel();
          _accepted = null;
          _begin(MatchPlan(
              role: VersusRole.guest,
              link: link,
              them: inc.card,
              bestOf: inc.bestOf,
              region: inc.region,
              seed: seed,
              night: inc.night,
              rain: inc.rain));
        }
      case ByeMsg():
        _byes[link] = true;
        unawaited(link.close());
      case FxBatchMsg() || OverMsg() || SurrenderMsg():
        break;
    }
  }

  /// Vào trận: sảnh buông kết nối (lời nhắn tới sau đó giữ trong hộp thư của kết nối, chờ màn trận nhận), báo [starts].
  void _begin(MatchPlan plan) {
    _match = plan.link;
    plan.link
      ..onMessage = null
      ..onDatagram = null;
    _starts.add(plan);
    _changed();
  }

  /// Mở thẻ trang bị của [p]: nối tới, chào nhau; trả kết nối, thẻ của họ, có cùng phiên bản không. Nối hỏng hay
  /// 5 giây không nghe lời chào thì ném lỗi. Nối hỏng thì người đó rời danh sách (họ đã đi mà mạng chưa kịp báo) tới
  /// khi họ báo hiện diện lại.
  Future<(MatchLink, PlayerCard, bool)> open(Peer p) async {
    final MatchLink link;
    try {
      link = await transport.connect(p);
    } catch (_) {
      _gone[p.presence.id] = p.seenMs;
      _filterPeers();
      _changed();
      rethrow;
    }
    final w = _hello[link] = Completer<HelloMsg>();
    _wire(link);
    try {
      final h = await w.future.timeout(const Duration(seconds: 5));
      return (link, h.card, h.compatible);
    } catch (_) {
      _hello.remove(link);
      await link.close();
      rethrow;
    }
  }

  /// Đóng một kết nối (đóng thẻ không thách, về sảnh): chào về rồi đóng.
  Future<void> close(MatchLink link) async {
    if (link.closed) return;
    _leaving[link] = true;
    link.send(const ByeMsg());
    await link.close();
  }

  /// Thách qua [link] với thể thức [bestOf] và sân [region]. Kết nối đã đóng thì báo mất kết nối, chưa nhận lời chào thì
  /// báo không kết nối được, khác phiên bản thì báo khác phiên bản (không gửi lời thách). Trả null khi đã nhận lời (trận bắt đầu qua [starts]; cả
  /// khi hai máy cùng thách nhau qua [link] và máy này nhường, nhận lời thách của máy kia), không thì lý do (cũng đặt
  /// vào [notice]; máy này tự rút lời thách bằng [close] thì không đặt, trả bị từ chối). Chờ quá thời hạn trả lời (cộng
  /// 2 giây đường truyền) thì coi như không trả lời. Đang bận (trừ đấu lại qua kết nối trận đang có) thì không gửi, báo
  /// bận.
  Future<Notice?> challenge(MatchLink link,
      {required int bestOf, required String region, bool night = false, bool rain = false}) async {
    // kết nối đóng trước (máy kia rời sảnh, khoá màn khi thẻ đang mở): báo mất kết nối; đóng là đã xoá cờ cùng phiên
    // bản, xét cờ trước thì báo nhầm "khác phiên bản"
    if (link.closed) return _say(Notice.lost);
    final same = _compatible[link];
    // chưa nhận lời chào đọc được: không biết phiên bản bên kia
    if (same == null) return _say(Notice.failed);
    if (!same) return _say(Notice.version);
    if (_busyFor(link)) return _say(Notice.busy);
    final w = _reply = Completer<ReplyMsg>();
    _asking = link;
    notice = null;
    _changed();
    link.send(ChallengeMsg(bestOf: bestOf, region: region, night: night, rain: rain));
    final r = await w.future.timeout(replyTimeout + const Duration(seconds: 2),
        onTimeout: () => const ReplyMsg(accept: false, reason: 'timeout'));
    _asking = null;
    _reply = null;
    if (r.reason == _withdrawn) {
      // máy này tự rút lời thách (đóng thẻ, rời sảnh): không báo gì
      _changed();
      return Notice.declined;
    }
    if (r.reason == _yielded) {
      // đã nhận lời thách chéo của máy kia: trận bắt đầu qua [starts] khi máy kia gửi lời bắt đầu
      _changed();
      return null;
    }
    if (!r.accept || link.closed) return _say(r.accept ? Notice.lost : noticeOf(r.reason));
    final seed = math.Random().nextInt(1 << 20);
    link.send(StartMsg(seed: seed));
    _begin(MatchPlan(
        role: VersusRole.host,
        link: link,
        them: _cards[link]!,
        bestOf: bestOf,
        region: region,
        seed: seed,
        night: night,
        rain: rain));
    return null;
  }

  /// Lời trả lời cho lời thách đang chờ (lần đầu mới tính: trả lời trùng, hay tới sau khi kết nối đóng thì bỏ).
  void _replied(ReplyMsg m) {
    final w = _reply;
    if (w != null && !w.isCompleted) w.complete(m);
  }

  Notice _say(Notice n) {
    notice = n;
    _changed();
    return n;
  }

  /// Nhận lời thách đang chờ: chờ người thách bắt đầu trận (quá [startTimeout] thì thôi).
  void accept() => _answer(true, null);

  /// Từ chối lời thách đang chờ.
  void decline() => _answer(false, 'declined');

  void _answer(bool yes, String? reason) {
    final inc = incoming;
    if (inc == null) return;
    _replyTimer?.cancel();
    incoming = null;
    inc.link.send(ReplyMsg(accept: yes, reason: reason));
    if (yes) {
      _accepted = inc;
      _startTimer = Timer(startTimeout, () {
        if (!identical(_accepted, inc)) return;
        _accepted = null;
        _say(Notice.failed);
      });
    }
    _changed();
  }

  /// Hết trận (màn kết quả): kết nối trận về tay sảnh, để thách hay nhận lời đấu lại. Màn trận phải gọi `stop()` của
  /// `MatchHost` / `MatchGuest` trước (thôi nghe kết nối); trận đấu lại dựng `MatchHost` / `MatchGuest` mới (bộ lọc số
  /// thứ tự tính theo từng cái).
  void reclaim(MatchLink link) {
    if (link.closed) return;
    link
      ..onDatagram = null
      ..onMessage = (m) => _onMessage(link, m);
  }

  /// Rời màn trận về sảnh: hết bận, chào về, đóng kết nối trận.
  Future<void> endMatch(MatchLink link) async {
    if (identical(_match, link)) _match = null;
    await close(link);
    _changed();
  }

  /// Màn trận báo mất kết nối (giữa trận, hay máy khách mất kết nối trước khi tin hết trận tới): không thắng thua,
  /// sảnh báo mất kết nối.
  void lost() => _say(Notice.lost);

  void clearNotice() {
    if (notice == null) return;
    notice = null;
    _changed();
  }
}
