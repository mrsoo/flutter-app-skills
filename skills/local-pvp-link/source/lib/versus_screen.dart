// lib/app/screens/versus_screen.dart
import 'dart:async';

import 'package:flame/game.dart';
import 'package:flutter/material.dart';

import '../../game/duel_game.dart';
import '../../game/frame_pacer.dart';
import '../../game/music.dart';
import '../../game/versus.dart';
import '../../net/lobby_controller.dart';
import '../../net/match_guest.dart';
import '../../net/match_host.dart';
import '../../net/protocol.dart';
import '../hand_switch.dart';
import '../look.dart';
import '../palette.dart';
import '../progress.dart';
import '../strings.dart';
import '../ui_kit.dart';
import 'map_screen.dart' show MapArt;
import 'player_card_view.dart';
import '../game_top_band.dart';

/// Màn trận giao hữu (spec giao hữu, mục 2.6–2.8): chủ phòng chạy trận thật ([MatchHost]), khách vẽ bù nhìn
/// ([MatchGuest]); mỗi người thấy mình bên trái; có lễ mở màn như trận thường; không tạm dừng; độ trễ khứ hồi ở HUD cả
/// hai máy. Hết trận: thẻ kết quả (ai thắng, tỉ số hiệp, không thưởng), đấu lại (lời thách mới cùng thể thức, cùng sân,
/// qua kết nối cũ; lời thách của máy kia hiện ngay trên màn này) hay về sảnh. Đấu lại được nhận thì trận mới dựng ngay
/// trong màn này (game, chủ phòng, khách đều mới): màn chỉ đóng một lần, khi về sảnh. Mất kết nối giữa trận: thẻ mất
/// kết nối, vòng game dừng, về sảnh, không tính thắng thua. App xuống nền thì dừng vòng game (máy kia thấy mất kết nối
/// nếu quá 3 giây; lên lại mà kết nối đã chết thì máy này cũng hiện thẻ mất kết nối).
///
/// Đầu hàng: nút icon ở góc dưới (chỗ nút tạm dừng của trận thường, theo tay cầm), hay nút quay lại của hệ thống giữa
/// trận, mở thẻ hỏi nhỏ (trận không dừng); xác nhận thì máy này thua cả trận. Chủ phòng tự đặt kết quả; khách gửi lời
/// đầu hàng, chủ phòng đặt kết quả rồi gửi tin hết trận. Thẻ kết quả hai máy ghi ai đầu hàng. Máy kia về sảnh từ thẻ
/// kết quả (chào về) thì thẻ ghi họ đã rời, không phải mất kết nối.
///
/// Sảnh tự gọi [LobbyController.endMatch] khi [open] xong (màn đã đóng hẳn): màn không gọi, chỉ thôi nối trận trước khi
/// rời (đóng kết nối khi màn còn nối trận sẽ thành "mất kết nối" nhầm).
class VersusDuelScreen extends StatefulWidget implements OwnLook, MusicPage {
  const VersusDuelScreen({super.key, required this.controller, required this.plan, this.clock});

  final LobbyController controller;
  final MatchPlan plan;

  /// Đồng hồ ms đơn điệu cho lớp mạng; null là `Stopwatch` của màn (test truyền giờ giả).
  final double Function()? clock;

  /// Mở màn trận từ sảnh (truyền cho `DuelLobbyScreen.onMatch`); xong khi màn đã đóng hẳn (kể cả các trận đấu lại).
  static Future<void> open(BuildContext context, LobbyController c, MatchPlan plan, {double Function()? clock}) =>
      Navigator.of(context).push<void>(inkRoute(VersusDuelScreen(controller: c, plan: plan, clock: clock)));

  @override
  Track get music => Track.fight;

  @override
  State<VersusDuelScreen> createState() => VersusDuelScreenState();
}

class VersusDuelScreenState extends State<VersusDuelScreen> with WidgetsBindingObserver {
  LobbyController get _c => widget.controller;
  Progress get _p => _c.progress;

  final _watch = Stopwatch()..start();
  late final double Function() _now = widget.clock ?? () => _watch.elapsedMicroseconds / 1000;

  // trận đang có (mỗi lần đấu lại dựng mới hết)
  late MatchPlan _plan;
  late VersusSetup _setup;
  late DuelGame _game;
  late FramePacer _pacer;
  MatchHost? _host;
  MatchGuest? _guest;

  StreamSubscription<MatchPlan>? _starts;
  VersusResult? _result;
  Notice? _notice;

