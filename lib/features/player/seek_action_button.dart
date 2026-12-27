import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

class SeekActionButton extends StatelessWidget {
  const SeekActionButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.duration,
    required this.onPressed,
    this.controller,
    this.canSeek,
  });

  final IconData icon;
  final String tooltip;
  final Duration duration;
  final VoidCallback onPressed;
  final ValueListenable<VideoPlayerValue>? controller;
  final bool? canSeek;

  @override
  Widget build(BuildContext context) {
    Widget button(Duration currentDuration) => IconButton(
          tooltip: tooltip,
          icon: Icon(icon),
          onPressed: (canSeek ?? currentDuration > Duration.zero)
              ? onPressed
              : null,
        );
    final player = controller;
    if (player == null) return button(duration);
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: player,
      builder: (context, value, _) => button(value.duration),
    );
  }
}
