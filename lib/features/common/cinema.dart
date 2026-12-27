import 'package:flutter/material.dart';

import '../../core/tamga_themes.dart';
import '../../core/tamga_ui_tokens.dart';

/// Shared cinematic surface: deep obsidian base with primary/secondary radial glows
/// and subtle emblem watermark for Special Collection themes.
class CinemaBackdrop extends StatelessWidget {
  const CinemaBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final palette = currentTamgaPalette();
    final topGlow = isDark
        ? Color.alphaBlend(
            scheme.primary.withValues(alpha: .16),
            TamgaUiTokens.obsidianGlow,
          )
        : scheme.primary.withValues(alpha: .16);
    final secondaryGlow = palette.secondaryAccent != null
        ? palette.effectiveSecondary.withValues(alpha: isDark ? .14 : .08)
        : Colors.transparent;
    final emblemPath = palette.isPremiumCollection ? palette.emblemAssetPath : null;

    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-0.4, -1.1),
              radius: 1.5,
              colors: [
                topGlow,
                theme.scaffoldBackgroundColor,
              ],
            ),
          ),
        ),
        if (palette.secondaryAccent != null)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(1.0, 1.0),
                  radius: 1.15,
                  colors: [
                    secondaryGlow,
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        if (emblemPath != null)
          Positioned(
            right: -12,
            bottom: -12,
            child: IgnorePointer(
              child: Opacity(
                opacity: 0.065,
                child: Image.asset(
                  emblemPath,
                  width: 240,
                  height: 240,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        child,
      ],
    );
  }
}

/// Focusable tile with high-contrast amber TV focus ring and glass surface.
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
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final text = theme.textTheme;
    final isDark = theme.brightness == Brightness.dark;
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final anim = reduceMotion ? Duration.zero : TamgaUiTokens.focusAnimation;
    return AnimatedScale(
      scale: _focused ? 1.04 : 1,
      duration: anim,
      child: AnimatedContainer(
        duration: anim,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: _focused
                ? TamgaUiTokens.focusAmber
                : scheme.primary.withValues(alpha: .18),
            width: _focused ? TamgaUiTokens.focusBorderWidth : 1,
          ),
          boxShadow: _focused
              ? [
                  BoxShadow(
                    color: TamgaUiTokens.focusAmber.withValues(alpha: .35),
                    blurRadius: 16,
                    spreadRadius: 1,
                  ),
                ]
              : null,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark
                ? [
                    Color.alphaBlend(
                      (_focused ? TamgaUiTokens.focusAmber : scheme.primary)
                          .withValues(alpha: _focused ? .18 : .12),
                      TamgaUiTokens.glassSurface,
                    ),
                    TamgaUiTokens.glassSurfaceStrong,
                  ]
                : [
                    scheme.primary.withValues(alpha: _focused ? .22 : .10),
                    scheme.surface,
                  ],
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            autofocus: widget.autofocus,
            borderRadius: BorderRadius.circular(16),
            onFocusChange: (f) => setState(() => _focused = f),
            onTap: widget.enabled ? widget.onTap : null,
            child: Opacity(
              opacity: widget.enabled ? 1 : .55,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      widget.icon,
                      size: 42,
                      color: _focused ? TamgaUiTokens.focusAmber : scheme.primary,
                    ),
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
        child: Row(
          children: [
            Container(
              width: 4,
              height: 20,
              margin: const EdgeInsets.only(right: 10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context)
                    .textTheme
                    .titleLarge
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
      );
}
