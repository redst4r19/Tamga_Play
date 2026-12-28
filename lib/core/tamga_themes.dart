import 'package:flutter/material.dart';

import 'tamga_ui_tokens.dart';

enum TamgaThemeTier { standard, premium }

class TamgaPalette {
  const TamgaPalette(
    this.name,
    this.background,
    this.accent, {
    this.light = false,
    this.id = '',
    this.secondaryAccent,
    this.tier = TamgaThemeTier.standard,
    this.starCount = 0,
    this.emblemId,
    this.subtitle,
  });

  final String name;
  final Color background;
  final Color accent;
  final bool light;
  final String id;
  final Color? secondaryAccent;
  final TamgaThemeTier tier;
  final int starCount;
  final String? emblemId;
  final String? subtitle;

  Color get effectiveSecondary => secondaryAccent ?? accent;
  bool get isPremiumCollection => tier == TamgaThemeTier.premium;
  String? get emblemAssetPath =>
      emblemId == null || emblemId!.isEmpty ? null : 'assets/themes/$emblemId.png';
}

/// Standart temalar (0..9) geriye dönük uyumluluk için sabit tutulur.
/// Özel Koleksiyon temaları (10..19) şu an erken erişimle herkese açıktır;
/// ileride FeatureRegistry.paymentGatingEnabled == true olduğunda Premium'a bağlanır.
const tamgaPalettes = <TamgaPalette>[
  TamgaPalette(
    'Tamga Signature',
    TamgaUiTokens.obsidianBg,
    TamgaUiTokens.tealBright,
    id: 'tamga_signature',
  ),
  TamgaPalette('Obsidian', Color(0xFF08090C), Color(0xFFB4BCC8), id: 'obsidian'),
  TamgaPalette('Arctic Blue', Color(0xFF102438), Color(0xFF38BDF8), id: 'arctic_blue'),
  TamgaPalette('Emerald', Color(0xFF14251F), Color(0xFF6EE7B7), id: 'emerald'),
  TamgaPalette('Royal Night', Color(0xFF21182F), Color(0xFFC4B5FD), id: 'royal_night'),
  TamgaPalette('Graphite Pro', Color(0xFF202124), Color(0xFFD1D5DB), id: 'graphite_pro'),
  TamgaPalette('Copper', Color(0xFF29231C), Color(0xFFD6AD72), id: 'copper'),
  TamgaPalette(
    'Nordic Light',
    Color(0xFFE9EEF2),
    Color(0xFF2563EB),
    light: true,
    id: 'nordic_light',
  ),
  TamgaPalette('Ocean Depth', Color(0xFF102B2B), Color(0xFF5EEAD4), id: 'ocean_depth'),
  TamgaPalette('Cinema Red', Color(0xFF230D12), Color(0xFFFF5364), id: 'cinema_red'),

  // ── Özel Koleksiyon Temaları (Telifsiz Özgün Heraldik Seri) ──
  TamgaPalette(
    'Altın Aslan',
    Color(0xFF1A0A0D),
    Color(0xFFFACC15),
    id: 'altin_aslan',
    secondaryAccent: Color(0xFFDC2626),
    tier: TamgaThemeTier.premium,
    starCount: 5,
    emblemId: 'aslan',
    subtitle: 'Sarı • Kırmızı • 5 Yıldız',
  ),
  TamgaPalette(
    'Lacivert Kanarya',
    Color(0xFF09142B),
    Color(0xFFFACC15),
    id: 'lacivert_kanarya',
    secondaryAccent: Color(0xFF1D4ED8),
    tier: TamgaThemeTier.premium,
    starCount: 0,
    emblemId: 'kanarya',
    subtitle: 'Sarı • Lacivert',
  ),
  TamgaPalette(
    'Kara Kartal',
    Color(0xFF0A0A0C),
    Color(0xFFF8FAFC),
    id: 'kara_kartal',
    secondaryAccent: Color(0xFF94A3B8),
    tier: TamgaThemeTier.premium,
    starCount: 3,
    emblemId: 'kartal',
    subtitle: 'Siyah • Beyaz • 3 Yıldız',
  ),
  TamgaPalette(
    'Bordo Kaplan',
    Color(0xFF1D0A14),
    Color(0xFF38BDF8),
    id: 'bordo_kaplan',
    secondaryAccent: Color(0xFF9F1239),
    tier: TamgaThemeTier.premium,
    starCount: 1,
    emblemId: 'kaplan',
    subtitle: 'Bordo • Mavi • 1 Yıldız',
  ),
  TamgaPalette(
    'Ege Ankası',
    Color(0xFF1C0C0A),
    Color(0xFFF59E0B),
    id: 'ege_ankasi',
    secondaryAccent: Color(0xFFDC2626),
    tier: TamgaThemeTier.premium,
    starCount: 0,
    emblemId: 'anka_kusu_izmir',
    subtitle: 'Sarı • Kırmızı • İzmir Esintisi',
  ),
  TamgaPalette(
    'Zümrüt Timsah',
    Color(0xFF071C14),
    Color(0xFF10B981),
    id: 'zumrut_timsah',
    secondaryAccent: Color(0xFFF8FAFC),
    tier: TamgaThemeTier.premium,
    starCount: 0,
    emblemId: 'timsah',
    subtitle: 'Yeşil • Beyaz',
  ),
  TamgaPalette(
    'Çift Başlı Kartal',
    Color(0xFF160B0E),
    Color(0xFF22C55E),
    id: 'cift_basli_kartal',
    secondaryAccent: Color(0xFFDC2626),
    tier: TamgaThemeTier.premium,
    starCount: 0,
    emblemId: 'cift_basli_kartal',
    subtitle: 'Kırmızı • Yeşil',
  ),
  TamgaPalette(
    'Derin Köpekbalığı',
    Color(0xFF07120E),
    Color(0xFF22C55E),
    id: 'derin_kopekbaligi',
    secondaryAccent: Color(0xFF1E293B),
    tier: TamgaThemeTier.premium,
    starCount: 0,
    emblemId: 'kopekbaligi',
    subtitle: 'Yeşil • Siyah',
  ),
  TamgaPalette(
    'Şahlanan Küheylan',
    Color(0xFF1C090C),
    Color(0xFFEF4444),
    id: 'sahlanan_kuheylan',
    secondaryAccent: Color(0xFFF8FAFC),
    tier: TamgaThemeTier.premium,
    starCount: 0,
    emblemId: 'sahlanan_at',
    subtitle: 'Kırmızı • Beyaz',
  ),
  TamgaPalette(
    'Sarı Mavi Sırtlan',
    Color(0xFF0B1628),
    Color(0xFFFACC15),
    id: 'sari_mavi_sirtlan',
    secondaryAccent: Color(0xFF3B82F6),
    tier: TamgaThemeTier.premium,
    starCount: 0,
    emblemId: 'benekli_sirtlan',
    subtitle: 'Sarı • Mavi',
  ),
];

