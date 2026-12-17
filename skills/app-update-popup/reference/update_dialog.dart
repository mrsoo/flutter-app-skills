// ĐỔI: import Neon/AppLocalizations theo app; màu/font theo theme của app.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../ui/neon.dart';
import 'app_update.dart';

/// "Đã có `<App>` X": mục "Có gì mới" của App Store, rồi Để sau / Cập nhật. [onUpdate] chạy sau khi đóng hộp
/// (mở App Store).
Future<void> showUpdateDialog(
  BuildContext context, {
  required String installed,
  required StoreRelease release,
  required VoidCallback onUpdate,
}) async {
  final update = await showDialog<bool>(
    context: context,
    builder: (ctx) => UpdateDialog(installed: installed, release: release),
  );
  if (update == true) onUpdate();
}

class UpdateDialog extends StatelessWidget {
  const UpdateDialog({super.key, required this.installed, required this.release});

  final String installed;
  final StoreRelease release;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      backgroundColor: Neon.sheet,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: const BorderSide(color: Neon.line)),
      title: Text(l.updateTitle(release.version), style: Neon.font(18, weight: 600, color: Neon.mint)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: _FadeWhenMore(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l.updateIntro(installed), style: Neon.font(13, color: Neon.muted)),
              if (release.notes.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(release.notes, style: Neon.font(14, color: Neon.text).copyWith(height: 1.45)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l.updateLater, style: Neon.font(14, color: Neon.muted)),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(l.updateNow, style: Neon.font(14, weight: 600, color: Neon.bg)),
        ),
      ],
    );
  }
}

/// Cuộn được [child]; còn chữ bên dưới thì mép dưới mờ dần.
class _FadeWhenMore extends StatefulWidget {
  const _FadeWhenMore({required this.child});
  final Widget child;
  @override
  State<_FadeWhenMore> createState() => _FadeWhenMoreState();
}

class _FadeWhenMoreState extends State<_FadeWhenMore> {
  var _more = false;

  bool _onMetrics(ScrollMetrics m) {
    final more = m.extentAfter > 0.5;
    if (more != _more) setState(() => _more = more);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final scroll = NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _onMetrics(n.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => _onMetrics(n.metrics),
        child: SingleChildScrollView(child: widget.child),
      ),
    );
    // Cây luôn giống nhau để giữ vị trí cuộn khi đổi.
    return ShaderMask(
      shaderCallback: (r) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.white, Colors.white, _more ? Colors.transparent : Colors.white],
        stops: const [0, .88, 1],
      ).createShader(r),
      blendMode: BlendMode.dstIn,
      child: scroll,
    );
  }
}

/// Bọc màn chính: sau [delay] (màn mở app xong) hỏi Apple; có bản mới chưa báo thì hiện hộp một lần, chỉ khi đang
/// ở màn chính (không có màn nào mở chồng lên). Bận thì để lần mở sau.
class UpdateAnnouncer extends StatefulWidget {
  const UpdateAnnouncer({
    super.key,
    required this.service,
    required this.child,
    this.delay = const Duration(seconds: 3),
    this.openStore = openAppStorePage,
    this.busy,
  });

  final AppUpdateService? service;
  final Widget child;
  final Duration delay;
  final Future<void> Function() openStore;

  /// Đang phát nhạc/tập: không chen hộp vào.
  final bool Function()? busy;

  @override
  State<UpdateAnnouncer> createState() => _UpdateAnnouncerState();
}

class _UpdateAnnouncerState extends State<UpdateAnnouncer> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (widget.service != null) _timer = Timer(widget.delay, () => unawaited(_announce()));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _announce() async {
    final updates = widget.service;
    if (updates == null) return;
    try {
      await updates.start();
    } on Object {
      return;
    }
    final release = updates.available;
    final installed = updates.installed;
    if (!mounted || release == null || installed == null || !updates.shouldAnnounce) return;
    final nav = Navigator.maybeOf(context);
    if (nav == null || nav.canPop() || (widget.busy?.call() ?? false)) return;
    await showUpdateDialog(context, installed: installed, release: release, onUpdate: () => unawaited(widget.openStore()));
    // Đóng bằng nút nào hay chạm ra ngoài đều tính là đã báo.
    await updates.markShown();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
