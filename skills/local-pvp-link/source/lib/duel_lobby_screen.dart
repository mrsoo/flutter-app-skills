// lib/app/screens/duel_lobby_screen.dart
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, ValueListenable, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;

import '../../net/ble_radio.dart' show BleBlock, BleBlocked;
import '../../net/ble_transport.dart';
import '../../net/lan_transport.dart';
import '../../net/lobby_controller.dart';
import '../../net/net_route.dart';
import '../../net/player_card.dart';
import '../../net/transport.dart';
import '../palette.dart';
import '../progress.dart';
import '../strings.dart';
import '../ui_kit.dart';
import 'arena_stage.dart';
import 'hero_name_field.dart';
import 'map_screen.dart' show MapArt;
import 'player_card_view.dart';
import 'room_code_card.dart';

/// Cách bật lại Bluetooth theo lý do và loại máy (spec Bluetooth mục 5).
String bleBlockText(BleBlock b, TargetPlatform p) {
  final android = p == TargetPlatform.android, mac = p == TargetPlatform.macOS;
  return switch (b) {
    BleBlock.off => android ? S.bleOffAndroid : (mac ? S.bleOffMac : S.bleOffIos),
    BleBlock.denied => android ? S.bleDeniedAndroid : (mac ? S.bleDeniedMac : S.bleDeniedIos),
    BleBlock.locationDenied => S.bleLocationDenied,
    BleBlock.locationOff => S.bleLocationOff,
    BleBlock.unsupported => S.bleUnsupported,
  };
}

/// Lý do chặn mà chỉ người dùng tự sửa trong Cài đặt của app mới hết (quyền bị từ chối: iPhone, Mac chỉ hỏi một lần;
/// Android từ chối hai lần thì thôi hiện hộp thoại): màn chặn có thêm nút mở Cài đặt.
bool bleNeedsSettings(BleBlock b) => b == BleBlock.denied || b == BleBlock.locationDenied;

/// Sảnh đấu giao hữu (spec giao hữu, mục 2.1–2.5): lần đầu chưa có tên nhân vật thì mở ô đặt tên trước; có tên thì báo
/// hiện diện trong mạng và mở võ đài ([ArenaStage], spec võ đài 2026-11-02): mình đứng mép trái, kiếm khách quanh đây
/// đứng trên sân thành người que. Chạm một người: họ bước lên chào, thẻ trang bị và thách đấu. Lời thách đến: người
/// thách bước ra giữa sân, hiện chiến thư. Lời thách được nhận thì [onMatch] mở màn trận. App xuống nền khi không có
/// màn trận thì rời sảnh (thôi báo hiện diện, đóng cổng nghe), lên lại thì mở lại. Đầu màn: tiêu đề, số kiếm khách,
/// nút "?" (lời dặn theo đường), công tắc đường Wi-Fi / Bluetooth.
///
/// Đường truyền (spec Bluetooth mục 2, 5): có Wi-Fi thì Wi-Fi, không thì Bluetooth (đầu sảnh icon Bluetooth); Wi-Fi
/// bật tắt khi đang ở sảnh thì đổi đường ngay, đang trong trận thì chờ trận xong. Bluetooth đang chờ người dùng trả lời
/// lời xin quyền: hiện đang chờ; tắt, thiếu quyền: cách bật lại theo loại máy, nút thử lại (thiếu quyền: thêm nút mở
/// Cài đặt).
class DuelLobbyScreen extends StatefulWidget {
  const DuelLobbyScreen(
      {super.key,
      required this.progress,
      required this.onMatch,
      this.transport,
      this.transportFor,
      this.routes,
      this.openSettings,
      this.seed});

  final Progress progress;

  /// Mở màn trận giao hữu khi một lời thách được nhận (phòng kiếm truyền màn trận giao hữu); chỉ xong khi màn trận đã
  /// đóng hẳn. Màn trận tự tăng, giảm [LobbyController.matchScreens]; xong thì sảnh tự gọi [LobbyController.endMatch].
  final Future<void> Function(BuildContext context, LobbyController controller, MatchPlan plan) onMatch;

  /// Đường truyền cố định (test, soi hình): không chọn đường theo Wi-Fi. Null: chọn theo Wi-Fi ([transportFor],
  /// [routes]).
  final MatchTransport? transport;

  /// Đường truyền theo đường (spec Bluetooth mục 2), tạo một lần mỗi đường trong một lần mở sảnh; null: Wi-Fi là
  /// [LanTransport], Bluetooth là [BleTransport] (radio dùng chung của app).
  final MatchTransport Function(NetRoute route)? transportFor;

