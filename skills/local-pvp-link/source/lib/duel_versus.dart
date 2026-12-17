part of 'duel_game.dart';

/// Trận giao hữu (spec giao hữu): mở hiệp, thao tác theo bên, phản hồi tại chỗ, chụp trạng thái, hộp thư sự kiện; phần
/// máy khách (bù nhìn) ở cuối tệp.
extension _VersusRules on DuelGame {
  bool get _guest => versus?.role == VersusRole.guest;

  /// Bên của người đấu: 0 trái, 1 phải.
  double _sideNo(Fighter f) => identical(f, _pl) ? 0 : 1;

  /// Tên trên HUD và băng rôn: trận thường là tên kiếm người chơi và tên đối thủ; giao hữu là tên nhân vật hai bên.
  String get _nameL => versus?.me.name ?? progress.bladeName(pl.sword);
  String get _nameR => versus?.them.name ?? lineup[round].name;

  /// Mở một hiệp giao hữu (chủ phòng và khách như nhau): hai người theo thẻ trang bị (máy này luôn bên trái, đai chàm;
  /// máy kia bên phải, đai đất), sàn và luật sân của vùng (kể cả đêm nếu vùng luôn đánh đêm), cầu theo hạt giống của
  /// chủ phòng (khách dựng cầu lật). Không AI, không đếm trận ngày đêm, không đụng tiến trình.
  void _startVersusRound() {
    final v = versus!;
    // chiêu đã luyện thành theo thẻ hai bên: bên phải phải có trước khi vào đánh, không thì không bao giờ ra được chiêu
    _mastered = v.me.mastered;
    if (_sides.length > 1) _sides[1].mastered = v.them.mastered;
    rivalMoves = const [];
    // thẻ gửi qua mạng không mang bộ đung đưa vạt áo: mỗi người dựng một bộ riêng như trận thường
    _pl = Fighter(
        isPlayer: true, x: -DuelGame.startX, dir: 1, stats: v.me.stats, sash: Palette.indigo, sword: v.me.sword,
        headVariant: v.me.head)
      ..gear = v.me.gear.copyWith(sway: BandSway());
    _en = Fighter(
        isPlayer: false, x: DuelGame.startX, dir: -1, stats: v.them.stats, sash: Palette.ochre, sword: v.them.sword,
        headVariant: v.them.head)
      ..gear = v.them.gear.copyWith(sway: BandSway());
    rule = regionRule;
    final boss = rule.half != null || rule.intact;
    _plan = BridgePlan(
        seed: v.seed * 31 + round,
        density: rule.gapDensity ?? (boss ? kArenaGaps : 1),
        minW: boss ? kArenaGapMin : BridgePlan.minWidth,
        maxW: boss ? kArenaGapMax : BridgePlan.maxWidth,
        mirror: _guest);
    night = _nightOverride ?? regionRule.alwaysNight;
    _openRound();
  }

  /// Hết một hiệp ở chủ phòng (sau dấu và nhịp chờ như thẻ kết trận): một bên đủ số hiệp thắng thì có kết quả, không
  /// thì sang hiệp kế.
  void _versusNext() {
    if (_guest || versusResult.value != null) return;
    final v = versus!;
    if (vsScore[0] >= v.toWin || vsScore[1] >= v.toWin) {
      versusResult.value = VersusResult(won: vsScore[0] > vsScore[1], myScore: vsScore[0], theirScore: vsScore[1]);
      return;
    }
    round++;
    _startVersusRound();
  }

  // ---------- thao tác ----------

  /// Chạm trên máy này (toạ độ game): phản hồi tại chỗ ngay, rồi quy về vòng kiếm giao cho lớp mạng ([onTouch]). Chưa
  /// vào đánh thì chạm mới không phản hồi (luật cũng bỏ qua), nhưng vẫn gửi để hai bộ đọc khớp nhau.
  void _touch(TouchKind k, int id, Offset p) {
    if (!inFight) return;
    if (on || k != TouchKind.down) _echoTouch(k, id, p);
    final n = k == TouchKind.down || k == TouchKind.move ? (p - ringCenter) / DuelGame.ringR : Offset.zero;
    onTouch?.call(RingTouch(k, id & 0xffff, n.dx, n.dy));
  }

