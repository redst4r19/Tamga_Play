import 'dart:async';

/// Ayarlar > Oynatma bölümündeki kontrol barı bekleme süresi seçenekleri (saniye).
const List<int> kControlsHideSecondsOptions = [2, 5, 10, 20, 30];
const int kDefaultControlsHideSeconds = 5;

class ControlsHideTimer {
  ControlsHideTimer(this.onHide, {Duration Function()? timeoutProvider})
      : _timeoutProvider = timeoutProvider;

  final void Function() onHide;
  final Duration Function()? _timeoutProvider;
  Timer? _timer;

  Duration get timeout =>
      _timeoutProvider?.call() ?? const Duration(seconds: 10);

  void reset({required bool suspended, Duration? duration}) {
    cancel();
    if (!suspended) {
      _timer = Timer(duration ?? timeout, onHide);
    }
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}

bool controlsHideSuspended({
  required bool modalActive,
  required bool adjustingSlider,
  required bool scrubbing,
  required bool pointersDown,
}) =>
    modalActive || adjustingSlider || scrubbing || pointersDown;
