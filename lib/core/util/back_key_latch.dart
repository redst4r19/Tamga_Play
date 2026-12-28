import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Accepts one action for each physical back-key press, ignoring repeats.
/// Includes a stale-key safety release so a swallowed KeyUp (e.g. from IME)
/// can never permanently wedge Back navigation.
class BackKeyLatch {
  BackKeyLatch({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  bool _pressed = false;
  DateTime? _pressedAt;

  static const _staleRelease = Duration(milliseconds: 1200);

  bool acceptDown() {
    final now = _clock();
    if (_pressed &&
        _pressedAt != null &&
        now.difference(_pressedAt!) < _staleRelease) {
      return false;
    }
    _pressed = true;
    _pressedAt = now;
    return true;
  }

  void release() {
    _pressed = false;
    _pressedAt = null;
  }
}

/// Consumes held-key repeats after the original route may have been popped.
/// Auto-releases rapidly if a KeyUpEvent was swallowed by Android IME or a
/// PlatformView so intentional Back presses are never trapped.
class BackKeyRepeatGuard {
  BackKeyRepeatGuard({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  bool _pressed = false;
  DateTime? _pressedAt;

  static const _bounceRelease = Duration(milliseconds: 240);

  KeyEventResult handle(KeyEvent event) {
    final isBack = event.logicalKey == LogicalKeyboardKey.escape ||
        event.logicalKey == LogicalKeyboardKey.goBack;
    if (!isBack) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      _pressed = false;
      _pressedAt = null;
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent) {
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent) {
      final now = _clock();
      if (_pressed &&
          _pressedAt != null &&
          now.difference(_pressedAt!) < _bounceRelease) {
        return KeyEventResult.handled;
      }
      _pressed = true;
      _pressedAt = now;
      return KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  void reset() {
    _pressed = false;
    _pressedAt = null;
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