  /// [_lost]: mất kết nối giữa trận; [_away]: app đang ở nền; [_leaving]: đã bấm về sảnh (màn đang đóng); [_linkGone]:
  /// kết nối trận đã đóng (hết đấu lại được); [_left]: đóng vì máy kia chào về (tự rời, không phải rớt mạng).
  bool _lost = false, _asking = false, _dialog = false, _away = false, _leaving = false, _linkGone = false;
  bool _left = false;

  /// [_confirming]: thẻ hỏi đầu hàng đang mở; [_conceded]: máy này đã đầu hàng trận này (khách chờ tin hết trận).
  bool _confirming = false, _conceded = false;

  /// Trận đang đánh (chưa kết quả, chưa mất kết nối, chưa rời): đầu hàng được, nút quay lại hệ thống hỏi đầu hàng.
  bool get _live => !_lost && _result == null && !_leaving;

  /// Chỉ cho test: trận đang chạy, vai và kế hoạch trận của máy này.
  @visibleForTesting
  DuelGame get game => _game;
  @visibleForTesting
  VersusRole get role => _setup.role;
  @visibleForTesting
  MatchPlan get plan => _plan;

  @override
  void initState() {
    super.initState();
    _c.matchScreens++;
    _begin(widget.plan);
    _c.addListener(_onLobby);
    _starts = _c.starts.listen(_onStart);
    _p.addListener(_syncHz);
    WidgetsBinding.instance.addObserver(this);
    // kết nối trận đóng (máy kia về sảnh, mạng đứt hẳn): giữa trận lớp mạng tự báo mất; đang xem kết quả thì báo trên
    // thẻ: máy kia chào về là họ đã rời, không thì mất kết nối
    unawaited(widget.plan.link.done.then((_) {
      if (!mounted || _leaving) return;
      setState(() {
        _linkGone = true;
        _left = _c.saidBye(widget.plan.link);
        if (_result != null) _notice = _left ? null : Notice.lost;
      });
    }));
    // gia huy trên thẻ kết quả (sảnh thường đã nạp sẵn)
    MapArt.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  /// Dựng một trận: game (chủ phòng mở hiệp đầu ngay khi nạp xong, khách chờ ảnh chụp đầu), bộ điều nhịp, lớp mạng.
  void _begin(MatchPlan plan) {
    _plan = plan;
    _setup = plan.setup(PlayerCard.of(_p));
    final host = _setup.role == VersusRole.host;
    _game = DuelGame(
        progress: _p, region: plan.region, night: plan.night, rain: plan.rain, versus: _setup, rival: host ? 0 : null);
    _pacer = FramePacer(_game);
    final g = _game;
    void lost() => _onLost(g);
    if (host) {
      _host = MatchHost(game: g, link: plan.link, clock: _now, onLost: lost)..start();
    } else {
      _guest = MatchGuest(game: g, link: plan.link, clock: _now, onLost: lost)..start();
    }
    // nghe kết quả sau lớp mạng: chủ phòng gửi tin hết trận trước khi màn thôi nối trận
    g.versusResult.addListener(_onResult);
    _result = null;
    _notice = null;
    _lost = _asking = _confirming = _conceded = false;
    _syncHz();
    _pacer.start();
    if (_away) _pacer.suspend();
    g.away = _away;
  }

  /// Gỡ trận đang có: thôi nối mạng trước, rồi dừng vòng game.
  void _end() {
    _stopNet();
    _game.versusResult.removeListener(_onResult);
    _pacer
      ..suspend()
      ..dispose();
  }

  void _stopNet() {
    _host?.stop();
    _guest?.stop();
    _host = null;
    _guest = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _c.matchScreens--;
    _end();
    _c.removeListener(_onLobby);
    unawaited(_starts?.cancel());
    _p.removeListener(_syncHz);
    super.dispose();
  }

  void _syncHz() => _pacer.hz.value = _p.settings.hz;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // chỉ nằm nền thật mới dừng; `inactive` (kéo Trung tâm điều khiển, cuộc gọi đến hiện trên màn) vẫn đánh tiếp, không
    // thì quá 3 giây máy kia báo mất kết nối
    if (state == AppLifecycleState.inactive) return;
    _away = state != AppLifecycleState.resumed;
    _game.away = _away || _lost;
    if (_away) {
      _pacer.suspend();
    } else if (!_lost) {
      // lên lại: vòng game chạy tiếp; lớp mạng thấy lặng quá 3 giây thì báo mất kết nối ngay khung đầu
      _pacer.wake();
    }
  }

