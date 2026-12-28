import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/feature_registry.dart';
import '../../core/providers.dart';
import '../../core/tamga_themes.dart';
import '../../core/tamga_ui_tokens.dart';
import '../common/cinema.dart';
import '../common/widgets.dart';

/// İki sekmeli (Standart Temalar + Özel Koleksiyon), TV kumandasıyla rahat
/// gezilebilen canlı önizlemeli Tamga Play tema seçimi ekranı.
class ThemeSelectorPage extends ConsumerStatefulWidget {
  const ThemeSelectorPage({super.key});

  @override
  ConsumerState<ThemeSelectorPage> createState() => _ThemeSelectorPageState();
}

class _ThemeSelectorPageState extends ConsumerState<ThemeSelectorPage> {
  late int _selectedTab; // 0 = Standart (0..9), 1 = Özel Koleksiyon (10..19)
  late int _previewIndex;

  @override
  void initState() {
    super.initState();
    final current = tamgaThemeIndex.value.clamp(0, tamgaPalettes.length - 1).toInt();
    _previewIndex = current;
    _selectedTab = tamgaPalettes[current].isPremiumCollection ? 1 : 0;
  }

  List<int> get _visibleIndices => [
        for (var i = 0; i < tamgaPalettes.length; i++)
          if ((_selectedTab == 1) == tamgaPalettes[i].isPremiumCollection) i,
      ];

  void _applyTheme(int index) {
    final palette = tamgaPalettes[index];
    if (!FeatureRegistry.isThemeUnlocked(palette)) return;
    ref.read(repoProvider).setActiveProfileTheme(index);
    tamgaThemeIndex.value = index;
    setState(() => _previewIndex = index);
    snack(context, 'Tema uygulandı: ${palette.name}');
  }

