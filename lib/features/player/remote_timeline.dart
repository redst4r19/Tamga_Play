import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/tamga_ui_tokens.dart';
import '../../core/util/playback_seek.dart';

/// Tam genişlikte, sıfır Material Slider artığı bırakan, TV kumandası ve
/// dokunmatik uyumlu zaman çizelgesi.
///
/// - Odaklandığında net kehribar çerçeve ve aktif zaman göstergesi sunar.
/// - Sol/Sağ: hedef konumu kaydırır; OK/Enter uygular; Geri iptal eder.
/// - Yukarı/Aşağı: odak akışını engellemez, alt buton satırına sorunsuz geçer.
/// - Dokunmatik/fare sürüklemesi doğrudan konuma atlar.
class RemoteTimeline extends StatefulWidget {
  const RemoteTimeline({
    super.key,
    required this.position,
    required this.duration,
    required this.scrub,
    required this.onScrubChanged,
    required this.onSeek,
    required this.onInteraction,
    this.onDragStart,
    this.onDragEnd,
    this.formatTime = _defaultFormat,
    this.focusNode,
    this.onFocusChanged,
  });

  final Duration position;
  final Duration duration;
  final TimelineScrub scrub;
  final VoidCallback onScrubChanged;
  final void Function(Duration) onSeek;
  final VoidCallback onInteraction;
  final VoidCallback? onDragStart;
  final VoidCallback? onDragEnd;
  final String Function(Duration) formatTime;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChanged;