  /// Canh có Wi-Fi không, đổi đường ngay ở sảnh; null: hỏi cổng mạng thật mỗi 2 giây. Bỏ qua khi có [transport].
  final RouteWatch? routes;

  /// Mở Cài đặt của app (quyền Bluetooth bị từ chối); null: [openAppSettings].
  final Future<void> Function()? openSettings;

  /// Hạt giống tên gợi ý (soi hình).
  final int? seed;

  @override
  State<DuelLobbyScreen> createState() => _DuelLobbyScreenState();
}

class _DuelLobbyScreenState extends State<DuelLobbyScreen> with WidgetsBindingObserver {
  late final _c =
      LobbyController(transport: widget.transport ?? _transportFor(NetRoute.wifi), progress: widget.progress);
  late final _routes = widget.routes ?? RouteWatch(InterfaceWifiProbe());

  /// Đường truyền đã tạo theo đường: mỗi đường một cái, đổi qua đổi lại thì dùng lại (Bluetooth chỉ một radio).
  final _transports = <NetRoute, MatchTransport>{};

  /// Đường đang chạy (khớp đường truyền của [_c]; đường cố định Bluetooth thì là Bluetooth); đường chờ đổi khi trận
  /// xong; lý do Bluetooth bị chặn; đang chờ Bluetooth sẵn sàng (lần đầu hỏi quyền: tới 30 giây).
  late NetRoute _route = widget.transport is BleTransport ? NetRoute.ble : NetRoute.wifi;
  NetRoute? _pending;
  BleBlock? _block;
  bool _waiting = false;

  /// Tăng mỗi lần mở sảnh, đổi đường, xuống nền: kết quả của lần mở cũ (mở hỏng tới muộn) thì bỏ.
  int _gen = 0;

  bool get _ble => _route == NetRoute.ble;

  MatchTransport _transportFor(NetRoute r) => _transports[r] ??=
      _watchRadio(widget.transportFor?.call(r) ?? (r == NetRoute.ble ? BleTransport() : LanTransport()));

  /// Đường truyền Bluetooth đang nghe trạng thái radio ([BleTransport.block]).
  final _radios = <BleTransport>{};

  /// Nghe Bluetooth tắt, bật lại của đường truyền [t] (nếu là Bluetooth).
  MatchTransport _watchRadio(MatchTransport t) {
    if (t is BleTransport && _radios.add(t)) t.block.addListener(_onRadio);
    return t;
  }
  final _nameKey = GlobalKey<HeroNameRowState>();
  StreamSubscription<MatchPlan>? _sub;
  late bool _named = widget.progress.heroName.isNotEmpty;
  bool _going = false, _dialog = false, _startFailed = false;

  /// Sảnh đã dừng vì app xuống nền: lên lại thì mở lại.
  bool _asleep = false;

  /// Sảnh Wi-Fi vắng quá [quietAfter] (spec Wi-Fi bị chặn dò tìm, mục A): hiện lời dặn mạng có thể chặn dò tìm, nút
  /// Bluetooth và mã phòng. Có người, có lời thách, đổi đường, xuống nền thì thôi.
  static const quietAfter = Duration(seconds: 8);
  Timer? _quietTimer;
  bool _quiet = false;

  /// Thẻ trang bị đã biết của người trên võ đài (lấy khi mở thẻ, khi họ thách mình), theo id; chỉ trong lần mở sảnh
  /// này, không ghi xuống máy.
  final _cards = <String, PlayerCard>{};

  /// Người đang mở thẻ; người mình đang thách (chờ trả lời); người đang thách mình (id trong danh sách).
  String? _picked, _asking, _challenger;

  /// Tăng khi đổi đường truyền: người trên võ đài tan mực. Danh sách người của đường cũ lúc đổi (võ đài coi như trống
  /// tới khi có danh sách mới, người cũ tan mực chứ không đứng lại).
  int _epoch = 0;
  List<Peer>? _stale;

  Progress get _p => widget.progress;

  @override
  void initState() {
    super.initState();
    _c.addListener(_onChange);
    _sub = _c.starts.listen(_play);
    WidgetsBinding.instance.addObserver(this);
    final fixed = widget.transport;
    if (fixed != null) _watchRadio(fixed);
    MapArt.load().then((_) {
      if (mounted) setState(() {});
    });
    if (_named) _start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _quietTimer?.cancel();
    for (final t in _radios) {
      t.block.removeListener(_onRadio);
    }
    _routes.stop();
    unawaited(_sub?.cancel());
    _c.removeListener(_onChange);
    final c = _c, made = [..._transports.values];
    unawaited(c.stop().whenComplete(() {
      c.dispose();
      // đường truyền sảnh tự tạo: bỏ hẳn sau khi dừng
      for (final t in made) {
        if (t is BleTransport) t.dispose();
      }
    }));
    super.dispose();
  }

