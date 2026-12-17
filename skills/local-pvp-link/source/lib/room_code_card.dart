// lib/app/screens/room_code_card.dart
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../net/transport.dart';
import '../palette.dart';
import '../progress.dart';
import '../strings.dart';
import '../ui_kit.dart';

/// Nút mã phòng (spec Wi-Fi bị chặn dò tìm): khung tròn nét bút như nút "?", trong là lưới 3×3 chấm mực (bàn phím số).
class RoomCodeButton extends StatelessWidget {
  const RoomCodeButton({super.key, required this.onTap, required this.progress, this.size = 40});

  final VoidCallback? onTap;
  final Progress progress;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: S.roomCodeTip,
    excludeSemantics: true,
    child: InkPressable(
      onTap: onTap,
      progress: progress,
      tip: S.roomCodeTip,
      pressScale: .9,
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(painter: const RoundFramePainter(), foregroundPainter: _KeypadGlyph(Tone.ink)),
      ),
    ),
  );
}

/// Lưới 3×3 chấm mực giữa nút: chấm hơi lệch cỡ như nét chấm bút lông.
class _KeypadGlyph extends CustomPainter {
  _KeypadGlyph(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide, step = s * .17, c = size.center(Offset.zero);
    final paint = Paint()..color = color;
    for (var r = -1; r <= 1; r++) {
      for (var k = -1; k <= 1; k++) {
        final wobble = 1 + .12 * math.sin((r * 3 + k) * 1.7);
        canvas.drawCircle(c + Offset(k * step, r * step), s * .045 * wobble, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_KeypadGlyph old) => old.color != color;
}

/// Thẻ mã phòng: mã của máy này (người kia nhập), năm ô mã người kia, bàn phím số nét mực. Nhập đủ năm số rồi chạm
/// triện thì hỏi máy đó ([RoomCodes.joinCode]); trả lời thì đóng thẻ (true), người đó hiện trên võ đài; không thì báo
/// son dưới ô mã.
class RoomCodeCard extends StatefulWidget {
  const RoomCodeCard({super.key, required this.codes, required this.progress});

  final RoomCodes codes;
  final Progress progress;

  static Future<bool?> show(BuildContext context, {required RoomCodes codes, required Progress progress}) =>
      showGeneralDialog<bool>(
        context: context,
        barrierDismissible: true,
        barrierLabel: S.roomCodeTip,
        barrierColor: fade(Palette.ink, .35),
        transitionBuilder: lookDialogTransition,
        pageBuilder: (context, _, _) => RoomCodeCard(codes: codes, progress: progress),
      );

  @override
  State<RoomCodeCard> createState() => _RoomCodeCardState();
}

class _RoomCodeCardState extends State<RoomCodeCard> with SingleTickerProviderStateMixin {
  static const _len = 5, _key = 54.0, _gap = 14.0;

  String _typed = '';
  bool _asking = false, _missed = false;
  late final _spin = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  void _digit(int d) {
    if (_asking || _typed.length >= _len) return;
    setState(() {
      _typed += '$d';
      _missed = false;
    });
  }

  void _delete() {
    if (_asking || _typed.isEmpty) return;
    setState(() {
      _typed = _typed.substring(0, _typed.length - 1);
      _missed = false;
    });
  }

  Future<void> _join() async {
    if (_asking || _typed.length < _len) return;
    setState(() => _asking = true);
    unawaited(_spin.repeat());
    final ok = await widget.codes.joinCode(_typed);
    if (!mounted) return;
    _spin.stop();
    if (ok) return Navigator.of(context).pop(true);
    setState(() {
      _asking = false;
      _missed = true;
    });
  }

  TextStyle get _label => TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: fade(Tone.ink, .75));

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Material(
          type: MaterialType.transparency,
          child: InkCard(
            padding: const EdgeInsets.fromLTRB(38, 36, 38, 34),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(S.roomCodeTitle, textAlign: TextAlign.center, style: _label),
                  const SizedBox(height: 4),
                  ValueListenableBuilder<String?>(
                    valueListenable: widget.codes.roomCode,
                    builder: (_, code, _) => FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(code ?? '–––––',
                          key: const ValueKey('room_code_mine'),
                          style: TextStyle(
                              fontFamily: 'Cormorant', fontSize: 44, fontWeight: FontWeight.w700, letterSpacing: 6,
                              color: Tone.ink, height: 1.1)),
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(S.roomCodeEnter, textAlign: TextAlign.center, style: _label),
                  const SizedBox(height: 8),
                  _slots(),
                  SizedBox(
                    height: 44,
                    child: Center(
                      child: _missed
                          ? Text(S.codeNotFound,
                              key: const ValueKey('room_code_error'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  fontSize: 14, height: 1.25, fontWeight: FontWeight.w700, color: Palette.seal))
                          : null,
                    ),
                  ),
                  _pad(),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// Năm ô số người kia đang nhập: số đã gõ đậm, ô trống là gạch mực mờ.
  Widget _slots() => Row(
    key: const ValueKey('room_code_entry'),
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var i = 0; i < _len; i++)
        Container(
          width: 34,
          margin: const EdgeInsets.symmetric(horizontal: 4),
          padding: const EdgeInsets.only(bottom: 2),
          decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: fade(Tone.ink, i < _typed.length ? .8 : .3), width: 2))),
          child: Text(i < _typed.length ? _typed[i] : '',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontFamily: 'Cormorant', fontSize: 30, fontWeight: FontWeight.w700, color: Tone.ink, height: 1.15)),
        ),
    ],
  );

  /// Bàn phím: 1–9, xoá, 0, triện nối (đang hỏi thì vòng ensō quay thay triện).
  Widget _pad() {
    Widget digit(int d) => Semantics(
      button: true,
      label: '$d',
      excludeSemantics: true,
      child: InkPressable(
        key: ValueKey('room_key_$d'),
        onTap: () => _digit(d),
        progress: widget.progress,
        pressScale: .9,
        child: SizedBox.square(
          dimension: _key,
          child: CustomPaint(
            painter: const RoundFramePainter(),
            child: Center(
              child: Text('$d',
                  style: TextStyle(
                      fontFamily: 'Cormorant', fontSize: 26, fontWeight: FontWeight.w700, color: Tone.ink, height: 1)),
            ),
          ),
        ),
      ),
    );
    final ready = _typed.length == _len;
    final ok = _asking
        ? SizedBox.square(
            dimension: _key,
            child: RotationTransition(turns: _spin, child: const UiArtImage(UiArt.btnRound)),
          )
        : Opacity(
            opacity: ready ? 1 : .35,
            child: InkIconButton(UiArt.iconTick,
                key: const ValueKey('room_key_ok'),
                label: S.joinCode,
                size: _key,
                progress: widget.progress,
                onTap: ready ? _join : null),
          );
    Widget row(List<Widget> keys) => Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [for (var i = 0; i < keys.length; i++) ...[if (i > 0) const SizedBox(width: _gap), keys[i]]],
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var r = 0; r < 3; r++) row([for (var k = 1; k <= 3; k++) digit(r * 3 + k)]),
        row([
          InkIconButton(UiArt.iconBack,
              key: const ValueKey('room_key_del'),
              label: S.deleteDigit,
              size: _key,
              progress: widget.progress,
              onTap: _delete),
          digit(0),
          ok,
        ]),
      ],
    );
  }
}
