import 'package:flutter/material.dart';

abstract final class TamgaUiTokens {
  static const cardRadius = 12.0;
  static const panelRadius = 14.0;
  static const gridSpacing = 12.0;
  static const focusBorderWidth = 2.8;
  static const focusAnimation = Duration(milliseconds: 100);
  static const focusScroll = Duration(milliseconds: 120);

  // Tamga Obsidian Teal + Kehribar Altın TV tasarım sistemi
  static const obsidianBg = Color(0xFF0B0F17);
  static const obsidianGlow = Color(0xFF0D252E);
  static const glassSurface = Color(0xD9111C26); // %85 opaklık
  static const glassSurfaceStrong = Color(0xE0111C26); // %88 opaklık
  static const tealPrimary = Color(0xFF14B8A6);
  static const tealBright = Color(0xFF22D3EE);
  static const focusAmber = Color(0xFFF59E0B);
  static const liveRed = Color(0xFFEF4444);
  static const textPrimary = Color(0xFFF8FAFC);
  static const textSecondary = Color(0xFF94A3B8);

  static BoxDecoration glassPanel({
    double radius = panelRadius,
    bool focused = false,
    Color? surfaceColor,
  }) =>
      BoxDecoration(
        color: surfaceColor ?? glassSurface,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: focused ? focusAmber : tealBright.withValues(alpha: .18),
          width: focused ? focusBorderWidth : 1,
        ),
        boxShadow: focused
            ? [
                BoxShadow(
                  color: focusAmber.withValues(alpha: .35),
                  blurRadius: 14,
                  spreadRadius: 1,
                ),
              ]
            : null,
      );
}