  void _start() {
    if (_going) return;
    _going = true;
    _startFailed = false;
    _block = null;
    final gen = ++_gen;
    unawaited(_open(gen).catchError((Object e) {
      if (gen == _gen) _failed(e);
    }));
  }

  /// Đường người chơi đã chọn bằng icon đường ở đầu sảnh ([Progress.duelRoute]); null: chưa chọn lần nào, tự theo
  /// Wi-Fi (cả cờ dựng `OB_ROUTE`).
  NetRoute? get _chosen => switch (_p.duelRoute) {
    'wifi' => NetRoute.wifi,
    'ble' => NetRoute.ble,
    _ => null,
  };

  /// Chọn đường: người chơi đã chọn thì theo đó, không thì theo Wi-Fi và canh Wi-Fi bật tắt (đường cố định thì thôi);
  /// mở sảnh trên đường đó.
  Future<void> _open(int gen) async {
    if (widget.transport == null) {
      final r = _chosen ?? await _routes.check();
      // trong lúc hỏi: đã xuống nền, đã đổi đường, đã rời màn
      if (!mounted || gen != _gen) return;
      if (r != _route) {
        await _c.useTransport(_transportFor(r));
        if (!mounted || gen != _gen) return;
        setState(() => _route = r);
      }
      if (_chosen == null) _routes.start(_route, _onRoute);
    }
    await _wait(_c.start);
    if (mounted && gen == _gen) _watchQuiet();
  }

  /// Canh sảnh Wi-Fi vắng: đang mở, không có ai, không có lời thách thì đếm [quietAfter] rồi hiện lời dặn; khác đi thì
  /// thôi đếm, ẩn lời dặn (gọi trong lúc dựng lại hay ngay trước [setState]).
  void _watchQuiet() {
    final lonely = _named && _going && !_asleep && !_ble && _block == null && _c.peers.isEmpty && _c.incoming == null;
    if (!lonely) {
      _quietTimer?.cancel();
      _quietTimer = null;
      _quiet = false;
      return;
    }
    if (_quiet || _quietTimer != null) return;
    _quietTimer = Timer(quietAfter, () {
      _quietTimer = null;
      if (mounted) setState(() => _quiet = true);
    });
  }

  /// Mở thẻ mã phòng (đường Wi-Fi có mã).
  void _openCode() {
    final t = _c.transport;
    if (t is RoomCodes) unawaited(RoomCodeCard.show(context, codes: t as RoomCodes, progress: _p));
  }

  /// Chạy [f] (mở đường truyền); đường Bluetooth thì hiện đang chờ trong lúc đó (lần đầu máy hỏi quyền Bluetooth).
  Future<void> _wait(Future<void> Function() f) async {
    final show = _ble && mounted;
    if (show) setState(() => _waiting = true);
    try {
      await f();
    } finally {
      if (show && mounted) setState(() => _waiting = false);
    }
  }

  /// Mở sảnh hỏng: Bluetooth tắt hay thiếu quyền thì hiện cách bật lại; lỗi khác báo không kết nối được. Có nút thử
  /// lại.
  void _failed(Object e) {
    debugPrint('DuelLobby: $e');
    _going = false;
    _startFailed = true;
    _watchQuiet();
    if (e is BleBlocked) {
      _block = e.reason;
    } else {
      _c.notice = Notice.failed;
    }
    if (mounted) setState(() {});
  }

  /// Wi-Fi bật hay tắt: đổi đường ngay; đang có trận (cả màn kết quả, đấu lại) thì hoãn tới khi trận xong.
  void _onRoute(NetRoute r) {
    // người chơi đã chọn đường: Wi-Fi bật tắt không đổi nữa
    if (!mounted || _chosen != null) return;
    if (_c.inMatch || _c.matchScreens > 0) {
      _pending = r;
      return;
    }
    unawaited(_switchTo(r));
  }

  /// Chạm icon đường ở đầu sảnh: đổi sang đường kia (Wi-Fi, Bluetooth) và ghi lại lựa chọn (thôi tự đổi theo Wi-Fi).
  /// Đang có trận (cả màn kết quả, đấu lại) thì hoãn tới khi trận xong như khi Wi-Fi đổi.
  void _toggleRoute() {
    if (widget.transport != null || _asleep) return;
    final next = (_pending ?? _route) == NetRoute.wifi ? NetRoute.ble : NetRoute.wifi;
    _p.setDuelRoute(next.name);
    _routes.stop();
    if (_c.inMatch || _c.matchScreens > 0) {
      _pending = next;
      return;
    }
    unawaited(_switchTo(next));
  }

