import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/tamga_ui_tokens.dart';
import '../../core/util/playback_seek.dart';

/// Seek bar whose keyboard/remote behaviour is adjust → OK apply → Back cancel.
/// Pointer drags still seek directly; arrow keys never seek on their own.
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

  static String _defaultFormat(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  State<RemoteTimeline> createState() => _RemoteTimelineState();
}

class _RemoteTimelineState extends State<RemoteTimeline> {
  int _repeats = 0;
  bool _focused = false;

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

  @override
  Widget build(BuildContext context) {
    final target = widget.scrub.target;
    final shown = target ?? widget.position;
    final maxMs =
        widget.duration.inMilliseconds <= 0 ? 1 : widget.duration.inMilliseconds;
    final active = widget.scrub.isActive;
    final highlighted = _focused || active;
    return Focus(
      onKeyEvent: _onKey,
      onFocusChange: (f) => setState(() => _focused = f),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: highlighted
              ? TamgaUiTokens.focusAmber.withValues(alpha: .10)
              : Colors.transparent,
          border: Border.all(
            color: highlighted ? TamgaUiTokens.focusAmber : Colors.transparent,
            width: 2.5,
          ),
          boxShadow: highlighted
              ? [
                  BoxShadow(
                    color: TamgaUiTokens.focusAmber.withValues(alpha: .32),
                    blurRadius: 10,
                  ),
                ]
              : null,
        ),
        child: Row(children: [
          const SizedBox(width: 8),
          Flexible(
            flex: 2,
            child: Text(
              widget.duration > Duration.zero
                  ? widget.formatTime(shown)
                  : 'Bilinmiyor',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: active ? TamgaUiTokens.focusAmber : TamgaUiTokens.textPrimary,
                fontWeight: active ? FontWeight.bold : FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            flex: 3,
            child: ExcludeFocus(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor:
                      active ? TamgaUiTokens.focusAmber : TamgaUiTokens.tealBright,
                  inactiveTrackColor: Colors.white24,
                  thumbColor: highlighted
                      ? TamgaUiTokens.focusAmber
                      : TamgaUiTokens.tealBright,
                  overlayColor: TamgaUiTokens.focusAmber.withValues(alpha: .22),
                  trackHeight: 4,
                ),
                child: Slider(
                  value: shown.inMilliseconds.clamp(0, maxMs).toDouble(),
                  max: maxMs.toDouble(),
                  onChanged: widget.duration > Duration.zero
                      ? (v) {
                          widget.onInteraction();
                          widget.onSeek(Duration(milliseconds: v.round()));
                        }
                      : null,
                  onChangeStart: (_) {
                    widget.onDragStart?.call();
                    widget.onInteraction();
                  },
                  onChangeEnd: (_) {
                    widget.onDragEnd?.call();
                    widget.onInteraction();
                  },
                ),
              ),
            ),
          ),
          Flexible(
            flex: 2,
            child: Text(
              widget.duration > Duration.zero
                  ? widget.formatTime(widget.duration)
                  : 'Bilinmiyor',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: TamgaUiTokens.textSecondary),
            ),
          ),
          const SizedBox(width: 8),
        ]),
      ),
    );
  }
}
