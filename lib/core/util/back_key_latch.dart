import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';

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

/// Consumes held-key repeats after the original route may have been popped.
class BackKeyRepeatGuard {
  bool _pressed = false;

  bool handle(KeyEvent event) {
    final isBack = event.logicalKey == LogicalKeyboardKey.escape ||
        event.logicalKey == LogicalKeyboardKey.goBack;
    if (!isBack) return false;
    if (event is KeyUpEvent) {
      _pressed = false;
      return false;
    }
    if (event is KeyDownEvent) {
      if (_pressed) return true;
      _pressed = true;
      return false;
    }
    return event is KeyRepeatEvent && _pressed;
  }
}

class BackKeyRepeatScope extends StatefulWidget {
  const BackKeyRepeatScope({super.key, required this.child});

  final Widget child;

  @override
  State<BackKeyRepeatScope> createState() => _BackKeyRepeatScopeState();
}

class _BackKeyRepeatScopeState extends State<BackKeyRepeatScope> {
  final _guard = BackKeyRepeatGuard();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_guard.handle);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_guard.handle);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
