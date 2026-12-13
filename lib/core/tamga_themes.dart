import 'package:flutter/material.dart';
class TamgaPalette {
  const TamgaPalette(this.name, this.background, this.accent, {this.light = false});
  final String name;
  final Color background, accent;
  final bool light;
}
const tamgaPalettes = <TamgaPalette>[
  TamgaPalette('Midnight', Color(0xFF101820), Color(0xFF22D3EE)),
  TamgaPalette('Ocean Blue', Color(0xFF102438), Color(0xFF38BDF8)),
  TamgaPalette('Forest', Color(0xFF14251F), Color(0xFF6EE7B7)),
  TamgaPalette('Royal Purple', Color(0xFF21182F), Color(0xFFC4B5FD)),
  TamgaPalette('Graphite', Color(0xFF202124), Color(0xFFD1D5DB)),
  TamgaPalette('Bordeaux', Color(0xFF29191F), Color(0xFFFDA4AF)),
  TamgaPalette('Bronze', Color(0xFF29231C), Color(0xFFD6AD72)),
  TamgaPalette('Nordic', Color(0xFFE9EEF2), Color(0xFF2563EB), light: true),
  TamgaPalette('Deep Teal', Color(0xFF102B2B), Color(0xFF5EEAD4)),
  TamgaPalette('AMOLED Black', Color(0xFF000000), Color(0xFF60A5FA)),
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
  );
}