  /// Nạp một thao tác đã quy về vòng kiếm vào bộ đọc của bên [s]; [flip]: thao tác theo màn đã lật của máy khách.
  void _applyTouch(_Side s, RingTouch t, {required bool flip}) {
    final p = ringCenter + Offset(flip ? -t.nx : t.nx, t.ny) * DuelGame.ringR;
    switch (t.kind) {
      case TouchKind.down:
        _sideDown(s, t.pointer, p);
      case TouchKind.move:
        _sideMove(s, t.pointer, p);
      case TouchKind.up:
        _sideUp(s, t.pointer);
      case TouchKind.cancel:
        _sideCancel(s, t.pointer);
    }
  }

  static MoveStep? _cutStepOf(RingDir d) => switch (d) {
    RingDir.up => MoveStep.cutHigh,
    RingDir.forward => MoveStep.cutMid,
    RingDir.down => MoveStep.cutLow,
    RingDir.back => null,
  };

  static MoveStep _comboStepOf(RingDir d) => switch (d) {
    RingDir.up => MoveStep.comboHigh,
    RingDir.forward => MoveStep.comboMid,
    RingDir.down => MoveStep.comboLow,
    RingDir.back => MoveStep.santo,
  };

  /// Phản hồi tại chỗ (không chạy luật) trên bộ ngón riêng [DuelGame._echo], cùng hình học với bộ đọc thao tác
  /// ([_readSwipe], [_trackBand], [_onDot], [_dragDot]): chạm lõi, trượt sang ô khác bung icon nút đỡ; vuốt quá ngưỡng
  /// thì vòng loé hướng chém, tiếng vút, icon nút chém; kéo chấm thì chấm chạy, rung khi qua ô; thả chấm trên một ô
  /// thì loé ô đó, icon nút combo. Phần còn khác luật là phần theo thân người (đang bận, vỡ thế, đang giữ đỡ): phản hồi
  /// coi như người rảnh tay.
  void _echoTouch(TouchKind k, int id, Offset p) {
    final e = _echo;
    switch (k) {
      case TouchKind.down:
        if (e.ptrFromDot && e.ptrId != id) return;
        e
          ..ptrId = id
          ..ptrStart = p
          ..ptrDone = false
          ..ptrFromDot = _onDot(e, p)
          ..dotVoid = false
          ..dotSector = null;
        e.ptrFromCore = !e.ptrFromDot && _inCore(p);
        if (e.ptrFromDot) {
          ring.dotTo(dotRest(_towards(e.me, e.foe)));
        } else if (e.ptrFromCore) {
          final h = _coreBand(p);
          _trackBand(e, h, p, keep: false);
          _burstStep(guardStep(h));
        }
      case TouchKind.move:
        if (e.ptrId != id || (e.ptrDone && !e.ptrFromDot)) return;
        if (e.ptrFromDot) return _dragDot(e, p);
        final sw = _readSwipe(e, p);
        if (sw.inCore) {
          ring.onRelease();
          final h = _coreBand(p);
          if (h != e.bandH) {
            final held = _trackBand(e, h, p, keep: true);
            _burstStep(guardStep(h), replace: !held);
          }
        } else if (sw.commit) {
          if (sw.slid && e.bandAdded) _dropBurst();
          if (sw.slid && !e.bandAdded) _burstStep(guardStep(e.heldBand), replace: true);
          e.ptrDone = true;
          final dir = DuelGame._dirOf(_actFor(e, sw.m));
          ring.onCommit(dir);
          sfx.play(Sfx.swing, volume: .35);
          if (_cutStepOf(dir) case final st?) _burstStep(st);
        } else if (sw.pull case final k?) {
          ring.onDrag(sw.m.direction, DuelGame._dirOf(_actFor(e, sw.m)), k);
        } else {
          ring.onRelease();
        }
      case TouchKind.up || TouchKind.cancel:
        if (e.ptrId != id) return;
        if (e.ptrFromDot) {
          ring.dotRelease();
          final sec = k == TouchKind.up ? e.dotSector : null;
          if (sec != null) {
            ring.onCommit(sec);
            _burstStep(_comboStepOf(sec));
          } else {
            ring.onRelease();
          }
        } else {
          ring.onRelease();
        }
        e
          ..ptrId = null
          ..ptrFromDot = false
          ..dotSector = null;
    }
  }

