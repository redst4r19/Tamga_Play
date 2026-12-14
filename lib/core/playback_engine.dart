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

PlaybackEngine choosePlaybackEngine({
  required PlaybackEnginePreference preference,
  required bool isAndroid,
  required bool directionalNavigation,
}) =>
    switch (preference) {
      PlaybackEnginePreference.media3 =>
        isAndroid ? PlaybackEngine.media3 : PlaybackEngine.libmpv,
      PlaybackEnginePreference.libmpv => PlaybackEngine.libmpv,
      PlaybackEnginePreference.auto => isAndroid && directionalNavigation
          ? PlaybackEngine.media3
          : PlaybackEngine.libmpv,
    };
