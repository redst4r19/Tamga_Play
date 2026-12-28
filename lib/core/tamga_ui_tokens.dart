import 'package:flutter/material.dart';

import 'tamga_themes.dart';

abstract final class TamgaUiTokens {
  static const cardRadius = 12.0;
  static const panelRadius = 14.0;
  static const gridSpacing = 12.0;
  static const focusBorderWidth = 2.8;
  static const focusAnimation = Duration(milliseconds: 100);
  static const focusScroll = Duration(milliseconds: 120);

  // Tamga Obsidian Teal + Kehribar Altın temel tasarım sabitleri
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

  /// Aktif temanın karakterini yansıtan cam panel yüzey rengi.
  static Color glassSurfaceFor(BuildContext context, {bool strong = false}) {
    final palette = currentTamgaPalette();
    if (palette.light) {
      return Color.alphaBlend(
        palette.accent.withValues(alpha: strong ? .14 : .08),
        palette.background,
      ).withValues(alpha: strong ? 0.94 : 0.88);
    }
    final blended = Color.alphaBlend(
      palette.effectiveSecondary.withValues(alpha: palette.isPremiumCollection ? .20 : .10),
      Color.alphaBlend(
        palette.accent.withValues(alpha: palette.isPremiumCollection ? .14 : .08),
        palette.background,
      ),
    );
    return blended.withValues(alpha: strong ? 0.92 : 0.84);
  }

  /// Aktif temanın birincil vurgu rengini döndürür.
  static Color accentFor(BuildContext context) =>
      Theme.of(context).colorScheme.primary;

  static BoxDecoration glassPanel({
    BuildContext? context,
    double radius = panelRadius,
    bool focused = false,
    Color? surfaceColor,
  }) {
    final palette = currentTamgaPalette();
    final accent = context != null ? Theme.of(context).colorScheme.primary : palette.accent;
    final secondary = palette.effectiveSecondary;
    final bg = surfaceColor ??
        (context != null
            ? glassSurfaceFor(context)
            : Color.alphaBlend(
                secondary.withValues(alpha: palette.isPremiumCollection ? .18 : .08),
                palette.background,
              ).withValues(alpha: 0.86));
    return BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: focused
            ? focusAmber
            : accent.withValues(alpha: palette.isPremiumCollection ? .42 : .24),
        width: focused ? focusBorderWidth : (palette.isPremiumCollection ? 1.3 : 1),
      ),
      boxShadow: focused
          ? [
              BoxShadow(
                color: focusAmber.withValues(alpha: .38),
                blurRadius: 14,
                spreadRadius: 1,
              ),
            ]
          : (palette.isPremiumCollection
              ? [
                  BoxShadow(
                    color: secondary.withValues(alpha: .16),
                    blurRadius: 12,
                  ),
                ]
              : null),
    );
  }
}