  // ---------- chụp trạng thái (chủ phòng) ----------

  /// Độ cao so với mặt cầu của tung độ thế giới [y] (âm là trên mặt cầu): mọi y gửi sang máy khách (ảnh chụp, sự
  /// kiện) đều theo mặt cầu, vì ground mỗi máy một khác theo tỉ lệ màn ([DuelGame.onGameResize]).
  double _up(double y) => y - ground;
  Offset _upPt(Offset o) => Offset(o.dx, o.dy - ground);

  /// Ảnh chụp một người: khung xương là đúng cái [DuelGame.jointsOf] vẽ (kể cả thân giật lúc trúng đòn, thở, bước),
  /// nên máy khách thấy cú trúng y như chủ phòng thấy. Mọi điểm theo mặt cầu ([_upPt]).
  FighterShot _shotOf(Fighter f) {
    final j = jointsOf(f), sb = f.swordBody, hb = f.hatBody, r = f.routine;
    return FighterShot(
      x: f.x, dir: f.dir, state: f.state.index, t: f.t, dur: f.dur, h: f.h, hp: f.hp, hpGhost: f.hpGhost,
      posture: f.posture, brokenUntil: f.brokenUntil, move: f.move?.index ?? -1,
      routine: r == null ? -1 : kMoves.indexWhere((m) => m.id == r), dead: f.dead, ringOut: f.ringOut,
      swordOut: f.swordOut, walking: f.walking, joints: [for (final o in j.pts) _upPt(o)],
      sword: sb == null ? null : [_upPt(sb.pts[0].o), _upPt(sb.pts[1].o)],
      hat: hb == null ? null : [_upPt(hb.pts[0].o), _upPt(hb.pts[1].o)],
      // Khí chủ phòng tính cho cả hai bên; máy khách chỉ vẽ
      qi: f.qi, qiShort: f.qiShort & 1,
    );
  }

  MatchShot _versusShot(int seq, double sentMs) {
    final by = _cer.by, faller = _faller;
    return MatchShot(
      seq: seq, sentMs: sentMs, gt: gt, phase: phase.index, phaseT: _phaseT, round: round, scoreL: vsScore[0],
      scoreR: vsScore[1], tilt: tilt, on: on, stampAt: _stampAt,
      ritual: by == null ? -1 : (identical(by, _pl) ? 0 : 1), ritualRun: _cer.rt, leftWon: _won,
      faller: faller == null ? -1 : (identical(faller, _pl) ? 0 : 1), l: _shotOf(pl), r: _shotOf(en), pingMs: pingMs,
    );
  }

  // ---------- hộp thư sự kiện (chủ phòng) ----------

  /// Gửi một sự kiện hiệu ứng sang máy khách (chỉ chủ phòng có [fxOut]); trong [_quiet] thì không gửi. Sự kiện có số
  /// không hữu hạn (NaN, vô cực) thì bỏ: mã hoá JSON sẽ ném lỗi và kết nối đóng, hai máy cùng báo mất kết nối.
  void _fx(FxKind k, List<double> n, [String s = '']) {
    final out = fxOut;
    if (out == null || _fxHush > 0) return;
    final e = FxEvent(k, gt, n, s);
    if (!e.finite) {
      debugPrint('DuelGame: fx ${k.name} dropped (non-finite number)');
      return;
    }
    out(e);
  }

  /// Chạy [f] mà không gửi sự kiện: phần máy khách tự chạy theo nhịp riêng (dấu kết trận, HUD bay vào, tên chiêu đóng
  /// xuống) hay phần bên trong một sự kiện gộp (chém vật dụng, cảnh tung chiêu).
  void _quiet(void Function() f) {
    _fxHush++;
    try {
      f();
    } finally {
      _fxHush--;
    }
  }

