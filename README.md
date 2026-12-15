# Tamga Play

Tamga Play is a Flutter IPTV player for Android phones and Android TV. The V1.5.2 beta continues the existing M3U/Xtream, SQLite user data, series grouping, favorites/history, themes, Media3, and libmpv behavior.

## V1.5.2 changes

- Media3 subtitle discovery, text cue rendering, track selection, disable, and Turkish preference are bridged to the existing ExoPlayer instance. Embedded/HLS text tracks are supported where Media3 exposes them; bitmap-only formats are not rendered. External SRT/WebVTT styling remains available.
- The Android TV live preview displays the selected channel logo and available current/next EPG data without inventing stream statistics. One Media3 controller is retained across preview/full screen and replaced when the channel changes.
- Retains SmartPlay preferences, browse focus/scroll memory, one-action Back handling, and stable player video layout from V1.5.1. The TCL green-strip and remote behavior still require physical-device validation.
- Player controls hide after 10 seconds of inactivity. Remote key presses and repeats reset the timer, while open menus, active slider adjustment and pointer interactions suspend it.
- Home and browse cards share layout tokens; browse focus transitions respect reduced-motion settings, and poster placeholders adapt to light and dark themes.
- Tamga Trends rankings are calculated locally from playback counts and available provider ratings, not claimed as global viewing statistics.
- The feature registry keeps cloud sync, same-stream recording, and family profiles unavailable. Available features remain free; no payments or entitlement enforcement are present.

The Android build pins the BSD-licensed `video_player_android` 2.13.0 implementation (Media3 1.9.2) as a local fork. Its bridge reads/selects real text tracks and cue events from the same ExoPlayer instance used by `video_player`; it does not create a second player or synthetic tracks. The subtitle overlay applies saved text styling to these cues. libmpv retains its existing subtitle path.

Without a saved subtitle appearance, the background box is off and captions use the lower position. Existing saved preferences are preserved. Subtitle appearance offers default, large and high-contrast presets with a live text preview; rendering can differ between Media3 and libmpv.

## Build and verification

GitHub Actions runs Flutter analysis/tests and creates `Tamga-Play-V1.5.2.apk` plus `Tamga-Play-Beta.aab`. It checks app label/version, phone and TV launchers, icon/banner, INTERNET permission, APK signature integrity, arm64-v8a inclusion, APK ZIP alignment, native ELF 16 KiB alignment, and checksums; it fails if no ELF reader is available. These checks do not replace testing on the TCL 65C735 and a phone.

The repository currently has no Android upload-keystore secrets configured. The generated APK/AAB therefore use the Android debug signing key and are test artifacts, not Google Play upload-ready or production-signed releases. The workflow does not embed signing credentials; configure protected GitHub Actions secrets and explicit Gradle release signing before Play submission. Store asset licensing/provenance has not been independently verified.

## Privacy and data

Provider addresses, credentials, imported catalog metadata, favorites, watch history, progress, and preferences are stored in the app's local SQLite database. Provider requests are made directly from the app to the configured provider; the app does not send this data to a Tamga-operated service and has no analytics/telemetry export. The optional connection diagnostic is user-triggered: it performs DNS/HTTP/API checks against the configured provider, may authenticate to the configured Xtream endpoint, and stops its live-stream sample after reaching a 1 MiB threshold; the final received chunk can exceed that threshold. The provider can observe those requests and the device network address. No diagnostic report is exported by the app. External subtitle files are read locally for playback and are not uploaded.

Cloud sync, account login to third-party storage, stream recording, optional family profiles, and payment-gated features are not implemented. No cloud-storage credentials or tokens are collected. Recording is not attempted because the current player path does not expose a verified same-stream recording pipeline; the live-player action remains disabled rather than opening a second stream request.

## Deferred feature feasibility

- **Family profiles:** The current database has shared provider data and an optional category PIN, not isolated profiles. The PIN is a convenience rather than a strong security boundary. A future profile would need separate favorites, history and progress, and explicit parent-approved categories; category names alone cannot establish that content is suitable for children.
- **User-owned sync:** No OAuth flow, secure token storage, cloud adapter or sync engine is implemented. Any future integration must remain optional and work offline, request only needed provider permissions, protect and revoke tokens, and exclude IPTV credentials by default. Android's [Google authorization guidance](https://developer.android.com/identity/authorization) calls for requesting access when needed; Microsoft's [authorization-code guidance](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow) recommends PKCE for mobile clients. TV authorization, provider-specific SDKs, encrypted storage and disconnect behavior require separate validation. A possible versioned sync design would fast-forward non-conflicting edits, retain both versions for concurrent edits, and propagate deletion tombstones; none of this is implemented.
- **Recording:** The Media3 HTTP asset uses `DefaultDataSource` and `DefaultMediaSourceFactory`; this application has no verified same-stream recording sink or muxing pipeline. [Media3 media sources](https://developer.android.com/media/media3/exoplayer/media-sources) differ for progressive, HLS, DASH and other streams, so capture, segment handling, storage and interruption recovery require separate investigation. Recording remains disabled: do not open a second stream or bypass DRM/access controls.
