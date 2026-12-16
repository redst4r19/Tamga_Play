import 'package:flutter/material.dart';
class TamgaPalette {
  const TamgaPalette(this.name, this.background, this.accent, {this.light = false});
  final String name;
  final Color background, accent;
  final bool light;
}
const tamgaPalettes = <TamgaPalette>[
  TamgaPalette('Tamga Signature', Color(0xFF101820), Color(0xFF22D3EE)),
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
  return ThemeData(
    useMaterial3: true, brightness: brightness,
    colorScheme: ColorScheme.fromSeed(seedColor: p.accent, brightness: brightness,
      surface: p.background),
    scaffoldBackgroundColor: p.background,
    focusColor: p.accent.withValues(alpha: .28),
    visualDensity: VisualDensity.compact,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: .4,
        color: p.light ? const Color(0xFF0F172A) : Colors.white,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: Color.alphaBlend(
          p.accent.withValues(alpha: p.light ? .06 : .08), p.background),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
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
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      selectedTileColor: p.accent.withValues(alpha: .16),
      iconColor: p.accent,
      titleTextStyle: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: p.light ? const Color(0xFF0F172A) : Colors.white,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
    ),
  );
}