  /// Đổi sang đường [r]: dừng đường cũ, mở đường mới (cả khi lần mở trước hỏng: Bluetooth tắt mà Wi-Fi bật lại).
  Future<void> _switchTo(NetRoute r) async {
    _pending = null;
    if (r == _route || !mounted || _asleep) return;
    final gen = ++_gen;
    setState(() {
      _route = r;
      _block = null;
      _startFailed = false;
      _epoch++;
      _stale = _c.peers;
      _watchQuiet();
    });
    _c.clearNotice();
    _going = true;
    try {
      await _wait(() async {
        await _c.useTransport(_transportFor(r));
        // lần mở trước hỏng (sảnh chưa mở): mở trên đường mới; đang mở thì không làm gì
        await _c.start();
      });
      if (mounted && gen == _gen) _watchQuiet();
    } catch (e) {
      if (gen == _gen) _failed(e);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused || AppLifecycleState.hidden:
        // nằm nền: thôi canh Wi-Fi, thôi báo hiện diện (máy khác khỏi thấy người không trả lời được), đóng cổng nghe
        // (iOS có thể thu hồi), thôi phát và dò Bluetooth; đang có màn trận thì giữ nguyên, màn trận tự lo. Màn chặn
        // Bluetooth cũng ngủ: lên lại (có khi vừa bật Bluetooth trong Cài đặt) thì tự mở lại
        if (!_named || _asleep || _c.matchScreens > 0) return;
        if (!_going && !_startFailed) return;
        _routes.stop();
        _gen++;
        _asleep = true;
        _watchQuiet();
        if (!_going) return;
        _going = false;
        unawaited(_c.stop());
      case AppLifecycleState.resumed:
        if (!_asleep) return;
        _asleep = false;
        if (_startFailed) _c.clearNotice();
        _start();
      case AppLifecycleState.inactive || AppLifecycleState.detached:
        break;
    }
  }

  /// Bluetooth đổi trạng thái khi đang ở sảnh Bluetooth: tắt hay mất quyền thì dừng sảnh (máy chủ GATT, phát, dò đã
  /// mất theo radio), hiện màn chặn; bật lại thì tự mở lại sảnh (phục vụ, phát, dò lại từ đầu). Đang có trận thì để
  /// trận tự lo (kết nối canh 3 giây), trận xong mới xét.
  void _onRadio() {
    final t = _c.transport;
    if (!mounted || _asleep || !_ble || t is! BleTransport) return;
    final b = t.block.value;
    if (b != null) {
      if (_block == b || _c.inMatch || _c.matchScreens > 0) return;
      _gen++;
      _going = false;
      _startFailed = true;
      _c.clearNotice();
      setState(() => _block = b);
      unawaited(_c.stop());
    } else if (_block != null && !_going) {
      _retry();
    }
  }

  void _retry() {
    _c.clearNotice();
    setState(() => _block = null);
    _start();
  }

