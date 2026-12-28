import 'package:flutter/material.dart';

import '../../core/tamga_themes.dart';
import '../../core/tamga_ui_tokens.dart';

/// Shared cinematic surface: deep obsidian or themed base with strong dual-tone
/// radial glows, subtle top accent ribbon, and heraldic emblem watermark for
/// Special Collection themes.
class CinemaBackdrop extends StatelessWidget {
  const CinemaBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final palette = currentTamgaPalette();
    final isSpecial = palette.isPremiumCollection;
    final topGlow = isDark
        ? Color.alphaBlend(
            palette.accent.withValues(alpha: isSpecial ? .38 : .24),
            palette.background,
          )
        : palette.accent.withValues(alpha: .22);
    final secondaryGlow = palette.effectiveSecondary
        .withValues(alpha: isDark ? (isSpecial ? .36 : .16) : .12);
    final emblemPath = isSpecial ? palette.emblemAssetPath : null;

    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-0.55, -1.05),
              radius: 1.55,
              colors: [
                topGlow,
                theme.scaffoldBackgroundColor,
              ],
            ),
          ),
        ),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0.95, 0.95),
                radius: 1.25,
                colors: [
                  secondaryGlow,
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
        if (isSpecial)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Container(
                height: 3,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      palette.accent.withValues(alpha: .90),
                      palette.effectiveSecondary.withValues(alpha: .90),
                      palette.accent.withValues(alpha: .90),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (emblemPath != null)
          Positioned(
            right: -8,
            bottom: -8,
            child: IgnorePointer(
              child: Opacity(
                opacity: 0.12,
                child: Image.asset(
                  emblemPath,
                  width: 260,
                  height: 260,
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

/// Focusable tile with high-contrast amber TV focus ring and theme-tinted glass surface.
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
    final palette = currentTamgaPalette();
    final isDark = theme.brightness == Brightness.dark;
    final isSpecial = palette.isPremiumCollection;
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final anim = reduceMotion ? Duration.zero : TamgaUiTokens.focusAnimation;
    final baseGlass = TamgaUiTokens.glassSurfaceFor(context);
    final baseGlassStrong = TamgaUiTokens.glassSurfaceFor(context, strong: true);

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
                : scheme.primary.withValues(alpha: isSpecial ? .46 : .24),
            width: _focused ? TamgaUiTokens.focusBorderWidth : (isSpecial ? 1.4 : 1),
          ),
          boxShadow: _focused
              ? [
                  BoxShadow(
                    color: TamgaUiTokens.focusAmber.withValues(alpha: .40),
                    blurRadius: 16,
                    spreadRadius: 1,
                  ),
                ]
              : (isSpecial
                  ? [
                      BoxShadow(
                        color: palette.effectiveSecondary.withValues(alpha: .20),
                        blurRadius: 12,
                      ),
                    ]
                  : null),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark
                ? [
                    Color.alphaBlend(
                      (_focused ? TamgaUiTokens.focusAmber : scheme.primary)
                          .withValues(alpha: _focused ? .24 : (isSpecial ? .22 : .14)),
                      baseGlass,
                    ),
                    Color.alphaBlend(
                      palette.effectiveSecondary
                          .withValues(alpha: isSpecial ? .22 : .08),
                      baseGlassStrong,
                    ),
                  ]
                : [
                    scheme.primary.withValues(alpha: _focused ? .22 : .12),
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
  Widget build(BuildContext context) {
    final palette = currentTamgaPalette();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Row(
        children: [
          Container(
            width: 5,
            height: 22,
            margin: const EdgeInsets.only(right: 10),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Theme.of(context).colorScheme.primary,
                  palette.effectiveSecondary,
                ],
              ),
              borderRadius: BorderRadius.circular(3),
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
}