  /// Chữ có sẵn gửi bằng khoá `#...` ([_popTexts]; máy khách hiện theo ngôn ngữ của nó); chữ khác (tên kiếm, ×n) gửi
  /// nguyên.
  String _popKey(String text) {
    for (final MapEntry(:key, :value) in _popTexts.entries) {
      if (value() == text) return '#$key';
    }
    return text;
  }

  void _addPop(_Pop p) {
    _fx(FxKind.pop, [p.x, _up(p.y), p.color.toARGB32().toDouble(), p.size, p.dir], _popKey(p.text));
    _pops.add(p);
  }

  /// Gió bung ở mũi chân ([_KickWind]); [back] là mũi chân sau (số thứ ba của sự kiện, máy cũ bỏ qua thì gió ở chân
  /// trước).
  void _addKickWind(Fighter f, double born, {bool back = false}) {
    _fx(FxKind.kickWind, [_sideNo(f), born, if (back) 1]);
    _kickWinds.add(_KickWind(f, born, back: back));
  }

  void _setPassLine(double x, double y, double dir, double born, {bool up = false}) {
    _fx(FxKind.passLine, [x, _up(y), dir, born, up ? 1 : 0]);
    _passLine = _PassLine(x, y, dir, born, up: up);
  }

  void _setGust(double x, double dir, double born) {
    _fx(FxKind.gust, [x, dir, born]);
    _gust = _Gust(x, dir, born);
  }

  void _addDashSlice(double x, double y, double dir, double rot, double born) {
    _fx(FxKind.dashSlice, [x, _up(y), dir, rot, born]);
    _dashSlices.add(_DashSlice(x, y, dir, rot, born));
  }

  void _passHit() {
    _fx(FxKind.passHit, [gt]);
    _passLine?.hit = gt;
  }

  /// Sau mỗi bước vật lý của chủ phòng: vật dụng, đèn đá vừa bị chạm đổ thì gửi cú đổ (máy khách tự chạy vật lý vật
  /// dụng của nó).
  void _scanKnocks() {
    if (fxOut == null) return;
    for (final p in _props.values) {
      if (p.knocked && _knockSent.add(p)) _fx(FxKind.knock, [p.x, p.knockVx, p.knockFrom]);
    }
    for (final l in _lanterns.values) {
      if (l.broken && _knockSent.add(l)) _fx(FxKind.knock, [l.x, l.knockVx, l.knockFrom]);
    }
  }
}

/// Chữ bật lên có sẵn của trận, gửi sang máy khách bằng khoá: khoá → chữ theo ngôn ngữ đang chọn. Chủ phòng tra
/// ngược chữ ra khoá ([_VersusRules._popKey]), máy khách tra khoá ra chữ ([_PuppetRules._popText]).
final _popTexts = <String, String Function()>{
  'hit': () => S.popHit,
  'counter': () => S.popCounter,
  'knocked': () => S.popKnocked,
  'execute': () => S.popExecute,
  'parry': () => S.popParry,
  'block': () => S.popBlock,
  'miss': () => S.popMiss,
  'broken': () => S.popBroken,
  'ringOut': () => S.popRingOut,
  'overreach': () => S.popOverreach,
};

/// Máy khách trận giao hữu ("bù nhìn", spec giao hữu mục 3.2): không chạy luật trận, không chạy kịch bản nghi thức. Mỗi
/// khung lấy ảnh chụp nội suy, đặt hai người theo ảnh, phát lại sự kiện tới giờ; vật lý chỉ còn vật dụng, đèn đá của
/// cầu lật; camera, sương, mực, chữ bật lên, dấu kết trận, HUD chạy như trận thật. Ảnh chụp đã lật (bên trái là người ở
/// máy này); sự kiện theo toạ độ chủ phòng, lật khi phát. Mọi y nhận được tính theo mặt cầu: cộng [DuelGame.ground] của
/// máy này.
extension _PuppetRules on DuelGame {
  void _puppetFrame(double raw) {
    netMs += raw;
    _tickWeather(raw);
    var d = 0.0;
    final s = _shotBuf.sample(netMs);
    if (s != null) {
      // hiệp mới (hay ảnh đầu tiên): dựng người, cầu lật như chủ phòng; nghi thức thì chỉ theo ảnh chụp
      if (_pl == null || s.round != round) {
        round = s.round;
        _startVersusRound();
      }
      final g0 = gt;
      _applyShot(s);
      d = math.max(0.0, gt - g0);
      _releaseFx();
      _puppetTrails();
    }
    _tickTimers(raw);
    _tuneSound();
    // dấu kết trận, HUD bay vào: tiếng, rung theo thời gian pha của ảnh chụp như chủ phòng (chủ phòng không gửi)
    _tickStamp();
    if (phase == Phase.banner) _hudBeats(_phaseT);
    _updateParts(d, raw);
    if (inFight) {
      phys.advance(d);
      // tiếng vật rơi chạm sàn đã có trong sự kiện của chủ phòng
      phys.landings.clear();
      _tickBursts();
    }
    _updateCamera(raw);
    if (inFight) _streamBridge();
    onTick?.call();
  }

