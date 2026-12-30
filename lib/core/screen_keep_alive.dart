import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'device_profile.dart';

/// Referans sayaçlı ekran uyanık tutma yöneticisi.
///
/// Hem `WakelockPlus` hem de native Android `FLAG_KEEP_SCREEN_ON` +
/// `decorView.keepScreenOn` bayrağını birlikte yönetir. Canlı TV ön izleme,
/// Canlı TV tam ekran, Film/Dizi oynatma veya Tamga Ekran Koruyucusu aktifken
/// Mi Box / Android TV sistem ekran koruyucusunun devreye girmesini engeller.
class TamgaScreenKeepAlive {
  TamgaScreenKeepAlive({
    Future<void> Function(bool enabled)? onTogglePlatform,
  }) : _onTogglePlatform = onTogglePlatform ?? _defaultPlatformToggle;

  static final TamgaScreenKeepAlive instance = TamgaScreenKeepAlive();

  final Future<void> Function(bool enabled) _onTogglePlatform;
  final Set<String> _allTokens = <String>{};
  final Set<String> _playbackTokens = <String>{};
  final ValueNotifier<bool> playbackActive = ValueNotifier<bool>(false);
  bool _platformHeld = false;

  bool get isKeepScreenOn => _allTokens.isNotEmpty;
  bool get isPlaybackActive => _playbackTokens.isNotEmpty;
  int get activeTokenCount => _allTokens.length;

  void acquire(String token, {bool isPlayback = true}) {
    final wasHeld = _allTokens.isNotEmpty;
    _allTokens.add(token);
    if (isPlayback) _playbackTokens.add(token);
    _syncPlaybackFlag();
    if (!wasHeld && _allTokens.isNotEmpty) {
      _applyPlatform(true);
    }
  }

  void release(String token) {
    final wasHeld = _allTokens.isNotEmpty;
    _allTokens.remove(token);
    _playbackTokens.remove(token);
    _syncPlaybackFlag();
    if (wasHeld && _allTokens.isEmpty) {
      _applyPlatform(false);
    }
  }

  void resetForTest() {
    _allTokens.clear();
    _playbackTokens.clear();
    _platformHeld = false;
    playbackActive.value = false;
  }

  void _syncPlaybackFlag() {
    final nowPlaying = _playbackTokens.isNotEmpty;
    if (playbackActive.value != nowPlaying) {
      playbackActive.value = nowPlaying;
    }
  }

  void _applyPlatform(bool enabled) {
    if (_platformHeld == enabled) return;
    _platformHeld = enabled;
    unawaited(_onTogglePlatform(enabled).catchError((Object e) {
      debugPrint('KeepScreenOn($enabled) failed: ${e.runtimeType}');
    }));
  }

  static Future<void> _defaultPlatformToggle(bool enabled) async {
    await Future.wait<void>([
      setNativeKeepScreenOn(enabled),
      (enabled ? WakelockPlus.enable() : WakelockPlus.disable())
          .catchError((Object _) {}),
    ]);
  }
}
