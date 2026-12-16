import 'dart:async';

class ControlsHideTimer {
  ControlsHideTimer(this.onHide);

  final void Function() onHide;
  Timer? _timer;

  void reset({required bool suspended}) {
    cancel();
    if (!suspended) {
      _timer = Timer(const Duration(seconds: 10), onHide);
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