  /// Đặt trận theo ảnh chụp (đã lật): giờ trận, pha, tỉ số, độ trễ khứ hồi, người làm lễ, người rơi khe, hai người.
  void _applyShot(MatchShot s) {
    final ph = Phase.values[s.phase.clamp(0, Phase.values.length - 1)];
    if (ph == Phase.fight && phase != Phase.fight) _fightStart = s.gt;
    gt = s.gt;
    phase = ph;
    _phaseT = s.phaseT;
    on = s.on;
    tilt = s.tilt;
    vsScore
      ..[0] = s.scoreL
      ..[1] = s.scoreR;
    _stampAt = s.stampAt;
    _won = s.leftWon;
    pingFromShot(s);
    // câu nói lúc cúi chào tới bằng sự kiện ([FxKind.ritualLine]): cùng câu với chủ phòng
    final by = s.ritual < 0 ? null : (s.ritual == 0 ? pl : en);
    _cer
      ..by = by
      ..rt = s.ritualRun;
    _faller = s.faller < 0 ? null : (s.faller == 0 ? pl : en);
    _putFighter(pl, s.l);
    _putFighter(en, s.r);
  }

  void _putFighter(Fighter f, FighterShot s) {
    // thiếu khớp (gói hỏng): giữ người như khung trước
    if (s.joints.length < J.values.length) return;
    final deck = Offset(0, ground);
    List<Offset> onDeck(List<Offset> pts) => [for (final o in pts) o + deck];
    final joints = onDeck(s.joints), sword = s.sword, hat = s.hat;
    f
      ..x = s.x
      ..dir = s.dir < 0 ? -1 : 1
      ..state = s.state >= 0 && s.state < FState.values.length ? FState.values[s.state] : FState.idle
      ..t = s.t
      ..dur = s.dur
      ..h = s.h.clamp(0, 2)
      ..hp = s.hp
      ..hpGhost = s.hpGhost
      ..posture = s.posture
      ..brokenUntil = s.brokenUntil
      // chỉ số ngoài miền (gói đã qua [tryDecodeShot] thì không có) coi như không có combo, bộ múa
      ..move = s.move >= 0 && s.move < ComboKind.values.length ? ComboKind.values[s.move] : null
      ..routine = s.routine >= 0 && s.routine < kMoves.length ? kMoves[s.routine].id : null
      ..dead = s.dead
      ..ringOut = s.ringOut
      ..swordOut = s.swordOut
      ..walking = s.walking
      ..shown = Joints(joints, f.dir);
    // Khí theo chủ phòng (chủ phòng bản cũ không gửi: không vẽ hạt); bit thiếu Khí đổi thì vòng kiếm máy này loé xám
    // (chỉ khi là người ở máy này)
    f
      ..qiKnown = s.qi != null
      ..qi = s.qi ?? f.qi;
    if (s.qiShort != (f.qiShort & 1)) {
      f.qiShort = s.qiShort;
      if (identical(f, pl)) ring.qiShort();
    }
    // thân ragdoll, kiếm văng (cả kiếm tung lúc lễ), nón văng: thân giả (không vào vật lý) để camera và lớp vẽ đọc như
    // trận thật; kiếm đã tuột tay thì mũi kiếm của thân ngã không tính (như [makeRag])
    f
      ..rag = f.state == FState.rag
          ? _puppetBody(f.rag, BodyKind.rag, joints, skip: s.swordOut ? J.tip.index : -1)
          : null
      ..swordBody = sword == null ? null : _puppetBody(f.swordBody, BodyKind.sword, onDeck(sword))
      ..hatBody = hat == null ? null : _puppetBody(f.hatBody, BodyKind.hat, onDeck(hat));
  }

