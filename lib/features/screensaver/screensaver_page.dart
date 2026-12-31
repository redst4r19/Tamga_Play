import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models.dart';
import '../../core/screen_keep_alive.dart';
import '../../core/tamga_themes.dart';
import '../../core/tamga_ui_tokens.dart';
import '../../core/util/series.dart';
import '../../data/api/xtream_client.dart';

typedef ScreensaverEntry = ({MediaItem item, String categoryName});

/// TR kodlu film ve dizilerin sinematik tanıtımını yapan dahili Tamga Cinema
/// Ekran Koruyucusu.
///
/// - 10 dk (ayarlanabilir) boyunca hiçbir şey izlenmiyorsa otomatik devreye girer.
/// - Canlı TV, Film veya Dizi izlenirken kesinlikle devreye girmez.
/// - `◀ ▶`: Önceki/sonraki TR film veya diziye geçer.
/// - `OK / Enter`: Görünen içeriğin detay sayfasını doğrudan açar.
/// - `Geri / ▲ / ▼ / Dokunma`: Anında ekran koruyucudan çıkıp kalınan yere döner.
class TamgaScreensaverPage extends StatefulWidget {
  const TamgaScreensaverPage({
    super.key,
    required this.entries,
    this.server,
    this.slideDuration = const Duration(seconds: 12),
    this.onOpenItem,
    this.onDismiss,
    this.fetchMetadata = true,
    this.keepAlive,
  });

  final List<ScreensaverEntry> entries;
  final Server? server;
  final Duration slideDuration;
  final void Function(MediaItem item)? onOpenItem;
  final VoidCallback? onDismiss;
  final bool fetchMetadata;
  final TamgaScreenKeepAlive? keepAlive;

  @override
  State<TamgaScreensaverPage> createState() => _TamgaScreensaverPageState();
}