  /// Hết trận: thôi nối trận, kết nối về tay sảnh (để thách hay nhận lời đấu lại), hiện thẻ kết quả.
  void _onResult() {
    final r = _game.versusResult.value;
    if (r == null || _result != null || _lost || _leaving || !mounted) return;
    _stopNet();
    // đặt kết quả trước khi trả kết nối: lời thách đấu lại đang giữ được phát lại ngay lúc trả, phải thấy đã có kết quả
    _result = r;
    // chiến tích giao hữu đầu sảnh (chỉ số của mình)
    _c.progress.recordDuel(won: r.won);
    _c.reclaim(_plan.link);
    setState(() {
      _confirming = false;
      if (_linkGone && !_left) _notice = Notice.lost;
    });
    _onLobby();
  }

  /// Mất kết nối giữa trận (lớp mạng đã tự thôi nối): dừng vòng game (chủ phòng không tự đánh tiếp), thẻ mất kết nối,
  /// sảnh báo mất kết nối.
  void _onLost(DuelGame g) {
    if (!identical(g, _game) || _lost || _result != null || _leaving || !mounted) return;
    _stopNet();
    _pacer.suspend();
    g.away = true;
    _c.lost();
    setState(() => _lost = true);
  }

  /// Lời thách đấu lại qua kết nối trận này tới khi đang xem kết quả: hiện thẻ lời thách ngay trên màn này (sảnh không
  /// hiện khi có màn trận ở trên). Lời thách khác trong trận đã tự bị từ chối "bận".
  void _onLobby() {
    // đấu lại chéo: máy này đã nhường, nhận lời thách của máy kia mà máy kia không bắt đầu trận (sảnh báo không kết nối
    // được): thôi chờ, mở lại nút đấu lại
    if (mounted && _asking && _result != null && !_leaving && _c.notice == Notice.failed) {
      setState(() {
        _asking = false;
        _notice = Notice.failed;
      });
    }
    final inc = _c.incoming;
    if (!mounted || _result == null || _dialog || _leaving || inc == null || !identical(inc.link, _plan.link)) return;
    _dialog = true;
    IncomingChallenge.show(context, _c).whenComplete(() => _dialog = false);
  }

  /// Đấu lại được nhận (máy này thách hay máy này nhận lời): trận mới dựng ngay trong màn này, cùng kết nối.
  void _onStart(MatchPlan m) {
    if (!mounted || _leaving || !identical(m.link, _plan.link)) return;
    setState(() {
      _end();
      _begin(m);
    });
  }

  Future<void> _rematch() async {
    if (_asking || _linkGone) return;
    final plan = _plan;
    setState(() {
      _asking = true;
      _notice = null;
    });
    final n = await _c.challenge(plan.link, bestOf: plan.bestOf, region: plan.region, night: plan.night, rain: plan.rain);
    // nhận lời: trận mới tới qua [starts]; màn đã đổi trận hay đã rời thì thôi
    if (!mounted || n == null || !identical(plan, _plan)) return;
    setState(() {
      _asking = false;
      _notice = n;
    });
  }

  /// Rời màn về sảnh: thôi nối trận trước (sảnh đóng kết nối sau khi màn đóng); lời báo của lời thách đấu lại không
  /// mang ra sảnh, chỉ giữ báo mất kết nối.
  void _halt() {
    if (_leaving) return;
    _leaving = true;
    _stopNet();
    if (!_lost) _c.clearNotice();
  }

  void _leave() {
    _halt();
    Navigator.of(context).maybePop();
  }

  /// Mở hay đóng thẻ hỏi đầu hàng (nút trên HUD, nút quay lại của hệ thống); trận vẫn chạy.
  void _askSurrender(bool open) {
    if (!_live || _conceded || _confirming == open) return;
    setState(() => _confirming = open);
  }

  /// Xác nhận đầu hàng: máy này thua cả trận. Chủ phòng đặt kết quả ngay (thẻ kết quả hiện ở [_onResult]); khách gửi
  /// lời đầu hàng, chờ tin hết trận (rớt mạng thì thẻ mất kết nối như thường). Bấm liền chỉ tính một lần.
  void _surrender() {
    if (!_live || _conceded) return;
    setState(() {
      _conceded = true;
      _confirming = false;
    });
    _host?.surrender();
    _guest?.surrender();
  }