  Widget _tabButton({
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) =>
      _FocusablePill(
        active: active,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: active ? FontWeight.w800 : FontWeight.w600,
              color: active ? TamgaUiTokens.textPrimary : TamgaUiTokens.textSecondary,
            ),
          ),
        ),
      );

  Widget _livePreviewPanel(TamgaPalette palette, {required bool compact}) {
    final primary = palette.accent;
    final secondary = palette.effectiveSecondary;
    final fg = palette.light ? const Color(0xFF0F172A) : TamgaUiTokens.textPrimary;
    final subFg = palette.light ? const Color(0xFF475569) : TamgaUiTokens.textSecondary;

    return Container(
      padding: EdgeInsets.all(compact ? 12 : 16),
      decoration: TamgaUiTokens.glassPanel(
        context: context,
        surfaceColor: TamgaUiTokens.glassSurfaceFor(context, strong: true),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'CANLI ÖNİZLEME',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: TamgaUiTokens.textSecondary,
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              gradient: RadialGradient(
                center: const Alignment(-0.5, -1.0),
                radius: 1.4,
                colors: [
                  Color.alphaBlend(primary.withValues(alpha: .22), palette.background),
                  palette.background,
                ],
              ),
              border: Border.all(color: primary.withValues(alpha: .45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (palette.emblemAssetPath != null)
                      Image.asset(
                        palette.emblemAssetPath!,
                        width: compact ? 38 : 54,
                        height: compact ? 38 : 54,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) =>
                            Icon(Icons.shield, color: primary, size: 32),
                      )
                    else
                      CircleAvatar(
                        radius: compact ? 18 : 22,
                        backgroundColor: palette.background,
                        child: Icon(Icons.palette, color: primary),
                      ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            palette.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: fg,
                              fontWeight: FontWeight.w800,
                              fontSize: 16,
                            ),
                          ),
                          if (palette.starCount > 0)
                            Text(
                              '★' * palette.starCount,
                              style: TextStyle(
                                color: primary,
                                fontSize: 12,
                                letterSpacing: 2,
                              ),
                            ),
                          if (palette.subtitle != null)
                            Text(
                              palette.subtitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: subFg, fontSize: 11),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (!compact) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      for (var i = 0; i < 3; i++)
                        Expanded(
                          child: Container(
                            height: 44,
                            margin: EdgeInsets.only(right: i < 2 ? 6 : 0),
                            decoration: BoxDecoration(
                              color: Color.alphaBlend(
                                primary.withValues(alpha: i == 0 ? .24 : .08),
                                palette.background,
                              ),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: i == 0
                                    ? TamgaUiTokens.focusAmber
                                    : primary.withValues(alpha: .25),
                                width: i == 0 ? 1.8 : 1,
                              ),
                            ),
                            child: Icon(
                              i == 0
                                  ? Icons.play_circle_outline
                                  : i == 1
                                      ? Icons.live_tv
                                      : Icons.movie_outlined,
                              size: 18,
                              color: i == 0 ? primary : subFg,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 12,
              child: Row(
                children: [
                  Expanded(child: ColoredBox(color: primary)),
                  Expanded(child: ColoredBox(color: secondary)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '${palette.name} Teması Aktif Önizleme',
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: TamgaUiTokens.textSecondary, fontSize: 12),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeIndex = tamgaThemeIndex.value.clamp(0, tamgaPalettes.length - 1).toInt();
    final visible = _visibleIndices;
    final previewPalette =
        tamgaPalettes[_previewIndex.clamp(0, tamgaPalettes.length - 1).toInt()];
    final wide = MediaQuery.sizeOf(context).width >= 760;

    final grid = GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: wide ? 170 : 180,
        childAspectRatio: _selectedTab == 1 ? 0.78 : 1.05,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
      ),
      itemCount: visible.length,
      itemBuilder: (context, pos) {
        final idx = visible[pos];
        final palette = tamgaPalettes[idx];
        return _ThemeCard(
          key: ValueKey('theme-card-${palette.id.isEmpty ? idx : palette.id}'),
          palette: palette,
          selected: idx == activeIndex,
          autofocus: idx == activeIndex || (pos == 0 && !visible.contains(activeIndex)),
          onFocused: () {
            if (_previewIndex != idx) setState(() => _previewIndex = idx);
          },
          onTap: () => _applyTheme(idx),
        );
      },
    );

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: const Text('Tema Seçimi')),
      bottomNavigationBar: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: BoxDecoration(
          color: TamgaUiTokens.glassSurfaceStrong,
          border: Border(
            top: BorderSide(color: TamgaUiTokens.tealBright.withValues(alpha: .16)),
          ),
        ),
        child: const Text(
          'OK: Temayı Uygula • Geri: Ayarlar',
          textAlign: TextAlign.center,
          style: TextStyle(color: TamgaUiTokens.textSecondary, fontSize: 12),
        ),
      ),
      body: CinemaBackdrop(
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _tabButton(
                      label: 'Standart Temalar',
                      active: _selectedTab == 0,
                      onTap: () => setState(() {
                        _selectedTab = 0;
                        if (tamgaPalettes[_previewIndex].isPremiumCollection) {
                          _previewIndex = 0;
                        }
                      }),
                    ),
                    _tabButton(
                      label: 'Özel Koleksiyon',
                      active: _selectedTab == 1,
                      onTap: () => setState(() {
                        _selectedTab = 1;
                        if (!tamgaPalettes[_previewIndex].isPremiumCollection) {
                          _previewIndex = 10;
                        }
                      }),
                    ),
                    if (_selectedTab == 1)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: TamgaUiTokens.tealPrimary.withValues(alpha: .16),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: TamgaUiTokens.tealBright.withValues(alpha: .45),
                          ),
                        ),
                        child: const Text(
                          'Erken Erişim: Tüm Kullanıcılara Açık',
                          style: TextStyle(
                            color: TamgaUiTokens.tealBright,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (!wide)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                  child: _livePreviewPanel(previewPalette, compact: true),
                ),
              Expanded(
                child: wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 7, child: grid),
                          Expanded(
                            flex: 3,
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(4, 12, 16, 12),
                              child: _livePreviewPanel(previewPalette, compact: false),
                            ),
                          ),
                        ],
                      )
                    : grid,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FocusablePill extends StatefulWidget {
  const _FocusablePill({
    required this.active,
    required this.onTap,
    required this.child,
  });

  final bool active;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_FocusablePill> createState() => _FocusablePillState();
}

