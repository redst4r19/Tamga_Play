# Tamga Play

Tamga Play is a Flutter IPTV player for Android phones and Android TV. The V1.4.1 test build keeps the existing M3U/Xtream sources, SQLite data, series grouping, favorites/history, themes, and libmpv path, and adds a Media3 playback option.

On Android TV, Auto selects Media3 using Android's Leanback system feature; phones retain libmpv by default. Playback engine preference is stored locally on the device. The player has a D-pad focusable bottom control panel and connection diagnostics.

GitHub Actions runs Flutter analysis and tests, generates Android project files, applies `tools/configure_android.py`, builds `Tamga-Play-V1.4.1.apk`, and checks the app label, phone/TV launchers, banner, icon, INTERNET permission, version, APK signature validity, and SHA-256. The APK is an Actions test artifact; no production signing certificate is configured. Test on the target TV and phone before release.
