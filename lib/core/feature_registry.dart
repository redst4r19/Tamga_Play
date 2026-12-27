import 'tamga_themes.dart';

enum TamgaFeature {
  media3Playback,
  libmpvPlayback,
  livePreview,
  subtitleStyling,
  embeddedSubtitleSelection,
  cloudSync,
  streamRecording,
  familyProfiles,
  premiumThemes,
}

enum FeatureAvailability { available, notImplemented }

class FeatureRegistry {
  const FeatureRegistry._();

  static const bool paymentGatingEnabled = false;

  static const Map<TamgaFeature, FeatureAvailability> _availability = {
    TamgaFeature.media3Playback: FeatureAvailability.available,
    TamgaFeature.libmpvPlayback: FeatureAvailability.available,
    TamgaFeature.livePreview: FeatureAvailability.available,
    TamgaFeature.subtitleStyling: FeatureAvailability.available,
    TamgaFeature.embeddedSubtitleSelection: FeatureAvailability.available,
    TamgaFeature.cloudSync: FeatureAvailability.available,
    TamgaFeature.streamRecording: FeatureAvailability.notImplemented,
    TamgaFeature.familyProfiles: FeatureAvailability.available,
    TamgaFeature.premiumThemes: FeatureAvailability.available,
  };

  static FeatureAvailability availability(TamgaFeature feature) =>
      _availability[feature] ?? FeatureAvailability.notImplemented;

  /// Standart temalar her zaman açıktır.
  /// Özel koleksiyon temaları `paymentGatingEnabled == false` iken tüm
  /// kullanıcılara erken erişimle açıktır; ödeme kapısı etkinleştirildiğinde
  /// `hasPremiumEntitlement` kontrolü devreye girer.
  static bool isThemeUnlocked(
    TamgaPalette palette, {
    bool hasPremiumEntitlement = false,
    bool? paymentGatingOverride,
  }) {
    if (palette.tier == TamgaThemeTier.standard) return true;
    final gating = paymentGatingOverride ?? paymentGatingEnabled;
    if (!gating) return true;
    return hasPremiumEntitlement;
  }
}