  @override
  // Material bọc ngoài: chữ và nút của thẻ cần nó.
  Widget build(BuildContext context) => PopScope(
    // nút quay lại của hệ thống: giữa trận thì hỏi đầu hàng (đang hỏi thì đóng thẻ hỏi); có kết quả hay mất kết nối
    // thì về sảnh như nút trên thẻ
    canPop: !_live,
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) {
        _halt();
      } else {
        _askSurrender(!_confirming);
      }
    },
    child: Material(
      color: Tone.paper,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // dải tai thỏ phía trên khung game: game tự vẽ, trời đêm liền mạch
          GameTopBand(_game),
          SafeArea(
            // chạm thô đi thẳng vào game: phản hồi tại chỗ, rồi lớp mạng
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) => _game.pointerDown(e.pointer, e.localPosition),
              onPointerMove: (e) => _game.pointerMove(e.pointer, e.localPosition),
              onPointerUp: (e) => _game.pointerUp(e.pointer),
              onPointerCancel: (e) => _game.pointerCancel(e.pointer),
              // mỗi trận (kể cả đấu lại) một game mới: khoá theo game để GameWidget gắn lại
              child: GameWidget(key: ObjectKey(_game), game: _game),
            ),
          ),
          // nút đầu hàng: chỗ nút tạm dừng của trận thường, góc theo tay cầm; nằm trên lớp chạm của game
          if (_live && !_conceded && !_confirming)
            SafeArea(
              child: HandLayer(
                progress: _p,
                pause: InkIconButton(
                  UiArt.iconSurrender,
                  key: const ValueKey('versus_surrender'),
                  label: S.surrender,
                  size: DuelGame.switchSize,
                  progress: _p,
                  onTap: () => _askSurrender(true),
                ),
              ),
            ),
          if (_live && _confirming)
            SurrenderCard(progress: _p, onConfirm: _surrender, onCancel: () => _askSurrender(false)),
          if (_lost)
            VersusLostCard(progress: _p, onLeave: _leave)
          else if (_result case final r?)
            VersusResultCard(
              result: r,
              me: _setup.me.name,
              them: _setup.them.name,
              myCrest: _setup.me.crest,
              theirCrest: _setup.them.crest,
              progress: _p,
              asking: _asking,
              notice: _notice,
              canRematch: !_linkGone,
              left: _left,
              onRematch: _rematch,
              onLeave: _leave,
            ),
        ],
      ),
    ),
  );
}

/// Lớp phủ thẻ trên khung trận: giấy mờ chặn chạm vào game, thẻ bám đáy màn (vừa tầm ngón cái, như thẻ kết trận),
/// tiêu đề trong hộp nhỏ phía trên thẻ, lề trong 38 (khung mực dày). Lớp giấy mờ là Material: thẻ đặt ở đâu chữ cũng
/// theo kiểu chữ của app, và nó chặn chạm.
/// [maxWidth], [fog]: bề ngang tối đa của thẻ, độ đậm lớp giấy mờ.
Widget _bottomCard({required Widget title, required Widget child, double maxWidth = 400, double fog = .55}) => Material(
  color: fade(Tone.paper, fog),
  child: SafeArea(
    child: Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: InkCard(
            padding: const EdgeInsets.fromLTRB(38, 36, 38, 36),
            title: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 290),
              child: FittedBox(fit: BoxFit.scaleDown, child: title),
            ),
            child: child,
          ),
        ),
      ),
    ),
  ),
);

/// Thẻ kết quả giao hữu (spec giao hữu, mục 2.7): tiêu đề ai thắng; gia huy hai bên hai cạnh tỉ số hiệp (mình trước,
/// mình bên trái như trên sân), người thắng có triện; dòng không thưởng; [nhà: về sảnh] [đấu lại]. Đang chờ trả lời lời
/// thách đấu lại ([asking]) hay kết nối đã đứt (![canRematch]) thì nút đấu lại tắt; [notice]: lời báo (bị từ chối, bận,
/// mất kết nối...). Bên thua đầu hàng ([VersusResult.surrendered]) thì dòng ghi ai đầu hàng dưới tỉ số; máy kia đã về
/// sảnh ([left]) thì dòng ghi họ đã rời.
class VersusResultCard extends StatelessWidget {
  const VersusResultCard(
      {super.key,
      required this.result,
      required this.me,
      required this.them,
      required this.progress,
      required this.onRematch,
      required this.onLeave,
      this.myCrest,
      this.theirCrest,
      this.asking = false,
      this.canRematch = true,
      this.left = false,
      this.notice});

  final VersusResult result;
  final String me, them;

  /// Gia huy hai bên (id gia huy người chơi); null thì không vẽ.
  final String? myCrest, theirCrest;
  final Progress progress;
  final VoidCallback onRematch, onLeave;
  final bool asking, canRematch, left;
  final Notice? notice;

  /// Dòng ghi ai đầu hàng (bên thua), null khi trận kết thường.
  String? get _surrenderNote => result.surrendered ? S.surrenderedBy(result.won ? them : me) : null;

