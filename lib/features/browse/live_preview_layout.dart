import 'package:flutter/material.dart';

/// Keeps the channel list and preview visible on smaller TV viewports.
class LivePreviewLayout extends StatelessWidget {
  const LivePreviewLayout({
    super.key,
    required this.channels,
    required this.preview,
  });

  final Widget channels;
  final Widget preview;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 480 && constraints.maxHeight >= 150) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 6, child: channels),
              const VerticalDivider(width: 1),
              Expanded(flex: 4, child: preview),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 4, child: preview),
            const Divider(height: 1),
            Expanded(flex: 6, child: channels),
          ],
        );
      },
    );
  }
}
