import 'models.dart';

enum PlaybackEnginePreference {
  auto('Otomatik'),
  media3('Media3'),
  libmpv('libmpv');

  const PlaybackEnginePreference(this.label);
  final String label;

  static PlaybackEnginePreference parse(String? value) =>
      PlaybackEnginePreference.values.firstWhere(
        (preference) => preference.name == value,
        orElse: () => PlaybackEnginePreference.auto,
      );
}

enum PlaybackEngine { media3, libmpv }

enum Media3FailureType { decoder, source, unknown }

String playbackPreferenceScope({
  required String platform,
  required bool isTv,
  required Section section,
}) =>
    '${platform}_${isTv ? 'tv' : 'handheld'}_${section.name}';

Media3FailureType classifyMedia3Failure(String? details) {
  final normalized = details?.toLowerCase() ?? '';
  if (normalized.contains('decoderinitializationexception') ||
      normalized.contains('mediacodecvideo')) {
    return Media3FailureType.decoder;
  }
  if (normalized.contains('httpdatasourceexception') ||
      normalized.contains('unknownhostexception')) {
    return Media3FailureType.source;
  }
  return Media3FailureType.unknown;
}

bool shouldFallbackToLibmpv(String? details) =>
    classifyMedia3Failure(details) == Media3FailureType.decoder;

PlaybackEngine choosePlaybackEngine({
  required PlaybackEnginePreference preference,
  required bool isAndroid,
  required bool isAndroidTv,
}) =>
    switch (preference) {
      PlaybackEnginePreference.media3 =>
        isAndroid ? PlaybackEngine.media3 : PlaybackEngine.libmpv,
      PlaybackEnginePreference.libmpv => PlaybackEngine.libmpv,
      PlaybackEnginePreference.auto => isAndroid && isAndroidTv
          ? PlaybackEngine.media3
          : PlaybackEngine.libmpv,
    };
