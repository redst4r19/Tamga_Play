import 'package:flutter/material.dart';

import '../../core/tamga_ui_tokens.dart';

/// Shared cinematic surface: soft accent glow over the palette background.
class CinemaBackdrop extends StatelessWidget {
  const CinemaBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(-.8, -1),
          radius: 1.6,
          colors: [
            scheme.primary.withValues(alpha: .22),
            Theme.of(context).scaffoldBackgroundColor,
          ],
        ),
      ),
      child: child,
    );
  }
}

/// Focusable tile with a clear accent ring (TV) and ripple (touch).
class CinemaTile extends StatefulWidget {
  const CinemaTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.autofocus = false,
    this.enabled = true,
  });
  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback onTap;
  final bool autofocus;
  final bool enabled;

  @override
  State<CinemaTile> createState() => _CinemaTileState();
}

class _CinemaTileState extends State<CinemaTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return AnimatedScale(
      scale: _focused ? 1.04 : 1,
      duration: TamgaUiTokens.focusAnimation,
      child: AnimatedContainer(
        duration: TamgaUiTokens.focusAnimation,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: _focused ? scheme.primary : scheme.primary.withValues(alpha: .2),
            width: _focused ? 3 : 1,
          ),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.primary.withValues(alpha: _focused ? .30 : .14),
              scheme.surface,
            ],
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            autofocus: widget.autofocus,
            borderRadius: BorderRadius.circular(18),
            onFocusChange: (f) => setState(() => _focused = f),
            onTap: widget.enabled ? widget.onTap : null,
            child: Opacity(
              opacity: widget.enabled ? 1 : .55,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(widget.icon, size: 42, color: scheme.primary),
                    const SizedBox(height: 10),
                    Text(
                      widget.label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: text.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if (widget.subtitle != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        widget.subtitle!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: text.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class CinemaSectionTitle extends StatelessWidget {
  const CinemaSectionTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
        child: Text(text,
            style: Theme.of(context)
                .textTheme
                .titleLarge
                ?.copyWith(fontWeight: FontWeight.w800)),
      );
}