class _TamgaScreensaverPageState extends State<TamgaScreensaverPage>
    with SingleTickerProviderStateMixin {
  late final String _keepAliveToken = 'tamga_screensaver_${identityHashCode(this)}';
  static const _monthsTr = [
    'Ocak',
    'Şubat',
    'Mart',
    'Nisan',
    'Mayıs',
    'Haziran',
    'Temmuz',
    'Ağustos',
    'Eylül',
    'Ekim',
    'Kasım',
    'Aralık',
  ];
  static const _daysTr = [
    'Pazartesi',
    'Salı',
    'Çarşamba',
    'Perşembe',
    'Cuma',
    'Cumartesi',
    'Pazar',
  ];

  final FocusNode _focus = FocusNode(debugLabel: 'tamga-screensaver');
  final Map<int, ContentDetail?> _detailCache = {};
  late final AnimationController _slideAnim;
  Timer? _clockTimer;
  DateTime _now = DateTime.now();
  int _index = 0;
  int _transitionSeq = 0;
  bool _closing = false;

  TamgaScreenKeepAlive get _keepAlive =>
      widget.keepAlive ?? TamgaScreenKeepAlive.instance;

  ScreensaverEntry? get _current =>
      widget.entries.isEmpty ? null : widget.entries[_index % widget.entries.length];

  @override
  void initState() {
    super.initState();
    _keepAlive.acquire(_keepAliveToken, isPlayback: false);
    _slideAnim = AnimationController(
      vsync: this,
      duration: widget.slideDuration,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted && widget.entries.length > 1) {
          _step(1);
        }
      });
    if (widget.entries.length > 1) {
      _slideAnim.forward();
    }
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
    _prefetchCurrentDetail();
  }

  @override
  void didUpdateWidget(covariant TamgaScreensaverPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.entries.isEmpty) {
      _index = 0;
      _slideAnim.stop();
    } else if (_index >= widget.entries.length) {
      _index = 0;
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _slideAnim.dispose();
    _focus.dispose();
    _keepAlive.release(_keepAliveToken);
    super.dispose();
  }

  void _step(int delta) {
    if (widget.entries.isEmpty) return;
    setState(() {
      _index = (_index + delta) % widget.entries.length;
      if (_index < 0) _index += widget.entries.length;
      _transitionSeq++;
    });
    _slideAnim
      ..reset()
      ..forward();
    _prefetchCurrentDetail();
  }

  void _prefetchCurrentDetail() {
    final cur = _current;
    final srv = widget.server;
    if (!widget.fetchMetadata ||
        cur == null ||
        srv == null ||
        srv.type != SourceType.xtream) {
      return;
    }
    final item = cur.item;
    if (_detailCache.containsKey(item.id)) return;
    _detailCache[item.id] = null; // Aynı öğe için çift istek atılmasın.
    unawaited(_loadXtreamDetail(srv, item));
  }

  Future<void> _loadXtreamDetail(Server srv, MediaItem item) async {
    try {
      final client = XtreamClient.of(srv);
      final ContentDetail detail;
      if (item.section == Section.movie) {
        detail = await client.movieInfo(item.extId).timeout(const Duration(seconds: 4));
      } else {
        final pair = await client
            .seriesInfo(item.extId)
            .timeout(const Duration(seconds: 4));
        detail = pair.$1;
      }
      _detailCache[item.id] = detail;
      if (mounted && _current?.item.id == item.id) {
        setState(() {});
      }
    } catch (_) {}
  }

  void _dismiss() {
    if (_closing || !mounted) return;
    _closing = true;
    if (widget.onDismiss != null) {
      widget.onDismiss!();
    } else {
      Navigator.of(context).pop();
    }
  }

  void _openCurrent() {
    final cur = _current;
    if (cur == null) {
      _dismiss();
      return;
    }
    if (_closing || !mounted) return;
    _closing = true;
    if (widget.onOpenItem != null) {
      widget.onOpenItem!(cur.item);
    } else {
      Navigator.of(context).pop(cur.item);
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.mediaFastForward) {
      if (widget.entries.length > 1) {
        _step(1);
        return KeyEventResult.handled;
      }
    }
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaRewind) {
      if (widget.entries.length > 1) {
        _step(-1);
        return KeyEventResult.handled;
      }
    }
    if (k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.space) {
      _openCurrent();
      return KeyEventResult.handled;
    }
    // Geri, Yukarı, Aşağı veya diğer herhangi bir tuş ekran koruyucudan anında çıkar.
    _dismiss();
    return KeyEventResult.handled;
  }

  String _fmtClock(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  String _fmtDate(DateTime d) =>
      '${d.day} ${_monthsTr[d.month - 1]} ${_daysTr[d.weekday - 1]}';

  String _displayTitle(MediaItem item) => item.section == Section.series
      ? (parseSeriesIdentity(item.name)?.title ?? item.name)
      : item.name;

  @override
  Widget build(BuildContext context) {
    final palette = currentTamgaPalette();
    final accent = palette.accent;
    final secondary = palette.effectiveSecondary;
    final cur = _current;
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 760;

    // OLED/QLED yanık koruması için her slaytta ±5 px hafif HUD kaydırması.
    final driftX = ((_index % 3) - 1) * 4.0;
    final driftY = (((_index ~/ 3) % 3) - 1) * 3.0;

    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _dismiss();
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Scaffold(
          backgroundColor: TamgaUiTokens.obsidianBg,
          body: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _dismiss,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 1. Tam ekran flu sinematik arka plan + Ken Burns hareketi
                AnimatedSwitcher(
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 850),
                  child: _backdropLayer(
                    key: ValueKey('bg-$_transitionSeq-${cur?.item.id ?? -1}'),
                    posterUrl: cur?.item.logo,
                    accent: accent,
                    secondary: secondary,
                    reduceMotion: reduceMotion,
                  ),
                ),

                // 2. Koyu sinematik vinyet ve çift renkli tema ışıması
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        TamgaUiTokens.obsidianBg.withValues(alpha: .74),
                        Color.alphaBlend(
                          secondary.withValues(alpha: .16),
                          TamgaUiTokens.obsidianBg,
                        ).withValues(alpha: .84),
                        TamgaUiTokens.obsidianBg.withValues(alpha: .94),
                      ],
                    ),
                  ),
                ),

                // 3. Üst bilgi şeridi: Tamga Player markası + Canlı Saat & Tarih
                SafeArea(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      28 + driftX,
                      18 + driftY,
                      28 - driftX,
                      18,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _topAmbientBar(palette, accent),
                        const SizedBox(height: 16),
                        Expanded(
                          child: cur == null
                              ? _ambientFallbackBody(palette, accent, secondary)
                              : AnimatedSwitcher(
                                  duration: reduceMotion
                                      ? Duration.zero
                                      : const Duration(milliseconds: 650),
                                  child: _heroShowcase(
                                    key: ValueKey('hero-$_transitionSeq-${cur.item.id}'),
                                    entry: cur,
                                    accent: accent,
                                    secondary: secondary,
                                    wide: wide,
                                  ),
                                ),
                        ),
                        const SizedBox(height: 14),
                        if (cur != null) _bottomFilmstripBar(accent, wide),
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

  Widget _backdropLayer({
    required Key key,
    required String? posterUrl,
    required Color accent,
    required Color secondary,
    required bool reduceMotion,
  }) {
    Widget art;
    if (posterUrl != null && posterUrl.isNotEmpty) {
      art = Image.network(
        posterUrl,
        fit: BoxFit.cover,
        cacheWidth: 480,
        errorBuilder: (_, __, ___) => _brandFallbackBackdrop(accent, secondary),
      );
    } else {
      art = _brandFallbackBackdrop(accent, secondary);
    }
    final blurred = ImageFiltered(
      imageFilter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
      child: Opacity(opacity: 0.44, child: art),
    );
    final expanded = SizedBox.expand(child: blurred);
    if (reduceMotion) return KeyedSubtree(key: key, child: expanded);
    return KeyedSubtree(
      key: key,
      child: AnimatedBuilder(
        animation: _slideAnim,
        builder: (context, child) {
          final scale = 1.02 + (_slideAnim.value * 0.06);
          return Transform.scale(scale: scale, child: child);
        },
        child: expanded,
      ),
    );
  }

  Widget _brandFallbackBackdrop(Color accent, Color secondary) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(-0.3, -0.4),
            radius: 1.3,
            colors: [
              accent.withValues(alpha: .32),
              secondary.withValues(alpha: .20),
              TamgaUiTokens.obsidianBg,
            ],
          ),
        ),
      );

  Widget _topAmbientBar(TamgaPalette palette, Color accent) {
    final emblem = palette.isPremiumCollection ? palette.emblemAssetPath : null;
    return Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.asset(
            'assets/tamga_brand.jpg',
            width: 34,
            height: 34,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) =>
                Icon(Icons.play_circle_fill, size: 32, color: accent),
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'TAMGA PLAYER',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: TamgaUiTokens.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 2.2,
                ),
              ),
              Text(
                'TR Sinema & Dizi Vitrini',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: accent.withValues(alpha: .90),
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        if (emblem != null) ...[
          const SizedBox(width: 12),
          Opacity(
            opacity: 0.85,
            child: Image.asset(
              emblem,
              width: 30,
              height: 30,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const SizedBox.shrink(),
            ),
          ),
        ],
        const Spacer(),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              _fmtClock(_now),
              key: const Key('screensaver-clock'),
              style: const TextStyle(
                color: TamgaUiTokens.textPrimary,
                fontSize: 30,
                fontWeight: FontWeight.w800,
                height: 1.0,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 3),
            Text(
              _fmtDate(_now),
              style: const TextStyle(
                color: TamgaUiTokens.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _heroShowcase({
    required Key key,
    required ScreensaverEntry entry,
    required Color accent,
    required Color secondary,
    required bool wide,
  }) {
    final item = entry.item;
    final detail = _detailCache[item.id];
    final title = _displayTitle(item);
    final isSeries = item.section == Section.series;
    final plot = detail?.plot?.trim();
    final metaParts = <String>[
      if (detail?.year != null && detail!.year!.isNotEmpty) detail.year!,
      if (detail?.genre != null && detail!.genre!.isNotEmpty) detail.genre!,
      if (item.rating > 0) '★ ${item.rating.toStringAsFixed(1)}',
    ];

    final posterCard = AspectRatio(
      aspectRatio: 2 / 3,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: accent.withValues(alpha: .55), width: 2),
          boxShadow: [
            BoxShadow(
              color: accent.withValues(alpha: .28),
              blurRadius: 28,
              spreadRadius: 2,
            ),
            BoxShadow(
              color: Colors.black.withValues(alpha: .65),
              blurRadius: 24,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: item.logo != null && item.logo!.isNotEmpty
              ? Image.network(
                  item.logo!,
                  fit: BoxFit.cover,
                  cacheWidth: 360,
                  errorBuilder: (_, __, ___) => _posterPlaceholder(accent, isSeries),
                )
              : _posterPlaceholder(accent, isSeries),
        ),
      ),
    );

    final infoColumn = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _pill(
              isSeries ? 'TR DİZİ' : 'TR FİLM',
              bg: accent.withValues(alpha: .24),
              border: accent,
              fg: accent,
            ),
            _pill(
              entry.categoryName,
              bg: secondary.withValues(alpha: .22),
              border: secondary.withValues(alpha: .70),
              fg: TamgaUiTokens.textPrimary,
            ),
            if (item.rating > 0)
              _pill(
                '★ ${item.rating.toStringAsFixed(1)}',
                bg: TamgaUiTokens.focusAmber.withValues(alpha: .20),
                border: TamgaUiTokens.focusAmber,
                fg: TamgaUiTokens.focusAmber,
              ),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          title,
          key: const Key('screensaver-title'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: TamgaUiTokens.textPrimary,
            fontSize: wide ? 36 : 24,
            fontWeight: FontWeight.w900,
            height: 1.15,
            shadows: [
              Shadow(color: Colors.black.withValues(alpha: .75), blurRadius: 16),
            ],
          ),
        ),
        if (metaParts.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            metaParts.join('  •  '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: accent.withValues(alpha: .92),
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
        const SizedBox(height: 12),
        Text(
          (plot != null && plot.isNotEmpty)
              ? plot
              : (isSeries
                  ? 'Sezon ve bölümleri keşfetmek için kumandadan OK tuşuna basın.'
                  : 'Filmi hemen inceleyip izlemeye başlamak için kumandadan OK tuşuna basın.'),
          maxLines: wide ? 4 : 3,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Color(0xFFE2E8F0),
            fontSize: 15,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 18),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            GestureDetector(
              onTap: _openCurrent,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(
                  color: TamgaUiTokens.focusAmber,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: TamgaUiTokens.focusAmber.withValues(alpha: .40),
                      blurRadius: 14,
                    ),
                  ],
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.play_arrow_rounded, color: Colors.black, size: 20),
                    SizedBox(width: 6),
                    Text(
                      'OK: İncele ve İzle',
                      style: TextStyle(
                        color: Colors.black,
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Text(
              '◀ ▶ Değiştir  •  Geri: Kapat',
              style: TextStyle(
                color: TamgaUiTokens.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ],
    );

    return KeyedSubtree(
      key: key,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxH = constraints.maxHeight.isFinite ? constraints.maxHeight : 340.0;
          final posterHeight =
              (maxH * (wide ? 0.84 : 0.76)).clamp(0.0, wide ? 300.0 : 200.0).toDouble();
          return Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: wide ? 1120 : 760),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(height: posterHeight, child: posterCard),
                  SizedBox(width: wide ? 36 : 18),
                  Expanded(
                    child: SingleChildScrollView(
                      child: infoColumn,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _posterPlaceholder(Color accent, bool isSeries) => Container(
        color: TamgaUiTokens.glassSurfaceStrong,
        child: Center(
          child: Icon(
            isSeries ? Icons.tv : Icons.movie_outlined,
            size: 64,
            color: accent.withValues(alpha: .75),
          ),
        ),
      );

  Widget _pill(
    String text, {
    required Color bg,
    required Color border,
    required Color fg,
  }) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: border, width: 1.2),
        ),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: fg,
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: .4,
          ),
        ),
      );

  Widget _bottomFilmstripBar(Color accent, bool wide) {
    final total = widget.entries.length;
    final previewCount = wide ? 5 : 3;
    final upcoming = <int>[
      for (var offset = 0; offset < previewCount && offset < total; offset++)
        (_index + offset) % total,
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (total > 1)
          AnimatedBuilder(
            animation: _slideAnim,
            builder: (context, _) => ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: _slideAnim.value,
                minHeight: 3,
                color: accent,
                backgroundColor: Colors.white12,
              ),
            ),
          ),
        const SizedBox(height: 10),
        Row(
          children: [
            Text(
              '${_index + 1} / $total',
              style: const TextStyle(
                color: TamgaUiTokens.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: SizedBox(
                height: 58,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: upcoming.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 10),
                  itemBuilder: (context, idx) {
                    final targetIdx = upcoming[idx];
                    final entry = widget.entries[targetIdx];
                    final isCurrent = idx == 0;
                    return GestureDetector(
                      onTap: () {
                        if (isCurrent) {
                          _openCurrent();
                        } else {
                          setState(() {
                            _index = targetIdx;
                            _transitionSeq++;
                          });
                          _slideAnim
                            ..reset()
                            ..forward();
                          _prefetchCurrentDetail();
                        }
                      },
                      child: Container(
                        width: wide ? 185 : 140,
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        decoration: BoxDecoration(
                          color: isCurrent
                              ? accent.withValues(alpha: .22)
                              : Colors.white.withValues(alpha: .06),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isCurrent
                                ? TamgaUiTokens.focusAmber
                                : Colors.white12,
                            width: isCurrent ? 1.8 : 1,
                          ),
                        ),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: SizedBox(
                                width: 28,
                                height: 38,
                                child: entry.item.logo != null &&
                                        entry.item.logo!.isNotEmpty
                                    ? Image.network(
                                        entry.item.logo!,
                                        fit: BoxFit.cover,
                                        cacheWidth: 96,
                                        errorBuilder: (_, __, ___) =>
                                            const Icon(Icons.movie, size: 16),
                                      )
                                    : const Icon(Icons.movie, size: 16),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _displayTitle(entry.item),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: isCurrent
                                      ? TamgaUiTokens.textPrimary
                                      : TamgaUiTokens.textSecondary,
                                  fontSize: 11,
                                  fontWeight: isCurrent
                                      ? FontWeight.w800
                                      : FontWeight.w500,
                                  height: 1.15,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _ambientFallbackBody(
    TamgaPalette palette,
    Color accent,
    Color secondary,
  ) =>
      Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 148,
                height: 148,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(colors: [accent, secondary]),
                  boxShadow: [
                    BoxShadow(color: accent.withValues(alpha: .35), blurRadius: 32),
                  ],
                ),
                child: ClipOval(
                  child: Image.asset(
                    'assets/tamga_brand.jpg',
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        Icon(Icons.play_circle_fill, size: 72, color: accent),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              const Text(
                'Tamga Player Ekran Koruyucusu',
                style: TextStyle(
                  color: TamgaUiTokens.textPrimary,
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'TR film ve dizi tanıtımları için bir IPTV sağlayıcısı senkronize edin.\nÇıkmak için herhangi bir tuşa basın.',
                textAlign: TextAlign.center,
                style: TextStyle(color: TamgaUiTokens.textSecondary, fontSize: 13),
              ),
            ],
          ),
        ),
      );
}