  Body _puppetBody(Body? old, BodyKind kind, List<Offset> pts, {int skip = -1}) {
    if (old != null && old.kind == kind && old.skip == skip && old.pts.length == pts.length) {
      for (var i = 0; i < pts.length; i++) {
        final q = old.pts[i];
        q
          ..px = q.x
          ..py = q.y
          ..x = pts[i].dx
          ..y = pts[i].dy;
      }
      return old;
    }
    return Body(kind, [for (final p in pts) VPoint(p.dx, p.dy, 3, 1)], const [], skip: skip);
  }

  /// Vệt mực của lễ kết trận (chủ phòng vẽ trong kịch bản lễ, không gửi), dựng lại từ ảnh chụp: kiếm tung đang xoay
  /// (nửa ngoài lưỡi, như [DuelCeremony._tossTick]) và lưỡi kiếm lúc hất vẩy mực.
  void _puppetTrails() {
    // lễ mở trận (bài khác bài 0): vệt của cả hai người theo mốc bài
    if (phase == Phase.banner) {
      if (_openR case final r?) {
        final t = _phaseT - _cer.openShift - DuelRites.openFrom;
        _ritePuppetTrail(pl, r, t);
        _ritePuppetTrail(en, r, t);
      }
      return;
    }
    final w = _cer.by, rt = _cer.rt;
    if (phase != Phase.ending || w == null || rt < 0) return;
    if (_closeR case final r?) return _ritePuppetTrail(w, r, rt);
    final u = (rt - DuelCeremony.tossAt) / DuelCeremony.tossMs, sb = w.swordBody;
    if (sb != null && u > .04 && u < .96) {
      final a = sb.pts[0].o, b = sb.pts[1].o, c = (a + b) / 2;
      w.trail.add(Trail(c, c + (b - c) * 2, gt));
    }
    if (rt > DuelCeremony.chiburiFrom && rt < DuelCeremony.chiburiTo) {
      final j = jointsOf(w);
      w.trail.add(Trail(j[J.fh], j[J.tip], gt));
    }
  }

  /// Phát các sự kiện đã tới giờ trận đang vẽ (sự kiện tới cùng lúc với ảnh chụp mới nhất, còn ảnh đang vẽ thì trễ).
  void _releaseFx() {
    var n = 0;
    while (n < _fxQueue.length && _fxQueue[n].gt <= gt) {
      _replay(_fxQueue[n++]);
    }
    if (n > 0) _fxQueue.removeRange(0, n);
  }

  static Future<void> Function() _hapticOf(int k) => switch (k) {
    0 => HapticFeedback.heavyImpact,
    1 => HapticFeedback.mediumImpact,
    2 => HapticFeedback.lightImpact,
    _ => HapticFeedback.selectionClick,
  };

  /// Chữ bật lên theo ngôn ngữ máy này (khoá `#...` trong [_popTexts]), chữ khác giữ nguyên.
  static String _popText(String s) => s.startsWith('#') ? _popTexts[s.substring(1)]?.call() ?? s : s;

