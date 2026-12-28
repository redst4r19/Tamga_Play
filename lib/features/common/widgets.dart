import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models.dart';
import '../../core/tamga_ui_tokens.dart';
import '../../core/util/text.dart';
import '../../data/content_repository.dart';

/// One TV-focus target for a media card: short OK activates, held OK toggles its action.
class TamgaActionCard extends StatefulWidget {
  const TamgaActionCard({
    super.key,
    required this.child,
    required this.onActivate,
    required this.onLongActivate,
    this.autofocus = false,
    this.semanticLabel,
    this.holdDuration = const Duration(milliseconds: 700),
    this.onFocused,
  });

  final Widget child;
  final VoidCallback onActivate;
  final VoidCallback onLongActivate;
  final bool autofocus;
  final String? semanticLabel;
  final Duration holdDuration;
  final VoidCallback? onFocused;

  @override
  State<TamgaActionCard> createState() => _TamgaActionCardState();
}

class _TamgaActionCardState extends State<TamgaActionCard> {
  final _focusNode = FocusNode(debugLabel: 'tamga-media-card');
  Timer? _holdTimer;
  bool _focused = false;
  bool _longActivated = false;
  LogicalKeyboardKey? _pressedKey;

  bool _isConfirm(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.space;

  KeyEventResult _onKeyEvent(FocusNode _, KeyEvent event) {
    if (!_isConfirm(event.logicalKey)) return KeyEventResult.ignored;
    if (event is KeyDownEvent) {
      if (_pressedKey != null) return KeyEventResult.handled;
      _pressedKey = event.logicalKey;
      _holdTimer?.cancel();
      _longActivated = false;
      _holdTimer = Timer(widget.holdDuration, () {
        if (!mounted || !_focusNode.hasFocus) return;
        _longActivated = true;
        widget.onLongActivate();
      });
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) return KeyEventResult.handled;
    if (event is KeyUpEvent) {
      if (_pressedKey != event.logicalKey) return KeyEventResult.handled;
      _pressedKey = null;
      _holdTimer?.cancel();
      if (!_longActivated) widget.onActivate();
      _longActivated = false;
      return KeyEventResult.handled;
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(TamgaUiTokens.cardRadius);
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    return Focus(
      focusNode: _focusNode,
      autofocus: widget.autofocus,
      onKeyEvent: _onKeyEvent,
      onFocusChange: (focused) {
        _holdTimer?.cancel();
        if (!focused) {
          _pressedKey = null;
          _longActivated = false;
        }
        if (mounted) {
          setState(() => _focused = focused);
          if (focused) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _focusNode.hasFocus) {
                unawaited(
                  Scrollable.ensureVisible(
                    context,
                    alignment: .5,
                    duration: reduceMotion ? Duration.zero : TamgaUiTokens.focusScroll,
                  ).then((_) {
                    if (mounted && _focusNode.hasFocus) widget.onFocused?.call();
                  }),
                );
              }
            });
          }
        }
      },
      child: AnimatedContainer(
        duration: reduceMotion ? Duration.zero : TamgaUiTokens.focusAnimation,
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(
            color: _focused
                ? TamgaUiTokens.focusAmber
                : theme.colorScheme.primary.withValues(alpha: .18),
            width: _focused ? TamgaUiTokens.focusBorderWidth : 1,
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
        child: ClipRRect(
          borderRadius: radius,
          child: Semantics(
            button: true,
            label: widget.semanticLabel,
            onTap: widget.onActivate,
            onLongPress: widget.onLongActivate,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                canRequestFocus: false,
                onTap: widget.onActivate,
                onLongPress: widget.onLongActivate,
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Ağdan gelen küçük resim: düşük çözünürlükte çözülür (bellek tasarrufu).
class PosterImage extends StatelessWidget {
  const PosterImage(this.url, {super.key, this.size, this.fit = BoxFit.cover, this.icon = Icons.tv});
  final String? url;
  final double? size;
  final BoxFit fit;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final placeholderColor =
        Theme.of(context).colorScheme.onSurface.withValues(alpha: .6);
    final ph = Center(
      child: Icon(icon, size: (size ?? 48) * 0.5, color: placeholderColor),
    );
    if (url == null || url!.isEmpty) return SizedBox(width: size, height: size, child: ph);
    return Image.network(
      url!,
      width: size,
      height: size,
      fit: fit,
      cacheWidth: 240,
      gaplessPlayback: true,
      filterQuality: FilterQuality.low,
      errorBuilder: (_, __, ___) => SizedBox(width: size, height: size, child: ph),
    );
  }
}

/// Kategori adına uygun temiz varsayılan simge (sunucu ikon vermezse).
IconData iconForCategory(String name, {bool isTr = false}) {
  final n = fold(name);
  bool has(List<String> k) => k.any(n.contains);
  if (has(['spor', 'sport', 'bein', 'futbol'])) return Icons.sports_soccer;
  if (has(['haber', 'news'])) return Icons.newspaper;
  if (has(['film', 'movie', 'sinema', 'cinema', 'vod'])) return Icons.movie_outlined;
  if (has(['dizi', 'series'])) return Icons.tv;
  if (has(['cocuk', 'kids', 'cartoon', 'cizgi', 'animasyon'])) return Icons.child_care;
  if (has(['muzik', 'music'])) return Icons.music_note;
  if (has(['belgesel', 'document'])) return Icons.public;
  if (isTr) return Icons.flag_outlined;
  return Icons.folder_outlined;
}

/// Sunucu kategori logosu verdiyse onu, yoksa varsayılan simgeyi gösterir.
class CategoryIcon extends StatelessWidget {
  const CategoryIcon(this.cat, {super.key});
  final Category cat;

  @override
  Widget build(BuildContext context) {
    final url = cat.iconUrl;
    if (url != null && url.isNotEmpty) {
      return SizedBox(width: 28, height: 28, child: PosterImage(url, size: 28, fit: BoxFit.contain, icon: Icons.folder_outlined));
    }
    return Icon(iconForCategory(cat.name, isTr: cat.isTr), size: 24);
  }
}

/// "Şu an" + "Sırada" ve kısa ilerleme çubuğu. Yalnız ekrandaki satırlar için
/// (indeksli, 2 satırlık) tek sorgu çalışır.
class NowNextBar extends StatelessWidget {
  const NowNextBar({super.key, required this.repo, required this.item});
  final ContentRepo repo;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final id = item.epgId;
    if (id == null || id.isEmpty) return const SizedBox.shrink();
    final p = repo.nowNext(item.serverId, id);
    if (p.isEmpty) return const SizedBox.shrink();
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          p.length > 1 ? '${p[0].title}   ›   ${p[1].title}' : p[0].title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, color: TamgaUiTokens.textSecondary),
        ),
        const SizedBox(height: 3),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: p[0].progress(nowSec),
            minHeight: 3,
            color: Theme.of(context).colorScheme.primary,
            backgroundColor: Colors.white12,
          ),
        ),
      ],
    );
  }
}

