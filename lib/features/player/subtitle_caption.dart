import 'package:flutter/material.dart';

import '../../core/models.dart';

class SubtitleCaption extends StatelessWidget {
  const SubtitleCaption({super.key, required this.text, required this.style});

  final String text;
  final SubStyle style;

  @override
  Widget build(BuildContext context) {
    final bottom = switch (style.position) {
      0 => 20.0,
      1 => 72.0,
      _ => 124.0,
    };
    final shadows = style.outline
        ? const [
            Shadow(color: Colors.black, blurRadius: 4, offset: Offset(1, 1)),
            Shadow(color: Colors.black, blurRadius: 4, offset: Offset(-1, -1)),
          ]
        : null;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(24, 0, 24, bottom),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: style.box
                ? Colors.black.withValues(alpha: style.backgroundOpacity)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Color(style.color),
                fontSize: style.size,
                shadows: shadows,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