  /// Phát lại một sự kiện của chủ phòng ở máy khách: x đảo dấu, hướng đảo, y cộng mặt cầu của máy này; bên 0 của chủ
  /// phòng là bên phải ở đây. Trống cổ vũ, rung, vòng loé chỉ khi sự kiện thuộc về người ở máy này (chủ phòng gửi cho
  /// cả hai bên, mỗi máy lấy phần của mình). Gói thiếu số hay số sai chỉ số thì bỏ.
  void _replay(FxEvent e) {
    final n = e.n;
    if (n.length < e.kind.arity) return;
    Fighter side(double s) => s == 0 ? en : pl;
    Offset at(int i) => Offset(-n[i], n[i + 1] + ground);
    int count(double v) => v.toInt().clamp(0, 40);
    switch (e.kind) {
      case FxKind.sound:
        final k = n[0].toInt();
        if (k >= 0 && k < Sfx.values.length) _sound(Sfx.values[k], at(1), volume: n[3]);
      case FxKind.inkHit:
        _inkHit(at(0), heavy: n[2] > 0, finish: n[3] > 0);
      case FxKind.splash:
        _splash(at(0), -n[2], count(n[3]));
      case FxKind.burst:
        _burst(at(0), count(n[2]), n[3] > 0);
      case FxKind.petals:
        _petals(at(0), count(n[2]), n[3]);
      case FxKind.sparks:
        _sparks(at(0), count(n[2]), n[3]);
      case FxKind.steam:
        _steam(-n[0]);
      case FxKind.dust:
        _dustX(-n[0], size: n[1], spread: n[2], drift: -n[3]);
      case FxKind.dustAt:
        _dustAt(-n[0], size: n[1], spread: n[2]);
      case FxKind.pop:
        // ép vào khung nhìn của máy này như [DuelGame._pop] (tên kiếm lúc kết liễu chừa lề rộng như [_bladePop])
        final m = (n[3] > 26 ? 150 : 50) / cam.scaleK, l = cam.viewL + m, r = math.max(l, cam.viewR - m);
        _pops.add(_Pop((-n[0]).clamp(l, r), n[1] + ground, _popText(e.s), Color(n[2].toInt()), size: n[3], dir: -n[4]));
      case FxKind.shake:
        _shakeBy(n[0]);
      case FxKind.punch:
        _punch(at(0), n[2]);
      case FxKind.finisher:
        _cineLeft = DuelGame.finisherMs;
        cam.focusAt = at(0);
      case FxKind.flash:
        _flashT = 0;
      case FxKind.moveBanner:
        if (moveById(e.s) case final m?) _moveBanner(m, by: side(n[0]));
      case FxKind.cutProps:
        _cutPropsNow(side(n[0]), n[1].toInt().clamp(0, 2));
      case FxKind.knock:
        _knockAt(-n[0], -n[1], -n[2]);
      case FxKind.kickWind:
        _kickWinds.add(_KickWind(side(n[0]), n[1], back: n.length > 2 && n[2] > 0));
      case FxKind.passLine:
        _passLine = _PassLine(-n[0], n[1] + ground, -n[2], n[3], up: n.length > 4 && n[4] > 0);
      case FxKind.passHit:
        _passLine?.hit = n[0];
      case FxKind.gust:
        _gust = _Gust(-n[0], -n[1], n[2]);
      case FxKind.dashSlice:
        // góc vệt không đảo: lớp vẽ lật theo hướng (scale(dir, 1)) rồi mới xoay
        _dashSlices.add(_DashSlice(-n[0], n[1] + ground, -n[2], n[3], n[4]));
      case FxKind.cheer:
        if (identical(side(n[0]), pl)) _cheer(n[1].toInt());
      case FxKind.buzz:
        if (identical(side(n[0]), pl)) _buzz(_hapticOf(n[1].toInt()));
      case FxKind.glow:
        if (identical(side(n[0]), pl)) _glowT = 0;
      case FxKind.landDust:
        _landDust(-n[0]);
      case FxKind.chiburi:
        _chiburi(at(0), -n[2]);
      case FxKind.riseSay:
        _sayRise(side(n[0]));
      case FxKind.ritualLine:
        _sayLayout(_ritualLineAt(side(n[0]), won: n[1] > 0, i: n[2].toInt()));
      case FxKind.strain:
        side(n[0])
          ..strainAt = gt
          ..strainN = n[1].toInt().clamp(0, 99);
    }
  }

  /// Vật dụng hay đèn đá ở hoành độ [x] (cầu lật của máy này) nhận cú đổ của chủ phòng.
  void _knockAt(double x, double vx, double from) {
    for (final p in _props.values) {
      if ((p.x - x).abs() < 2) return p.knock(vx, from);
    }
    for (final l in _lanterns.values) {
      if ((l.x - x).abs() < 2) return l.knock(vx, from);
    }
  }
}
