import 'package:flutter/material.dart';

import 'tamga_ui_tokens.dart';

class TamgaPalette {
  const TamgaPalette(this.name, this.background, this.accent, {this.light = false});
  final String name;
  final Color background, accent;
  final bool light;
}

const tamgaPalettes = <TamgaPalette>[
  TamgaPalette('Tamga Signature', TamgaUiTokens.obsidianBg, TamgaUiTokens.tealBright),
  TamgaPalette('Obsidian', Color(0xFF08090C), Color(0xFFB4BCC8)),
  TamgaPalette('Arctic Blue', Color(0xFF102438), Color(0xFF38BDF8)),
  TamgaPalette('Emerald', Color(0xFF14251F), Color(0xFF6EE7B7)),
  TamgaPalette('Royal Night', Color(0xFF21182F), Color(0xFFC4B5FD)),
  TamgaPalette('Graphite Pro', Color(0xFF202124), Color(0xFFD1D5DB)),
  TamgaPalette('Copper', Color(0xFF29231C), Color(0xFFD6AD72)),
  TamgaPalette('Nordic Light', Color(0xFFE9EEF2), Color(0xFF2563EB), light: true),
  TamgaPalette('Ocean Depth', Color(0xFF102B2B), Color(0xFF5EEAD4)),
  TamgaPalette('Cinema Red', Color(0xFF230D12), Color(0xFFFF5364)),
];

final tamgaThemeIndex = ValueNotifier<int>(0);

ThemeData tamgaTheme(int index) {
  final p = tamgaPalettes[index.clamp(0, tamgaPalettes.length - 1).toInt()];
  final brightness = p.light ? Brightness.light : Brightness.dark;
  final primaryText = p.light ? const Color(0xFF0F172A) : TamgaUiTokens.textPrimary;
  final secondaryText = p.light ? const Color(0xFF475569) : TamgaUiTokens.textSecondary;
  final cardBg = p.light
      ? Color.alphaBlend(p.accent.withValues(alpha: .06), p.background)
      : (index == 0
          ? TamgaUiTokens.glassSurface
          : Color.alphaBlend(p.accent.withValues(alpha: .08), p.background));

  final scheme = ColorScheme.fromSeed(
    seedColor: p.accent,
    brightness: brightness,
    surface: p.background,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.background,
    focusColor: TamgaUiTokens.focusAmber.withValues(alpha: .22),
    visualDensity: VisualDensity.compact,
    textTheme: TextTheme(
      headlineMedium: TextStyle(color: primaryText, fontWeight: FontWeight.w800),
      titleLarge: TextStyle(color: primaryText, fontWeight: FontWeight.w800),
      titleMedium: TextStyle(color: primaryText, fontWeight: FontWeight.w700),
      bodyLarge: TextStyle(color: primaryText),
      bodyMedium: TextStyle(color: primaryText),
      bodySmall: TextStyle(color: secondaryText),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: p.accent,
      linearTrackColor: p.light ? Colors.black12 : Colors.white12,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: .4,
        color: primaryText,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(TamgaUiTokens.panelRadius),
        side: BorderSide(color: p.accent.withValues(alpha: .18)),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 48),
        side: BorderSide(color: p.accent.withValues(alpha: .4)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      selectedTileColor: p.accent.withValues(alpha: .18),
      iconColor: p.accent,
      titleTextStyle: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: primaryText,
      ),
      subtitleTextStyle: TextStyle(
        fontSize: 13,
        color: secondaryText,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
    ),
  );
}
