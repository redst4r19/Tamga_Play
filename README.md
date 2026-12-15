# Tamga Play

Tamga Play is a Flutter IPTV player for Android phones and Android TV. The V1.5.1 beta continues the existing M3U/Xtream, SQLite user data, series grouping, favorites/history, themes, Media3, and libmpv behavior.

## V1.5.1 changes

- SmartPlay preferences are stored per platform, TV/handheld class, and media section. Auto uses the existing Android TV/phone policy; automatic fallback is limited to recognizable MediaCodec decoder failures, not generic HTTP/source errors.
- TV live preview uses one Media3 controller. A short OK starts preview on a channel; short OK again on the same channel enters full screen. Back returns to the list preview, preserving browse state. Changing channels disposes the prior controller.
- Browse lists persist the focused item and scroll offset per provider/section/list. When a remembered item is no longer available, the screen retains its normal navigation behavior.
- Player video occupies a stable clipped viewport, with controls layered above it. This is a layout adjustment, not a claim that the TCL green strip is fixed; hardware validation is still required.
- Adds a small feature-availability registry. Available features remain free; cloud sync and stream recording are marked not implemented. No payment or entitlement enforcement is present.
- Keeps playback-engine preference in Settings rather than the in-player Cinema controls. Back events are handled once per physical key press, and fullscreen live preview explicitly restores focus to the remembered channel on return.

The Android build pins the BSD-licensed `video_player_android` 2.13.0 implementation, which uses Media3 1.9.2, as a small local fork. Its bridge reads/selects real text subtitle tracks and cue events from the same ExoPlayer instance used by `video_player`; there is no second player or synthetic track list. Embedded and HLS text tracks are supported where Media3 exposes them. Bitmap-only subtitle formats are excluded because this overlay renders text cues. Turkish preference is selectable; the existing external SRT/WebVTT overlay remains and uses saved styling. libmpv retains its existing subtitle track path.

## Build and verification

GitHub Actions runs Flutter analysis/tests and creates `Tamga-Play-V1.5.1.apk` plus `Tamga-Play-Beta.aab`. It checks app label/version, phone and TV launchers, icon/banner, INTERNET permission, APK signature integrity, arm64-v8a inclusion, APK ZIP alignment, native ELF 16 KiB alignment when a reader is available, and checksums. These checks do not replace testing on the TCL 65C735 and a phone.

The repository currently has no Android upload-keystore secrets configured. The generated APK/AAB therefore use the Android debug signing key and are test artifacts, not Google Play upload-ready or production-signed releases. The workflow does not embed signing credentials; configure protected GitHub Actions secrets and explicit Gradle release signing before Play submission. Store asset licensing/provenance has not been independently verified.

## Privacy and data

Provider addresses, credentials, imported catalog metadata, favorites, watch history, progress, and preferences are stored in the app's local SQLite database. Provider requests are made directly from the app to the configured provider; the app does not send this data to a Tamga-operated service and has no analytics/telemetry export. The optional connection diagnostic is user-triggered: it performs DNS/HTTP/API checks against the configured provider, may authenticate to the configured Xtream endpoint, and can sample at most 1 MiB of a live stream. The provider can observe those requests and the device network address. No diagnostic report is exported by the app. External subtitle files are read locally for playback and are not uploaded.

Cloud sync, account login to third-party storage, stream recording, and payment-gated features are not implemented.