final tamgaThemeIndex = ValueNotifier<int>(0);

TamgaPalette currentTamgaPalette() =>
    tamgaPalettes[tamgaThemeIndex.value.clamp(0, tamgaPalettes.length - 1).toInt()];

ThemeData tamgaTheme(int index) {
  final clamped = index.clamp(0, tamgaPalettes.length - 1).toInt();
  final p = tamgaPalettes[clamped];
  final brightness = p.light ? Brightness.light : Brightness.dark;
  final primaryText = p.light ? const Color(0xFF0F172A) : TamgaUiTokens.textPrimary;
  final secondaryText = p.light ? const Color(0xFF475569) : const Color(0xFFCBD5E1);
  final cardBg = p.light
      ? Color.alphaBlend(p.accent.withValues(alpha: .12), p.background)
      : (clamped == 0
          ? TamgaUiTokens.glassSurface
          : Color.alphaBlend(
              p.effectiveSecondary.withValues(alpha: p.isPremiumCollection ? .20 : .08),
              Color.alphaBlend(
                p.accent.withValues(alpha: p.isPremiumCollection ? .16 : .14),
                p.background,
              ),
            ));

  final dialogBg = p.light
      ? Colors.white
      : Color.alphaBlend(
          p.effectiveSecondary.withValues(alpha: p.isPremiumCollection ? .16 : .06),
          Color.alphaBlend(p.accent.withValues(alpha: .10), p.background),
        );

  final baseScheme = ColorScheme.fromSeed(
    seedColor: p.accent,
    brightness: brightness,
    surface: p.background,
  );
  final scheme = baseScheme.copyWith(
    primary: p.accent,
    secondary: p.effectiveSecondary,
    surfaceContainerHigh: cardBg,
  );

  final amberFocusSide = WidgetStateProperty.resolveWith<BorderSide?>((states) {
    if (states.contains(WidgetState.focused)) {
      return const BorderSide(color: TamgaUiTokens.focusAmber, width: 2.8);
    }
    return BorderSide(color: p.accent.withValues(alpha: .45), width: 1.2);
  });

  final amberFocusOverlay = WidgetStateProperty.resolveWith<Color?>((states) {
    if (states.contains(WidgetState.focused)) {
      return TamgaUiTokens.focusAmber.withValues(alpha: .28);
    }
    if (states.contains(WidgetState.hovered)) {
      return p.accent.withValues(alpha: .14);
    }
    return null;
  });

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.background,
    focusColor: TamgaUiTokens.focusAmber.withValues(alpha: .36),
    hoverColor: p.accent.withValues(alpha: .16),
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
    dialogTheme: DialogThemeData(
      backgroundColor: dialogBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: p.accent.withValues(alpha: p.isPremiumCollection ? .55 : .36),
          width: p.isPremiumCollection ? 1.6 : 1.2,
        ),
      ),
      titleTextStyle: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w800,
        color: primaryText,
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected) ? p.accent : null),
      trackColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? p.effectiveSecondary.withValues(alpha: .55)
              : null),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: p.isPremiumCollection
          ? Color.alphaBlend(p.effectiveSecondary.withValues(alpha: .18), p.background)
              .withValues(alpha: .72)
          : Colors.transparent,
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
        side: BorderSide(
          color: p.accent.withValues(alpha: p.isPremiumCollection ? .42 : .26),
          width: p.isPremiumCollection ? 1.3 : 1.0,
        ),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.focused) ? TamgaUiTokens.focusAmber : primaryText),
        backgroundColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.focused)
                ? TamgaUiTokens.focusAmber.withValues(alpha: .26)
                : Colors.transparent),
        side: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.focused)
                ? const BorderSide(color: TamgaUiTokens.focusAmber, width: 2.4)
                : BorderSide.none),
        shape: WidgetStateProperty.all(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        overlayColor: amberFocusOverlay,
        backgroundColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.focused)
                ? TamgaUiTokens.focusAmber.withValues(alpha: .22)
                : Colors.transparent),
        side: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.focused)
                ? const BorderSide(color: TamgaUiTokens.focusAmber, width: 2.4)
                : BorderSide.none),
        shape: WidgetStateProperty.all(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStateProperty.all(const Size(0, 48)),
        overlayColor: amberFocusOverlay,
        side: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.focused)
                ? const BorderSide(color: TamgaUiTokens.focusAmber, width: 2.8)
                : BorderSide.none),
        shape: WidgetStateProperty.all(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStateProperty.all(const Size(0, 48)),
        overlayColor: amberFocusOverlay,
        backgroundColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.focused)
                ? TamgaUiTokens.focusAmber.withValues(alpha: .22)
                : Colors.transparent),
        side: amberFocusSide,
        shape: WidgetStateProperty.all(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      selectedTileColor: p.accent.withValues(alpha: .22),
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
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: TamgaUiTokens.focusAmber, width: 2.4),
      ),
    ),
  );
}
