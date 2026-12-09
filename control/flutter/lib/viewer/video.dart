/// 查看器里的视频：当前页才下载（存临时文件）、加载中 / 失败重试 / 播放器（播放暂停、进度条、时间）。
/// 播放用 video_player（iOS、安卓、macOS 原生；Windows、Linux 由 main.dart 注册 media_kit 实现）。
library;

import 'dart:async';
import 'dart:io';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../core/client.dart';
import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/format.dart';
import 'save.dart';

class VideoSlide extends StatefulWidget {
  final Attachment att;

  /// 是不是当前页（离开时暂停）
  final bool active;

  /// 播放器就绪：交给查看器（控制条、保存、分享用）
  final void Function(VideoPlayerController vc, File file)? onReady;

  /// 播放器释放（这一页移出查看器）
  final VoidCallback? onGone;

  const VideoSlide({super.key, required this.att, required this.active, this.onReady, this.onGone});

  @override
  State<VideoSlide> createState() => _VideoSlideState();
}

class _VideoSlideState extends State<VideoSlide> {
  VideoPlayerController? _vc;
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    if (widget.active) _load();
  }

  @override
  void didUpdateWidget(VideoSlide old) {
    super.didUpdateWidget(old);
    if (widget.active && _vc == null && !_loading && _error == null) _load();
    if (!widget.active && _vc != null && _vc!.value.isPlaying) _vc!.pause();
  }

  Future<void> _load() async {
    final app = Scope.read<AppState>(context);
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final f = await videoFile(app, widget.att);
      if (!mounted) return;
      final vc = VideoPlayerController.file(f);
      await vc.initialize();
      if (!mounted) {
        await vc.dispose();
        return;
      }
      vc.addListener(_tick);
      setState(() {
        _vc = vc;
        _loading = false;
      });
      widget.onReady?.call(vc, f);
      if (widget.active) unawaited(vc.play());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is LimonError ? e.message : '视频加载失败';
      });
    }
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    final vc = _vc;
    if (vc != null) {
      vc.removeListener(_tick);
      widget.onGone?.call();
      vc.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vc = _vc;
    if (vc != null && vc.value.isInitialized) return _player(vc);
    const white = TextStyle(color: Colors.white, fontSize: 14, decoration: TextDecoration.none);
    final Widget msg;
    if (_error != null) {
      msg = Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(LucideIcons.circleAlert, color: Colors.white70, size: 28),
        const SizedBox(height: 10),
        Text(_error!, style: white),
        const SizedBox(height: 12),
        _Chip(label: '重试', onTap: _load),
      ]);
    } else if (_loading) {
      msg = Column(mainAxisSize: MainAxisSize.min, children: [
        const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white)),
        const SizedBox(height: 12),
        Text('正在加载视频（${fmtSize(widget.att.size)}）', style: white),
      ]);
    } else {
      msg = Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(LucideIcons.video, color: Colors.white70, size: 30),
        const SizedBox(height: 10),
        Text(widget.att.name, style: white),
      ]);
    }
    return Center(child: msg);
  }

  Widget _player(VideoPlayerController vc) {
    final v = vc.value;
    return Stack(children: [
      Positioned.fill(child: Center(child: AspectRatio(aspectRatio: v.aspectRatio <= 0 ? 16 / 9 : v.aspectRatio, child: VideoPlayer(vc)))),
      if (!v.isPlaying)
        IgnorePointer(
          child: Center(
            child: Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.45), shape: BoxShape.circle),
              child: const Icon(LucideIcons.play, color: Colors.white, size: 28),
            ),
          ),
        ),
    ]);
  }
}

/// 视频播放控制条（查看器底部按钮栏上方）：播放暂停、当前时间、进度条、总时长
class VideoControls extends StatelessWidget {
  final VideoPlayerController vc;
  const VideoControls(this.vc, {super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: vc,
      builder: (context, v, _) {
        final total = v.duration.inMilliseconds;
        final pos = v.position.inMilliseconds.clamp(0, total == 0 ? 1 : total);
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(10)),
          child: Row(children: [
            _IconTap(icon: v.isPlaying ? LucideIcons.pause : LucideIcons.play, label: v.isPlaying ? '暂停' : '播放', onTap: () => v.isPlaying ? vc.pause() : vc.play()),
            Text(_fmt(v.position), style: _time),
            Expanded(
              child: SliderTheme(
                data: SliderThemeData(
                  trackHeight: 3,
                  activeTrackColor: Colors.white,
                  inactiveTrackColor: Colors.white24,
                  thumbColor: Colors.white,
                  overlayShape: SliderComponentShape.noOverlay,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                ),
                child: Slider(
                  value: pos.toDouble(),
                  max: (total == 0 ? 1 : total).toDouble(),
                  onChanged: (x) => vc.seekTo(Duration(milliseconds: x.round())),
                ),
              ),
            ),
            Text(_fmt(v.duration), style: _time.copyWith(color: Colors.white70)),
            const SizedBox(width: 6),
          ]),
        );
      },
    );
  }

  static const _time = TextStyle(color: Colors.white, fontSize: 12, fontFeatures: [FontFeature.tabularFigures()], decoration: TextDecoration.none);

  static String _fmt(Duration d) {
    final s = d.inSeconds;
    String two(int n) => n.toString().padLeft(2, '0');
    return s >= 3600 ? '${s ~/ 3600}:${two(s % 3600 ~/ 60)}:${two(s % 60)}' : '${two(s ~/ 60)}:${two(s % 60)}';
  }
}

class _IconTap extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _IconTap({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: MouseRegion(cursor: SystemMouseCursors.click, child: Padding(padding: const EdgeInsets.all(8), child: Icon(icon, size: 18, color: Colors.white))),
        ),
      );
}

class _Chip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _Chip({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(999)),
            child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 13, decoration: TextDecoration.none)),
          ),
        ),
      );
}
