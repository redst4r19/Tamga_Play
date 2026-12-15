import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class ControlKeyActivity extends StatefulWidget {
  const ControlKeyActivity({
    super.key,
    required this.focusNode,
    required this.onActivity,
    required this.child,
  });

  final FocusNode focusNode;
  final VoidCallback onActivity;
  final Widget child;

  @override
  State<ControlKeyActivity> createState() => _ControlKeyActivityState();
}

class _ControlKeyActivityState extends State<ControlKeyActivity> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  bool _onKey(KeyEvent event) {
    if (widget.focusNode.hasFocus &&
        (event is KeyDownEvent || event is KeyRepeatEvent)) {
      widget.onActivity();
    }
    return false;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