  Future<void> _settings() async {
    try {
      await (widget.openSettings ?? openAppSettings)();
    } catch (e) {
      debugPrint('DuelLobby: open settings: $e');
    }
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {
      _findChallenger();
      _watchQuiet();
    });
    if (_c.incoming != null && !_dialog && _c.matchScreens == 0) {
      _dialog = true;
      IncomingChallenge.show(context, _c).whenComplete(() => _dialog = false);
    }
  }

  /// Người đang thách mình là ai trên võ đài: cùng tên, cùng gia huy (không thì cùng tên); thẻ của họ thành đồ của
  /// người que. Không có trong danh sách thì võ đài dựng người lạ từ thẻ.
  void _findChallenger() {
    final inc = _c.incoming;
    if (inc == null) {
      _challenger = null;
      return;
    }
    final c = inc.card, peers = _c.peers;
    final p = peers.where((p) => p.presence.name == c.name && p.presence.crest == c.crest).firstOrNull ??
        peers.where((p) => p.presence.name == c.name).firstOrNull;
    _challenger = p?.presence.id;
    if (p != null) _cards[p.presence.id] = c;
  }

  /// Đổi trạng thái võ đài từ lời gọi của thẻ nổi (có khi gọi lúc thẻ đang gỡ khỏi cây): để sau khung đó.
  void _later(VoidCallback f) => scheduleMicrotask(() {
    if (mounted) setState(f);
  });

  /// Chạm một người trên võ đài: họ bước lên chào, mở thẻ trang bị; biết thẻ thì người que mặc đúng đồ; đang chờ trả
  /// lời thì mình bước ra đối mặt.
  void _pick(Peer peer) {
    final id = peer.presence.id;
    _c.clearNotice();
    setState(() => _picked = id);
    GearCardSheet.show(context, _c, peer,
            onCard: (card) => _later(() => _cards[id] = card),
            onWaiting: (v) => _later(() => _asking = v ? id : (_asking == id ? null : _asking)))
        .whenComplete(() => _later(() {
              if (_picked == id) _picked = null;
            }));
  }

  Future<void> _play(MatchPlan m) async {
    // màn trận đang mở (đấu lại từ màn kết quả): màn đó tự nhận trận mới
    if (_c.matchScreens > 0) return;
    if (!mounted) {
      unawaited(_c.endMatch(m.link));
      return;
    }
    // màn trận đóng hẳn (kể cả các trận đấu lại trong đó) thì trận hết: về sảnh, hết bận, đóng kết nối trận, kể cả khi
    // màn trận quên gọi (gọi lại vô hại)
    try {
      await widget.onMatch(context, _c, m);
    } finally {
      await _c.endMatch(m.link);
      // Wi-Fi đổi trong lúc trận: giờ mới đổi đường; không thì xét Bluetooth có bị tắt trong lúc trận không
      final p = _pending;
      if (p != null && mounted) {
        unawaited(_switchTo(p));
      } else {
        _onRadio();
      }
    }
  }

  /// Cổng đặt tên: ghi tên đang nhập (ô trống thì nhận tên gợi ý đang hiện); có tên thì mở sảnh.
  void _confirmName() {
    _nameKey.currentState?.saveOrSuggest();
    if (_p.heroName.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() => _named = true);
    _start();
  }

  @override
  Widget build(BuildContext context) => _named
      ? _arena(context)
      : InkPage(title: S.arenaTitle, icon: UiArt.iconFriendly, progress: _p, bodyTop: .2, child: _gate());

  Widget _gate() => SingleChildScrollView(
    child: Column(
      children: [
        Text(S.heroNameFirst,
            textAlign: TextAlign.center, style: TextStyle(fontSize: 16, height: 1.4, color: fade(Tone.ink, .8))),
        const SizedBox(height: 22),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: HeroNameRow(key: _nameKey, progress: _p, seed: widget.seed),
        ),
        const SizedBox(height: 26),
        Semantics(
          button: true,
          label: S.heroName,
          excludeSemantics: true,
          child: InkPressable(
            key: const ValueKey('lobby_name_ok'),
            onTap: _confirmName,
            progress: _p,
            tip: S.heroName,
            pressScale: .9,
            child: const InkSeal(icon: UiArt.iconTick, size: 70, angle: -.1),
          ),
        ),
      ],
    ),
  );

  /// Lời dặn của nút "?" theo đường đang dùng; Wi-Fi thêm chỗ cần xem theo loại máy (iPhone: quyền Mạng cục bộ).
  String get _help {
    if (_ble) return S.arenaHelpBle;
    return switch (defaultTargetPlatform) {
      TargetPlatform.iOS => '${S.arenaHelpWifi}\n${S.localNetworkHelp}',
      TargetPlatform.android => '${S.arenaHelpWifi}\n${S.guestNetworkHelp}',
      _ => S.arenaHelpWifi,
    };
  }

  /// Võ đài (spec võ đài): cảnh và người que kín màn, đầu màn (tiêu đề, số kiếm khách, nút "?", công tắc đường), lời
  /// báo, võ đài vắng hay màn chặn Bluetooth giữa sân, nút lui góc dưới trái. Cảnh luôn sáng: thanh trạng thái chữ tối.
  Widget _arena(BuildContext context) {
    final mq = MediaQuery.of(context), pad = mq.padding, m = ArenaMetrics(mq.size);
    final peers = _c.peers, notice = _c.notice, inc = _c.incoming;
    final scanning = _block == null && !(_ble && _waiting && peers.isEmpty);
    final top = pad.top + 8;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: Palette.paper,
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            Positioned.fill(
              child: ArenaStage(
                progress: _p,
                peers: _block != null || identical(peers, _stale) ? const [] : peers,
                cards: _cards,
                picked: _picked,
                asking: _asking,
                challenger: _challenger,
                visitor: _challenger == null ? inc?.card : null,
                epoch: _epoch,
                onTap: _pick,
              ),
            ),
            // đầu màn: icon hai người que, tiêu đề, số kiếm khách (0 người thì không hiện); nút "?" và công tắc đường.
            // Đang chờ trả lời thì ẩn: thẻ trang bị thu gọn nằm chỗ này
            Positioned(
              left: 16 + pad.left,
              right: 16 + pad.right,
              top: top,
              child: AnimatedOpacity(
                opacity: _asking == null ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: _title(scanning && peers.isNotEmpty ? peers.length : 0),
                        ),
                      ),
                    ),
                    _codeButton(),
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: _HelpButton(key: const ValueKey('lobby_help'), tip: _help, progress: _p),
                    ),
                    const SizedBox(width: 8),
                    _RouteSwitch(route: _route, progress: _p, onTap: widget.transport == null ? _toggleRoute : null),
                  ],
                ),
              ),
            ),
            if (notice != null)
              Positioned(left: 16 + pad.left, right: 16 + pad.right, top: top + 76, child: _notice(notice)),
            if (_block != null)
              _middle(pad, _blocked(_block!))
            else if (_ble && _waiting && peers.isEmpty)
              _onFloor(m, _ScanState(icon: UiArt.iconBluetooth, text: S.bleWaiting, textKey: 'lobby_ble_wait'))
            else if (_quiet && !_ble && peers.isEmpty && inc == null)
              _onFloor(m, _quietState())
            else if (peers.isEmpty && inc == null)
              _onFloor(
                  m,
                  _ScanState(
                      icon: _ble ? UiArt.iconBluetooth : UiArt.iconNearby, text: S.lobbyEmpty, textKey: 'lobby_empty')),
            Positioned(
              left: InkPage.backInset + pad.left,
              bottom: InkPage.backInset + pad.bottom,
              child: InkIconButton(
                UiArt.iconBack,
                label: S.back,
                size: InkPage.backSize,
                progress: _p,
                onTap: () => Navigator.of(context).maybePop(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Mã phòng của đường Wi-Fi đang dùng (null: đường không có mã, hay chưa có mã).
  ValueListenable<String?>? get _roomCode {
    final t = _c.transport;
    return !_ble && t is RoomCodes ? (t as RoomCodes).roomCode : null;
  }

  /// Nút mã phòng ở đầu màn, trước nút "?" (chỉ khi có mã).
  Widget _codeButton() {
    final code = _roomCode;
    if (code == null) return const SizedBox.shrink();
    return ValueListenableBuilder<String?>(
      valueListenable: code,
      builder: (_, v, _) => v == null
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.only(left: 8, top: 3),
              child: RoomCodeButton(key: const ValueKey('lobby_code'), onTap: _openCode, progress: _p),
            ),
    );
  }

  /// Võ đài Wi-Fi vắng lâu: sóng mực, lời dặn mạng có thể chặn dò tìm (iPhone thêm chỗ bật quyền Mạng cục bộ), nút
  /// chuyển Bluetooth và nút mã phòng (khi có mã).
  Widget _quietState() {
    final text = defaultTargetPlatform == TargetPlatform.iOS ? '${S.lobbyQuiet}\n${S.localNetworkHelp}' : S.lobbyQuiet;
    final code = _roomCode;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ScanState(icon: UiArt.iconNearby, text: text, textKey: 'lobby_quiet'),
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            InkIconButton(UiArt.iconBluetooth,
                key: const ValueKey('lobby_quiet_ble'),
                label: S.routeTipWifi,
                size: 48,
                progress: _p,
                onTap: widget.transport == null ? _toggleRoute : null),
            if (code != null)
              ValueListenableBuilder<String?>(
                valueListenable: code,
                builder: (_, v, _) => v == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(left: 22),
                        child: RoomCodeButton(
                            key: const ValueKey('lobby_quiet_code'), size: 48, onTap: _openCode, progress: _p),
                      ),
              ),
          ],
        ),
      ],
    );
  }

  /// Icon hai người que, tiêu đề "Võ đài"; dưới là số kiếm khách quanh đây ([n] 0 thì không có dòng này).
  Widget _title(int n) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const ExcludeSemantics(child: InkIcon(UiArt.iconFriendly, size: 40, width: 50)),
      const SizedBox(width: 8),
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(S.arenaTitle,
                key: const ValueKey('lobby_title'),
                maxLines: 1,
                style: onScene(const TextStyle(
                    fontFamily: 'Cormorant', fontSize: 30, fontWeight: FontWeight.w700, color: Palette.ink,
                    height: 1.05))),
          ),
          if (n > 0)
            Text(S.nearbyCount(n),
                key: const ValueKey('lobby_status'),
                maxLines: 1,
                style: onScene(const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600, color: Palette.ink, height: 1.3))),
        ],
      ),
    ],
  );

  /// Lời báo của sảnh (son, trên cảnh); đường truyền không mở được thì kèm nút thử lại.
  Widget _notice(Notice notice) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Flexible(
        child: Text(noticeText(notice),
            key: const ValueKey('lobby_notice'),
            textAlign: TextAlign.center,
            style: onScene(const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: Palette.seal))),
      ),
      if (_startFailed) ...[
        const SizedBox(width: 10),
        InkIconButton(
          UiArt.iconRetry,
          key: const ValueKey('lobby_retry'),
          label: S.reconnect,
          size: 40,
          progress: _p,
          onTap: _retry,
        ),
      ],
    ],
  );

  /// Đặt [child] giữa vùng kiếm khách, trên mặt sàn (võ đài vắng, chờ Bluetooth).
  Widget _onFloor(ArenaMetrics m, Widget child) {
    final cx = m.zoneL + m.col * 2, half = math.min(m.w * .3, 150.0);
    return Positioned(
      left: cx - half,
      width: half * 2,
      bottom: m.h - m.floor + 30 * m.u,
      child: child,
    );
  }

  /// Màn chặn Bluetooth đặt trên nền võ đài: thẻ mực giữa màn.
  Widget _middle(EdgeInsets pad, Widget child) => Positioned.fill(
    child: Padding(
      padding: EdgeInsets.fromLTRB(16 + pad.left, pad.top + 96, 16 + pad.right, pad.bottom + 84),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: InkCard(padding: const EdgeInsets.fromLTRB(38, 36, 38, 34), child: child),
        ),
      ),
    ),
  );

  /// Bluetooth tắt hay thiếu quyền (spec Bluetooth mục 5): icon Bluetooth gạch, cách bật lại theo loại máy, nút thử
  /// lại (máy không có Bluetooth thì không có nút); thiếu quyền thêm nút mở Cài đặt của app.
  Widget _blocked(BleBlock b) => SingleChildScrollView(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const UiArtImage(UiArt.iconBluetoothOff, width: 64, height: 64),
        const SizedBox(height: 16),
        Text(bleBlockText(b, defaultTargetPlatform),
            key: const ValueKey('lobby_ble_block'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16, height: 1.4, color: Tone.ink)),
        if (b != BleBlock.unsupported) ...[
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (bleNeedsSettings(b)) ...[
                InkIconButton(
                  UiArt.iconSettings,
                  key: const ValueKey('lobby_ble_settings'),
                  label: S.openSettings,
                  size: 48,
                  progress: _p,
                  onTap: _settings,
                ),
                const SizedBox(width: 22),
              ],
              InkIconButton(
                UiArt.iconRetry,
                key: const ValueKey('lobby_ble_retry'),
                label: S.reconnect,
                size: 48,
                progress: _p,
                onTap: _retry,
              ),
            ],
          ),
        ],
      ],
    ),
  );
}