  static String _defaultFormat(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  State<RemoteTimeline> createState() => _RemoteTimelineState();
}

class _RemoteTimelineState extends State<RemoteTimeline> {
  int _repeats = 0;
  bool _focused = false;
  double? _dragFraction;

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final repeating = e is KeyRepeatEvent;
    final left =
        k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaRewind;
    final right = k == LogicalKeyboardKey.arrowRight ||
        k == LogicalKeyboardKey.mediaFastForward;
    final scrub = widget.scrub;
    if (left || right) {
      if (widget.duration <= Duration.zero) return KeyEventResult.handled;
      if (!scrub.isActive) {
        scrub.begin(position: widget.position, duration: widget.duration);
      }
      _repeats = repeating ? _repeats + 1 : 0;
      scrub.adjust(left ? -1 : 1, repeatCount: _repeats);
      widget.onScrubChanged();
      widget.onInteraction();
      return KeyEventResult.handled;
    }
    final confirm = k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.numpadEnter;
    if (confirm && scrub.isActive) {
      if (!repeating) {
        final target = scrub.commit();
        widget.onScrubChanged();
        if (target != null) widget.onSeek(target);
        widget.onInteraction();
      }
      return KeyEventResult.handled;
    }
    final back =
        k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack;
    if (back && scrub.isActive) {
      if (!repeating) {
        scrub.cancel();
        widget.onScrubChanged();
        widget.onInteraction();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _seekFromLocalX(double dx, double width) {
    if (widget.duration <= Duration.zero || width <= 0) return;
    final frac = (dx / width).clamp(0.0, 1.0).toDouble();
    setState(() => _dragFraction = frac);
    widget.onInteraction();
    final targetMs = (widget.duration.inMilliseconds * frac).round();
    widget.onSeek(Duration(milliseconds: targetMs));
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final hasDuration = widget.duration > Duration.zero;
    final maxMs = hasDuration ? widget.duration.inMilliseconds : 1;
    final target = widget.scrub.target;
    final shown = _dragFraction != null && hasDuration
        ? Duration(milliseconds: (maxMs * _dragFraction!).round())
        : (target ?? widget.position);
    final fraction = hasDuration
        ? (shown.inMilliseconds / maxMs).clamp(0.0, 1.0).toDouble()
        : 0.0;
    final active = widget.scrub.isActive || _dragFraction != null;
    final highlighted = _focused || active;

    return Focus(
      focusNode: widget.focusNode,
      onKeyEvent: _onKey,
      onFocusChange: (f) {
        if (mounted) setState(() => _focused = f);
        widget.onFocusChanged?.call(f);
      },
      child: AnimatedContainer(
        duration: TamgaUiTokens.focusAnimation,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: highlighted
              ? TamgaUiTokens.focusAmber.withValues(alpha: .16)
              : Colors.white.withValues(alpha: .04),
          border: Border.all(
            color: highlighted
                ? TamgaUiTokens.focusAmber
                : accent.withValues(alpha: .22),
            width: highlighted ? 2.4 : 1.0,
          ),
          boxShadow: highlighted
              ? [
                  BoxShadow(
                    color: TamgaUiTokens.focusAmber.withValues(alpha: .30),
                    blurRadius: 10,
                  ),
                ]
              : null,
        ),
        child: Row(
          children: [
            Text(
              hasDuration ? widget.formatTime(shown) : 'Bilinmiyor',
              maxLines: 1,
              style: TextStyle(
                fontSize: 12,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: highlighted
                    ? TamgaUiTokens.focusAmber
                    : TamgaUiTokens.textPrimary,
                fontWeight: highlighted ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final trackWidth = math.max(1.0, constraints.maxWidth);
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: hasDuration
                        ? (d) {
                            widget.onDragStart?.call();
                            _seekFromLocalX(d.localPosition.dx, trackWidth);
                            widget.onDragEnd?.call();
                            if (mounted) setState(() => _dragFraction = null);
                          }
                        : null,
                    onHorizontalDragStart: hasDuration
                        ? (d) {
                            widget.onDragStart?.call();
                            _seekFromLocalX(d.localPosition.dx, trackWidth);
                          }
                        : null,
                    onHorizontalDragUpdate: hasDuration
                        ? (d) => _seekFromLocalX(d.localPosition.dx, trackWidth)
                        : null,
                    onHorizontalDragEnd: hasDuration
                        ? (_) {
                            widget.onDragEnd?.call();
                            if (mounted) setState(() => _dragFraction = null);
                          }
                        : null,
                    onHorizontalDragCancel: hasDuration
                        ? () {
                            widget.onDragEnd?.call();
                            if (mounted) setState(() => _dragFraction = null);
                          }
                        : null,
                    child: SizedBox(
                      key: const Key('remote-timeline-track'),
                      height: 24,
                      width: double.infinity,
                      child: CustomPaint(
                        painter: _TimelineTrackPainter(
                          fraction: fraction,
                          enabled: hasDuration,
                          highlighted: highlighted,
                          activeColor: active
                              ? TamgaUiTokens.focusAmber
                              : accent,
                          thumbColor: highlighted
                              ? TamgaUiTokens.focusAmber
                              : Colors.white,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 12),
            Text(
              hasDuration ? widget.formatTime(widget.duration) : 'Bilinmiyor',
              maxLines: 1,
              style: const TextStyle(
                fontSize: 12,
                fontFeatures: [FontFeature.tabularFigures()],
                color: TamgaUiTokens.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TimelineTrackPainter extends CustomPainter {
  const _TimelineTrackPainter({
    required this.fraction,
    required this.enabled,
    required this.highlighted,
    required this.activeColor,
    required this.thumbColor,
  });

  final double fraction;
  final bool enabled;
  final bool highlighted;
  final Color activeColor;
  final Color thumbColor;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final trackHeight = highlighted ? 6.0 : 4.5;
    final radius = Radius.circular(trackHeight / 2);

    // Arka plan izi
    final bgRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, cy - trackHeight / 2, size.width, trackHeight),
      radius,
    );
    canvas.drawRRect(
      bgRect,
      Paint()..color = Colors.white.withValues(alpha: enabled ? 0.22 : 0.12),
    );

    if (!enabled) return;

    final clamped = fraction.clamp(0.0, 1.0);
    final fillWidth = size.width * clamped;
    if (fillWidth > 0) {
      final fillRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(0, cy - trackHeight / 2, fillWidth, trackHeight),
        radius,
      );
      canvas.drawRRect(fillRect, Paint()..color = activeColor);
    }

    // Konum göstergesi (yalnızca süre biliniyorken çizilir — sıfır artık)
    final thumbRadius = highlighted ? 8.5 : 6.0;
    final cx = fillWidth
        .clamp(thumbRadius, math.max(thumbRadius, size.width - thumbRadius))
        .toDouble();
    if (highlighted) {
      canvas.drawCircle(
        Offset(cx, cy),
        thumbRadius + 4.5,
        Paint()..color = thumbColor.withValues(alpha: 0.28),
      );
    }
    canvas.drawCircle(Offset(cx, cy), thumbRadius, Paint()..color = thumbColor);
  }

  @override
  bool shouldRepaint(covariant _TimelineTrackPainter old) =>
      old.fraction != fraction ||
      old.enabled != enabled ||
      old.highlighted != highlighted ||
      old.activeColor != activeColor ||
      old.thumbColor != thumbColor;
}