class _FocusablePillState extends State<_FocusablePill> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: _focused
            ? TamgaUiTokens.focusAmber.withValues(alpha: .22)
            : widget.active
                ? TamgaUiTokens.tealBright.withValues(alpha: .16)
                : TamgaUiTokens.glassSurface,
        border: Border.all(
          color: _focused
              ? TamgaUiTokens.focusAmber
              : widget.active
                  ? TamgaUiTokens.tealBright
                  : TamgaUiTokens.tealBright.withValues(alpha: .22),
          width: _focused ? 2.4 : 1.2,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onFocusChange: (f) => setState(() => _focused = f),
          onTap: widget.onTap,
          child: widget.child,
        ),
      ),
    );
  }
}

class _ThemeCard extends StatefulWidget {
  const _ThemeCard({
    super.key,
    required this.palette,
    required this.selected,
    required this.onTap,
    required this.onFocused,
    this.autofocus = false,
  });

  final TamgaPalette palette;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onFocused;
  final bool autofocus;

  @override
  State<_ThemeCard> createState() => _ThemeCardState();
}

class _ThemeCardState extends State<_ThemeCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final anim = reduceMotion ? Duration.zero : TamgaUiTokens.focusAnimation;
    final textColor = p.light ? const Color(0xFF0F172A) : TamgaUiTokens.textPrimary;

    return AnimatedContainer(
      duration: anim,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(TamgaUiTokens.panelRadius),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(p.accent.withValues(alpha: .16), p.background),
            Color.alphaBlend(p.effectiveSecondary.withValues(alpha: .14), p.background),
          ],
        ),
        border: Border.all(
          color: _focused
              ? TamgaUiTokens.focusAmber
              : widget.selected
                  ? p.accent
                  : p.accent.withValues(alpha: .24),
          width: _focused ? TamgaUiTokens.focusBorderWidth : (widget.selected ? 2 : 1),
        ),
        boxShadow: _focused
            ? [
                BoxShadow(
                  color: TamgaUiTokens.focusAmber.withValues(alpha: .35),
                  blurRadius: 14,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          autofocus: widget.autofocus,
          borderRadius: BorderRadius.circular(TamgaUiTokens.panelRadius),
          onFocusChange: (focused) {
            if (!mounted) return;
            setState(() => _focused = focused);
            if (focused) {
              widget.onFocused();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  unawaited(Scrollable.ensureVisible(
                    context,
                    alignment: 0.45,
                    duration: reduceMotion ? Duration.zero : TamgaUiTokens.focusScroll,
                  ));
                }
              });
            }
          },
          onTap: widget.onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: p.starCount > 0
                          ? Text(
                              '★' * p.starCount,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: p.accent,
                                fontSize: 12,
                                letterSpacing: 1.5,
                              ),
                            )
                          : const SizedBox(height: 16),
                    ),
                    if (widget.selected)
                      Icon(Icons.check_circle, size: 16, color: p.accent),
                  ],
                ),
                Expanded(
                  child: Center(
                    child: p.emblemAssetPath != null
                        ? Image.asset(
                            p.emblemAssetPath!,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => Icon(
                              Icons.shield_outlined,
                              size: 46,
                              color: p.accent,
                            ),
                          )
                        : Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: p.background,
                              border: Border.all(color: p.accent, width: 2.5),
                            ),
                            child: Center(
                              child: Container(
                                width: 22,
                                height: 22,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: p.accent,
                                ),
                              ),
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: textColor,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: SizedBox(
                    height: 5,
                    child: Row(
                      children: [
                        Expanded(child: ColoredBox(color: p.accent)),
                        Expanded(child: ColoredBox(color: p.effectiveSecondary)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