/// Võ đài vắng, chờ Bluetooth: sóng mực lan từ icon đường đang dùng (đang dò), lời dặn ngắn bên dưới (chữ trên cảnh).
class _ScanState extends StatelessWidget {
  const _ScanState({required this.icon, required this.text, required this.textKey});

  final UiArt icon;
  final String text, textKey;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      _ScanRipple(size: 110, icon: icon, turn: icon == UiArt.iconNearby),
      const SizedBox(height: 4),
      Text(text,
          key: ValueKey(textKey),
          textAlign: TextAlign.center,
          style: onScene(
              const TextStyle(fontSize: 16.5, height: 1.4, fontWeight: FontWeight.w600, color: Palette.ink))),
    ],
  );
}

/// Nút "?" nhỏ cạnh công tắc đường: chạm hiện lời dặn chi tiết ([tip], theo đường đang dùng) trong nhãn mực, tự tan
/// sau vài giây; chạm lần nữa thì tắt.
class _HelpButton extends StatefulWidget {
  const _HelpButton({super.key, required this.tip, required this.progress});

  final String tip;
  final Progress progress;

  @override
  State<_HelpButton> createState() => _HelpButtonState();
}

class _HelpButtonState extends State<_HelpButton> {
  final _tip = InkTip();

  @override
  void dispose() {
    _tip.hide();
    super.dispose();
  }