Future<bool> confirm(BuildContext context, String message, {String action = 'Sil'}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Vazgeç')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(action)),
      ],
    ),
  );
  return ok ?? false;
}

void snack(BuildContext context, String msg) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

/// Tüm menü, arama, ayarlar, kayıtlar ve diyaloglarda ortak TV odak (highlight)
/// görünürlüğü sağlayan yüksek kontrastlı satır bileşeni.
class TamgaFocusableTile extends StatefulWidget {
  const TamgaFocusableTile({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.selected = false,
    this.autofocus = false,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
  final bool autofocus;
  final VoidCallback? onTap;

  @override
  State<TamgaFocusableTile> createState() => _TamgaFocusableTileState();
}

class _TamgaFocusableTileState extends State<TamgaFocusableTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final duration = reduceMotion ? Duration.zero : TamgaUiTokens.focusAnimation;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: AnimatedContainer(
        duration: duration,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: _focused
              ? TamgaUiTokens.focusAmber.withValues(alpha: .24)
              : widget.selected
                  ? accent.withValues(alpha: .20)
                  : theme.cardTheme.color ?? TamgaUiTokens.glassSurfaceFor(context),
          border: Border.all(
            color: _focused
                ? TamgaUiTokens.focusAmber
                : widget.selected
                    ? accent.withValues(alpha: .72)
                    : accent.withValues(alpha: .26),
            width: _focused ? 2.6 : 1.1,
          ),
          boxShadow: _focused
              ? [
                  BoxShadow(
                    color: TamgaUiTokens.focusAmber.withValues(alpha: .35),
                    blurRadius: 12,
                  ),
                ]
              : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            autofocus: widget.autofocus,
            borderRadius: BorderRadius.circular(12),
            onFocusChange: (focused) {
              if (!mounted) return;
              setState(() => _focused = focused);
              if (focused) {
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
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  if (widget.leading != null) ...[
                    IconTheme(
                      data: IconThemeData(
                        color: _focused ? TamgaUiTokens.focusAmber : accent,
                      ),
                      child: widget.leading!,
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontSize: 15,
                            fontWeight: _focused ? FontWeight.w800 : FontWeight.w600,
                          ),
                        ),
                        if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            widget.subtitle!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (widget.trailing != null) ...[
                    const SizedBox(width: 8),
                    widget.trailing!,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
