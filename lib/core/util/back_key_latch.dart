/// Accepts one action for each physical back-key press, ignoring repeats.
class BackKeyLatch {
  bool _pressed = false;

  bool acceptDown() {
    if (_pressed) return false;
    _pressed = true;
    return true;
  }

  void release() => _pressed = false;
}
