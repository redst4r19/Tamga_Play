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

  KeyEventResult handle(FocusNode _, KeyEvent event) {
    final isBack = event.logicalKey == LogicalKeyboardKey.escape ||
        event.logicalKey == LogicalKeyboardKey.goBack;
    if (!isBack) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      _pressed = false;
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      if (_pressed) return KeyEventResult.handled;
      _pressed = true;
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent && _pressed) return KeyEventResult.handled;
    return KeyEventResult.ignored;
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
    FocusManager.instance.addEarlyKeyEventHandler(_guard.handle);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_guard.handle);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
