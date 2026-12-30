import 'dart:async';

import 'package:flutter/foundation.dart';

import 'screen_keep_alive.dart';

/// Ayarlar > Görünüm > Ekran Koruyucu bekleme süresi seçenekleri (dakika).
/// `0` = Kapalı, varsayılan `10` dakika.
const List<int> kScreensaverMinuteOptions = [0, 3, 5, 10, 15, 30];
const int kDefaultScreensaverMinutes = 10;

/// Uygulama genelinde hareketsizlik (idle) süresini izler ve herhangi bir yayın
/// izlenmiyorken süre dolduğunda Tamga Cinema Ekran Koruyucusunu tetikler.
///
/// Performans kuralı: kullanıcı hareketleri 2 sn'de bir throttle edilir, dolayısıyla
/// kanal/liste gezinirken sıfır ek yük üretir.
class TamgaIdleController {
  TamgaIdleController({
    required this.keepAlive,
    required this.idleMinutesProvider,
    required this.onTriggerScreensaver,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    keepAlive.playbackActive.addListener(_onPlaybackChanged);
  }

  final TamgaScreenKeepAlive keepAlive;
  final int Function() idleMinutesProvider;
  final VoidCallback onTriggerScreensaver;
  final DateTime Function() _clock;

  Timer? _timer;
  DateTime? _lastResetAt;
  bool _screensaverOpen = false;
  bool _disposed = false;
  bool _appResumed = true;

  bool get isScreensaverOpen => _screensaverOpen;
  bool get isTimerArmed => _timer?.isActive ?? false;

  void start() {
    if (_disposed) return;
    _reschedule(force: true);
  }

  /// Her kullanıcı dokunuşu / kumanda tuşunda çağrılır (2 sn throttle'lı).
  void recordActivity({bool force = false}) {
    if (_disposed || _screensaverOpen) return;
    final now = _clock();
    if (!force &&
        _lastResetAt != null &&
        now.difference(_lastResetAt!) < const Duration(seconds: 2)) {
      return;
    }
    _lastResetAt = now;
    _reschedule(force: true);
  }

  void setAppResumed(bool resumed) {
    if (_disposed || _appResumed == resumed) return;
    _appResumed = resumed;
    if (!resumed) {
      _cancelTimer();
    } else {
      _reschedule(force: true);
    }
  }

  void markScreensaverOpen(bool open) {
    if (_disposed) return;
    _screensaverOpen = open;
    if (open) {
      _cancelTimer();
    } else {
      _lastResetAt = _clock();
      _reschedule(force: true);
    }
  }

  void refreshTimeout() {
    if (_disposed || _screensaverOpen) return;
    _reschedule(force: true);
  }

  void _onPlaybackChanged() {
    if (_disposed) return;
    if (keepAlive.isPlaybackActive) {
      // Yayın aktifken ekran koruyucu kesinlikle devreye giremez.
      _cancelTimer();
    } else if (!_screensaverOpen) {
      _lastResetAt = _clock();
      _reschedule(force: true);
    }
  }

  void _reschedule({required bool force}) {
    if (_disposed) return;
    if (!force && _timer?.isActive == true) return;
    _cancelTimer();
    if (!_appResumed || _screensaverOpen || keepAlive.isPlaybackActive) return;
    final minutes = idleMinutesProvider();
    if (minutes <= 0) return;
    _timer = Timer(Duration(minutes: minutes), _fireIfEligible);
  }

  void _fireIfEligible() {
    _timer = null;
    if (_disposed || !_appResumed || _screensaverOpen || keepAlive.isPlaybackActive) {
      return;
    }
    if (idleMinutesProvider() <= 0) return;
    _screensaverOpen = true;
    onTriggerScreensaver();
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    _disposed = true;
    _cancelTimer();
    keepAlive.playbackActive.removeListener(_onPlaybackChanged);
  }
}