  Widget _side(String? crest, bool winner) => SizedBox(
    width: 56,
    height: 56,
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        if (crest != null) Center(child: CrestImage(crest, side: 46)),
        if (winner) const Positioned(right: -10, top: -12, child: InkSeal(icon: UiArt.iconWon, size: 28)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: '${S.friendlyWin(result.won ? me : them)}. ${result.myScore} – ${result.theirScore}. '
        '${[?_surrenderNote, S.noRewards].join('. ')}',
    child: _bottomCard(
      title: InkCard.heading(S.friendlyWin(result.won ? me : them)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _side(myCrest, result.won),
              const SizedBox(width: 14),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('${result.myScore} – ${result.theirScore}',
                      key: const ValueKey('versus_score'),
                      style: const TextStyle(
                          fontFamily: 'Cormorant', fontSize: 38, fontWeight: FontWeight.w700, color: Palette.seal,
                          height: 1)),
                ),
              ),
              const SizedBox(width: 14),
              _side(theirCrest, !result.won),
            ],
          ),
          if (_surrenderNote case final s?) ...[
            const SizedBox(height: 10),
            Text(s,
                key: const ValueKey('versus_surrendered'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Tone.ink)),
          ],
          const SizedBox(height: 8),
          Text(S.noRewards, textAlign: TextAlign.center, style: TextStyle(fontSize: 14.5, color: Tone.muted)),
          if (left) ...[
            const SizedBox(height: 8),
            Text(S.playerLeft(them),
                key: const ValueKey('versus_left'),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: Palette.seal)),
          ],
          if (notice case final n?) ...[
            const SizedBox(height: 8),
            Text(noticeText(n),
                key: const ValueKey('versus_notice'),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: Palette.seal)),
          ],
          if (asking) ...[
            const SizedBox(height: 8),
            Text(S.waitingReply, textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: Tone.muted)),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              InkButton(
                key: const ValueKey('versus_leave'),
                label: S.backToLobby,
                icon: UiArt.iconHome,
                iconOnly: true,
                // khung nét đậm như nút đấu lại bên cạnh: khung nét khô mảnh thu nhỏ cỡ này trông nhoè
                width: 66,
                progress: progress,
                onTap: onLeave,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: InkButton(
                  key: const ValueKey('versus_rematch'),
                  label: S.rematch,
                  icon: UiArt.iconRematch,
                  iconScale: .55,
                  progress: progress,
                  onTap: asking || !canRematch ? null : onRematch,
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// Thẻ mất kết nối (spec giao hữu, mục 2.8): tiêu đề mất kết nối, icon dò người nhạt (không còn nghe máy kia), về sảnh;
/// không tính thắng thua.
class VersusLostCard extends StatelessWidget {
  const VersusLostCard({super.key, required this.progress, required this.onLeave});

  final Progress progress;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) => _bottomCard(
    title: InkCard.heading(S.connectionLost),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Center(child: UiArtImage(UiArt.iconNearby, width: 56, height: 56, opacity: .45)),
        const SizedBox(height: 18),
        InkButton(
          key: const ValueKey('versus_lost_leave'),
          label: S.backToLobby,
          icon: UiArt.iconHome,
          progress: progress,
          onTap: onLeave,
        ),
      ],
    ),
  );
}

/// Thẻ hỏi đầu hàng (nhỏ, bám đáy màn như thẻ kết quả, lớp giấy mờ nhạt): tiêu đề "Đầu hàng?" trong hộp nhỏ; [▶ đánh
/// tiếp] [tay buông kiếm: đầu hàng]. Trận không dừng trong lúc hỏi.
class SurrenderCard extends StatelessWidget {
  const SurrenderCard({super.key, required this.progress, required this.onConfirm, required this.onCancel});

  final Progress progress;
  final VoidCallback onConfirm, onCancel;

  @override
  Widget build(BuildContext context) => _bottomCard(
    maxWidth: 320,
    fog: .3,
    title: InkCard.heading(S.surrenderAsk),
    child: Row(
      children: [
        InkButton(
          key: const ValueKey('surrender_cancel'),
          label: S.fightOn,
          icon: UiArt.iconPlay,
          iconOnly: true,
          width: 66,
          progress: progress,
          onTap: onCancel,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: InkButton(
            key: const ValueKey('surrender_confirm'),
            label: S.surrender,
            icon: UiArt.iconSurrender,
            iconScale: .5,
            progress: progress,
            onTap: onConfirm,
          ),
        ),
      ],
    ),
  );
}
