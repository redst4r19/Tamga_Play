enum TamgaFeature {
  media3Playback,
  libmpvPlayback,
  livePreview,
  subtitleStyling,
  embeddedSubtitleSelection,
  cloudSync,
  streamRecording,
  familyProfiles,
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
    TamgaFeature.cloudSync: FeatureAvailability.notImplemented,
    TamgaFeature.streamRecording: FeatureAvailability.notImplemented,
    TamgaFeature.familyProfiles: FeatureAvailability.notImplemented,
  };

  static FeatureAvailability availability(TamgaFeature feature) =>
      _availability[feature] ?? FeatureAvailability.notImplemented;
}
