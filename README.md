# Tamga Play

Tamga Play is a Flutter IPTV player for Android phones and Android TV. The V1.4.2 test build preserves existing M3U/Xtream sources, SQLite data, series grouping, favorites/history, themes, and libmpv, alongside a Media3 playback path.

On Leanback Android TV devices, Auto selects Media3; Android phones retain libmpv by default. TV media cards use one focus target: short OK opens content or starts a live preview, while holding OK toggles favorite. Live TV preview reuses one Media3 player when switching between preview and full screen.

The player control panel returns after interaction and hides after 10 seconds of inactivity. Media3 supports externally selected SRT/WebVTT captions with persistent style controls; embedded caption-track selection is not exposed by the current `video_player` API. Android TV surface layout is clipped to the available viewport to avoid overflow; physical display artifacts still require device verification.

GitHub Actions runs Flutter analysis/tests and builds `Tamga-Play-V1.4.2.apk`. It verifies the Tamga Play label, version, phone/TV launchers, banner, icon, INTERNET permission, APK signature integrity, and SHA-256. The APK is an Actions test artifact, not a production-signed release. Verify on the target TV and phone before release.