  void _toggle() {
    if (_tip.showing) return _tip.hide();
    _tip
      ..show(context, widget.tip, progress: widget.progress, maxWidth: 300)
      ..hide(afterMs: 7000);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: S.helpTip,
    excludeSemantics: true,
    child: InkPressable(
      onTap: _toggle,
      progress: widget.progress,
      pressScale: .9,
      child: SizedBox.square(
        dimension: 40,
        child: CustomPaint(
          painter: const RoundFramePainter(),
          child: Center(
            child: Text('?',
                style: TextStyle(
                    fontFamily: 'Cormorant', fontSize: 24, fontWeight: FontWeight.w700, color: Tone.ink, height: 1)),
          ),
        ),
      ),
    ),
  );
}

/// Chọn đường ở góc trên phải: hai nút tròn mực như các nút khác của game (người dùng chọn kiểu A, 2026-11-02), Wi-Fi
/// (sóng Wi-Fi) và Bluetooth. Nút đường đang dùng đậm, có triện son nhỏ ở góc; nút kia mờ, chạm thì đổi sang đường đó.
/// Chạm giữ nút nào cũng hiện lời giải thích đường đang dùng. Khoá `lobby_route_<đường đang dùng>` nằm ở nút chạm để
/// đổi.
class _RouteSwitch extends StatelessWidget {
  const _RouteSwitch({required this.route, required this.progress, this.onTap});

