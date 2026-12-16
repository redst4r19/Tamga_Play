import 'package:flutter/material.dart';

import '../../core/models.dart';

/// Border = hard black offsets on all sides; shadow = soft drop shadow.
List<Shadow>? subtitleShadows(SubStyle style) {
  final list = <Shadow>[
    if (style.outline)
      for (final o in const [
        Offset(-1.5, -1.5),
        Offset(1.5, -1.5),
        Offset(-1.5, 1.5),
        Offset(1.5, 1.5),
      ])
        Shadow(color: Colors.black, offset: o),
    if (style.shadow)
      const Shadow(color: Colors.black87, blurRadius: 4, offset: Offset(2, 2)),
  ];
  return list.isEmpty ? null : list;
}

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
    final shadows = subtitleShadows(style);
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