  final NetRoute route;
  final Progress progress;
  final VoidCallback? onTap;

  static const _d = 44.0, _gap = 8.0, _seal = 15.0;

  @override
  Widget build(BuildContext context) {
    final ble = route == NetRoute.ble, tip = ble ? S.routeTipBle : S.routeTipWifi;
    Widget button(bool wifi) {
      final on = wifi != ble;
      // icon "người gần" là sóng phát ngang: xoay dựng đứng thành sóng Wi-Fi
      final art = InkIcon(wifi ? UiArt.iconNearby : UiArt.iconBluetooth, size: 22, idle: false);
      return Semantics(
        button: !on,
        selected: on,
        label: tip,
        excludeSemantics: true,
        child: InkPressable(
          key: on ? null : ValueKey('lobby_route_${route.name}'),
          onTap: on ? null : onTap,
          progress: progress,
          tip: tip,
          pressScale: .93,
          child: Opacity(
            opacity: on ? 1 : .38,
            child: SizedBox.square(
              dimension: _d,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: const RoundFramePainter(),
                      child: Center(child: wifi ? Transform.rotate(angle: -math.pi / 2, child: art) : art),
                    ),
                  ),
                  // triện son nhỏ đóng góc dưới phải của nút đang dùng
                  if (on)
                    const Positioned(
                        right: -3, bottom: -3, child: UiArtImage(UiArt.sealRound, width: _seal, height: _seal)),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [button(true), const SizedBox(width: _gap), button(false)],
    );
  }
}

/// Sóng mực lan đều từ tâm (đang dò người gần): ba vòng ensō nối nhau nở ra, nhạt dần; [icon] giữa vòng (đường đang
/// dùng). Nằm trên cảnh võ đài (luôn sáng): vòng tô màu mực của tranh.
class _ScanRipple extends StatefulWidget {
  const _ScanRipple({required this.size, required this.icon, this.turn = false});

  final double size;
  final UiArt icon;

  /// Xoay icon dựng đứng (sóng "người gần" thành sóng Wi-Fi, như công tắc đường).
  final bool turn;

  @override
  State<_ScanRipple> createState() => _ScanRippleState();
}

class _ScanRippleState extends State<_ScanRipple> with SingleTickerProviderStateMixin {
  // Ticker theo TickerMode: màn bị che hay app xuống nền thì thôi vẽ
  late final _wave = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600))..repeat();

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    return SizedBox.square(
      key: const ValueKey('lobby_scan'),
      dimension: s,
      child: CustomPaint(
        painter: _RipplePainter(_wave, inner: s * .2),
        child: Center(
          child: Transform.rotate(
              angle: widget.turn ? -math.pi / 2 : 0, child: UiArtImage(widget.icon, width: s * .3, height: s * .3)),
        ),
      ),
    );
  }
}

class _RipplePainter extends CustomPainter {
  _RipplePainter(this.t, {required this.inner}) : super(repaint: t);

  final Animation<double> t;
  final double inner;

  static const _rings = 3;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero), outer = size.shortestSide / 2;
    final enso = UiArt.btnRound.image != null;
    for (var i = 0; i < _rings; i++) {
      final p = (t.value + i / _rings) % 1;
      final r = inner + (outer - inner) * Curves.easeOut.transform(p);
      final a = math.pow(1 - p, 1.6).toDouble() * .6;
      if (enso) {
        // vòng ensō nét bút loang ra như vết mực, mỗi vòng xoay một góc riêng cho chỗ hở nét không trùng nhau
        canvas
          ..save()
          ..translate(c.dx, c.dy)
          ..rotate(i * 2.1 + p * .5)
          ..translate(-c.dx, -c.dy);
        paintUiArt(canvas, UiArt.btnRound, Rect.fromCircle(center: c, radius: r), opacity: a, tint: Palette.ink);
        canvas.restore();
      } else {
        canvas.drawCircle(
          c,
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2 * (1 - p) + .6
            ..color = fade(Palette.ink, a),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_RipplePainter old) => old.inner != inner;
}
