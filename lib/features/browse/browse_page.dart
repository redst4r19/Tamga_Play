import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart' as media3;

import '../../core/device_profile.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/settings.dart';
import '../../core/util/back_key_latch.dart';
import '../../core/util/live_preview.dart';
import '../../core/util/browse_initial_selection.dart';
import '../../core/util/series.dart';
import '../../data/content_repository.dart';
import '../../data/net.dart';
import '../../data/paged_source.dart';
import '../categories/category_manager_page.dart';
import '../common/cinema.dart';
import '../common/pin_dialog.dart';
import '../common/widgets.dart';
import '../detail/detail_page.dart';
import '../player/launch.dart';
import '../player/play_queue.dart';
import '../search/search_page.dart';
import 'live_preview_layout.dart';

/// Rayda gösterilen satır: gerçek kategori ya da sanal liste.
class RailEntry {
  const RailEntry(this.label, this.icon, this.spec, {this.cat});
  final String label;
  final IconData? icon;
  final ListSpec spec;
  final Category? cat;
}

/// Canlı TV / Dizi / Film / Yerel Medya için ortak gezinme ekranı:
/// solda kategori rayı (geniş ekranda kalıcı, dar ekranda çekmece), sağda sanal listelenen içerik.
class BrowsePage extends ConsumerStatefulWidget {
  const BrowsePage({
    super.key,
    required this.server,
    required this.section,
    this.initialListKind,
  });
  final Server server;
  final Section section;
  final ListKind? initialListKind;
  @override
  ConsumerState<BrowsePage> createState() => _State();
}

class _State extends ConsumerState<BrowsePage> {
  late final ContentRepo repo = ref.read(repoProvider);
  late final PinService pin = ref.read(pinProvider);
  late final SettingsStore prefs = ref.read(settingsProvider);
  String get _lastCategoryKey => 'last_category_${server.id}_${section.name}';
  late List<RailEntry> rail;
  int sel = 0;
  late PagedSource src;
  final picked = <int, MediaItem>{}; // Favoriler/Son izlenenler'de çoklu seçim
  late final Future<void> _deviceReady;
  bool _isAndroidTv = false, _previewFullscreen = false, _previewLoading = false;
  final _previewBackKeyLatch = BackKeyLatch();
  MediaItem? _previewItem;
  String? _previewError;
  media3.VideoPlayerController? _previewController;
  int _previewGeneration = 0;
  final ScrollController _contentScroll = ScrollController(keepScrollOffset: false);
  String? _rememberedFocusExtId;

  Server get server => widget.server;
  Section get section => widget.section;
  bool get _isList => section == Section.live || section == Section.local;
  bool get _canPick =>
      src.spec.kind == ListKind.favorites || src.spec.kind == ListKind.history;
  bool _selectionMode = false;

  String get _focusScope {
    final spec = rail[sel].spec;
    return 'browse_${spec.serverId}_${spec.section.name}_${spec.kind.name}_${spec.categoryId ?? 0}';
  }

  void _loadFocusMemory() {
    _rememberedFocusExtId = prefs.focusedItem(_focusScope);
  }

  void _restoreContentPosition() {
    final offset = prefs.scrollOffset(_focusScope);
    if (offset == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_contentScroll.hasClients) return;
      final position = _contentScroll.position;
      _contentScroll.jumpTo(
        offset.clamp(0.0, position.maxScrollExtent).toDouble(),
      );
    });
  }

  void _rememberFocusedItem(MediaItem item) {
    _rememberedFocusExtId = item.extId;
    prefs.rememberPosition(
      _focusScope,
      itemId: item.extId,
      offset: _contentScroll.hasClients ? _contentScroll.offset : 0,
    );
  }

  @override
  void initState() {
    super.initState();
    _reload(first: true);
    _deviceReady = _detectAndroidTv();
  }

  Future<void> _detectAndroidTv() async {
    final isTv = await isAndroidTvDevice();
    if (mounted) setState(() => _isAndroidTv = isTv);
  }

  List<RailEntry> _buildRail() {
    final sv = server.id;
    final out = <RailEntry>[
      RailEntry('Favoriler', Icons.star_outline, ListSpec(sv, section, ListKind.favorites)),
      RailEntry('Son izlenenler', Icons.history, ListSpec(sv, section, ListKind.history)),
      if (section == Section.movie || section == Section.series)
        RailEntry('İzlemeye devam et', Icons.play_circle_outline, ListSpec(sv, section, ListKind.continueWatching)),
      if (section == Section.movie || section == Section.series) ...[
        RailEntry('Yerel Tamga Trendleri', Icons.local_fire_department_outlined, ListSpec(sv, section, ListKind.trends)),
        RailEntry('Son eklenenler', Icons.new_releases_outlined, ListSpec(sv, section, ListKind.recent)),
      ],
    ];
    for (final c in repo.categories(sv, section)) {
      out.add(RailEntry(c.name, null, ListSpec(sv, section, ListKind.category, c.id), cat: c));
      if (section == Section.movie || section == Section.series) {
        out
          ..add(RailEntry(
            '  ${c.name} • Son eklenenler',
            Icons.new_releases_outlined,
            ListSpec(sv, section, ListKind.categoryRecent, c.id),
            cat: c,
          ))
          ..add(RailEntry(
            '  ${c.name} • Yerel Tamga Trendleri',
            Icons.local_fire_department_outlined,
            ListSpec(sv, section, ListKind.categoryTrends, c.id),
            cat: c,
          ));
      }
    }
    return out;
  }

  void _reload({bool first = false}) {
    rail = _buildRail();
    if (first) {
      final requested = widget.initialListKind == null
          ? -1
          : rail.indexWhere((e) => e.spec.kind == widget.initialListKind);
      // İlk açılışta kilitsiz ilk gerçek kategoriyi seç (TR kategorileri en başta gelir).
      final i = rail.indexWhere((e) => e.cat != null && !e.cat!.locked);
      final last = prefs.read(_lastCategoryKey);
      final remembered = rail.indexWhere((e) => e.cat?.extId == last && !(e.cat?.locked ?? false));
      sel = browseInitialSelection(
        requested: requested,
        remembered: remembered,
        firstAvailable: i,
      );
    } else {
      sel = math.min(sel, rail.length - 1);
    }
    src = PagedSource(repo, rail[sel].spec);
    _loadFocusMemory();
    picked.clear();
    _selectionMode = false;
  }

  Future<void> _select(int i) async {
    final c = rail[i].cat;
    if (c != null && c.locked && pin.isSet && !pin.isUnlocked(c.id)) {
      if (!await askPin(context, pin, title: 'Kilitli kategori')) return;
      pin.markUnlocked(c.id);
    }
    if (!mounted) return;
    setState(() {
      sel = i;
      if (c != null) prefs.write(_lastCategoryKey, c.extId);
      src = PagedSource(repo, rail[i].spec);
      picked.clear();
      _loadFocusMemory();
    });
    _restoreContentPosition();
  }

  Future<void> _open(MediaItem it, int i) async {
    if (_selectionMode || picked.isNotEmpty) {
      _toggle(it);
      return;
    }
    if (_isList) {
      if (section == Section.live && Platform.isAndroid) {
        await _deviceReady;
        if (_isAndroidTv) {
          if (shouldEnterLivePreviewFullscreen(
            previewItemId: _previewItem?.id,
            activatedItemId: it.id,
            previewReadyOrLoading: _previewController != null || _previewLoading,
          )) {
            setState(() => _previewFullscreen = true);
            return;
          }
          await _previewLiveChannel(it);
          return;
        }
      }
      final q = PagedQueue(src, server, ref.read(settingsProvider).liveFormat);
      await launchPlayer(context, repo, q, i);
      if (mounted) setState(() {});
    } else {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => DetailPage(server: server, item: it)),
      );
      if (mounted) setState(() => src.refresh());
    }
  }

  Future<void> _previewLiveChannel(MediaItem item) async {
    if (_previewItem?.id == item.id && _previewController != null) return;
    final generation = ++_previewGeneration;
    final previous = _previewController;
    _previewController = null;
    if (mounted) {
      setState(() {
        _previewItem = item;
        _previewLoading = true;
        _previewError = null;
      });
    }
    await previous?.dispose();
    if (!mounted || generation != _previewGeneration) return;

    final entry = PlayEntry.fromItem(
      server,
      item,
      liveFmt: prefs.liveFormat,
    );
    if (entry.url.isEmpty) {
      setState(() {
        _previewLoading = false;
        _previewError = 'Bu kanalın oynatma adresi yok.';
      });
      return;
    }
    media3.VideoPlayerController? controller;
    try {
      final created = media3.VideoPlayerController.networkUrl(
        Uri.parse(entry.url),
        httpHeaders: {
          ...entry.httpHeaders,
          if (!entry.httpHeaders.keys.any((key) => key.toLowerCase() == 'user-agent'))
            'User-Agent': kUserAgent,
        },
        viewType: media3.VideoViewType.platformView,
      );
      controller = created;
      _previewController = created;
      await created.initialize().timeout(const Duration(seconds: 20));
      if (!mounted || generation != _previewGeneration) {
        await created.dispose();
        return;
      }
      await created.play();
      if (mounted && generation == _previewGeneration) {
        setState(() => _previewLoading = false);
      }
    } catch (_) {
      await controller?.dispose();
      if (mounted && generation == _previewGeneration) {
        setState(() {
          _previewController = null;
          _previewLoading = false;
          _previewError = 'Kanal önizlemesi başlatılamadı.';
        });
      }
    }
  }

  Widget _previewVideo() {
    final controller = _previewController;
    if (controller == null || !controller.value.isInitialized) {
      return Center(
        child: _previewLoading
            ? const CircularProgressIndicator()
            : Text(
                _previewError ?? 'Önizleme için bir kanal seçin.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white),
              ),
      );
    }
    return ClipRect(
      child: Center(
        child: AspectRatio(
          aspectRatio: controller.value.aspectRatio > 0
              ? controller.value.aspectRatio
              : 16 / 9,
          child: media3.VideoPlayer(controller),
        ),
      ),
    );
  }

  Widget _livePreviewPane() {
    final controller = _previewController;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(12),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: _previewVideo(),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              PosterImage(
                _previewItem?.logo,
                size: 44,
                fit: BoxFit.contain,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _previewItem?.name ?? 'Canlı TV önizlemesi',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (_previewItem case final item?)
                      NowNextBar(repo: repo, item: item),
                  ],
                ),
              ),
            ],
          ),
          Row(
            children: [
              _previewPlayPause(controller),
              const Spacer(),
              FilledButton.tonalIcon(
                onPressed: controller == null
                    ? null
                    : () => setState(() => _previewFullscreen = true),
                icon: const Icon(Icons.fullscreen),
                label: const Text('Tam ekran'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _compactLivePreviewPane() {
    return Padding(
      padding: const EdgeInsets.all(6),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            _previewVideo(),
            if (_previewItem != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ColoredBox(
                  color: Colors.black87,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Text(
                      _previewItem!.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _previewFullscreenView() {
    final controller = _previewController;
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _previewVideo(),
          Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              top: false,
              child: Container(
                margin: const EdgeInsets.all(16),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .82),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    IconButton(
                      autofocus: true,
                      tooltip: 'Listeye dön',
                      onPressed: _leavePreviewFullscreen,
                      icon: const Icon(Icons.fullscreen_exit, color: Colors.white),
                    ),
                    Expanded(
                      child: Text(
                        _previewItem?.name ?? 'Canlı TV',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                    _previewPlayPause(controller, color: Colors.white),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _previewPlayPause(media3.VideoPlayerController? controller,
      {Color? color}) {
    if (controller == null) {
      return IconButton(
        tooltip: 'Oynat',
        onPressed: null,
        icon: Icon(Icons.play_arrow, color: color),
      );
    }
    return ValueListenableBuilder<media3.VideoPlayerValue>(
      valueListenable: controller,
      builder: (context, value, _) => IconButton(
        tooltip: value.isPlaying ? 'Duraklat' : 'Oynat',
        onPressed: () => value.isPlaying ? controller.pause() : controller.play(),
        icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow, color: color),
      ),
    );
  }

  KeyEventResult _onPreviewFullscreenKey(FocusNode _, KeyEvent event) {
    final isBack = event.logicalKey == LogicalKeyboardKey.escape ||
        event.logicalKey == LogicalKeyboardKey.goBack;
    if (event is KeyUpEvent) {
      if (isBack) _previewBackKeyLatch.release();
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent && isBack) return KeyEventResult.handled;
    if (event is KeyDownEvent && isBack) {
      if (!_previewBackKeyLatch.acceptDown()) return KeyEventResult.handled;
      _leavePreviewFullscreen();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _leavePreviewFullscreen() {
    setState(() {
      _previewFullscreen = false;
      _rememberedFocusExtId = _previewItem?.extId;
    });
    _restoreContentPosition();
  }

  void _toggle(MediaItem it) =>
      setState(() => picked.containsKey(it.id) ? picked.remove(it.id) : picked[it.id] = it);

  void _fav(MediaItem it) => setState(() {
        repo.toggleFav(it);
        if (src.spec.kind == ListKind.favorites) src.refresh();
      });

  Future<void> _deleteSelected() async {
    repo.removeFromList(src.spec.kind, picked.values);
    setState(() {
      src.refresh();
      picked.clear();
    });
  }

  Future<void> _clearAll() async {
    if (!await confirm(context, 'Bu listedeki tüm öğeler temizlensin mi?', action: 'Temizle')) return;
    repo.clearList(src.spec);
    setState(src.refresh);
  }

  Future<void> _addLocal(String how) async {
    if (how == 'files') {
      final r = await FilePicker.platform.pickFiles(allowMultiple: true, type: FileType.any);
      if (r != null) repo.addLocalFiles(r.paths.whereType<String>());
    } else {
      final dir = await FilePicker.platform.getDirectoryPath();
      if (dir != null) await repo.addLocalFolder(dir);
    }
    if (mounted) setState(_reload);
  }

  PreferredSizeWidget _appBar() {
    if (picked.isNotEmpty) {
      return AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => setState(() {
            picked.clear();
            _selectionMode = false;
          }),
        ),
        title: Text('${picked.length} seçildi'),
        actions: [
          IconButton(tooltip: 'Seçilenleri sil', icon: const Icon(Icons.delete_outline), onPressed: _deleteSelected),
        ],
      );
    }
    return AppBar(
      title: Text('${section.label} • ${rail[sel].label}', overflow: TextOverflow.ellipsis),
      actions: [
        IconButton(
          tooltip: 'Ara',
          icon: const Icon(Icons.search),
          onPressed: () => Navigator.push(
              context, MaterialPageRoute<void>(builder: (_) => SearchPage(server: server))),
        ),
        if (_canPick)
          IconButton(
            tooltip: _selectionMode ? 'Seçim modunu kapat' : 'Öğe seç',
            icon: Icon(_selectionMode ? Icons.check_box : Icons.check_box_outline_blank),
            onPressed: () => setState(() {
              _selectionMode = !_selectionMode;
              if (!_selectionMode) picked.clear();
            }),
          ),
        if (_canPick && src.total > 0)
          IconButton(tooltip: 'Tümünü temizle', icon: const Icon(Icons.delete_sweep_outlined), onPressed: _clearAll),
        if (section == Section.local)
          PopupMenuButton<String>(
            tooltip: 'Ekle',
            icon: const Icon(Icons.add),
            onSelected: _addLocal,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'files', child: Text('Dosya ekle')),
              PopupMenuItem(value: 'folder', child: Text('Klasör ekle')),
            ],
          ),
        IconButton(
          tooltip: 'Kategorileri düzenle',
          icon: const Icon(Icons.reorder),
          onPressed: () async {
            await Navigator.push(
                context,
                MaterialPageRoute<void>(
                    builder: (_) => CategoryManagerPage(server: server, section: section)));
            if (mounted) setState(_reload);
          },
        ),
      ],
    );
  }

  Widget _railView({required bool inDrawer}) => ListView.builder(
        itemCount: rail.length,
        itemBuilder: (c, i) {
          final e = rail[i];
          return ListTile(
            dense: true,
            selected: i == sel,
            leading: e.cat != null ? CategoryIcon(e.cat!) : Icon(e.icon),
            title: Text(e.label, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: (e.cat?.locked ?? false) ? const Icon(Icons.lock_outline, size: 16) : null,
            onTap: () {
              if (inDrawer) Navigator.pop(context);
              _select(i);
            },
          );
        },
      );

  Widget _row(MediaItem it, int i) {
    final on = picked.containsKey(it.id);
    final row = ListTile(
      selected: on,
      leading: SizedBox(
        width: 44,
        height: 44,
        child: PosterImage(it.logo, size: 44, fit: BoxFit.contain),
      ),
      title: Text(
        section == Section.series ? (parseSeriesIdentity(it.name)?.title ?? it.name) : it.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: section == Section.live
          ? NowNextBar(repo: repo, item: it)
          : _nextEpisodeText(it),
      trailing: Icon(
        repo.isFav(it) ? Icons.star : Icons.star_border,
        color: repo.isFav(it) ? Colors.amber : null,
      ),
    );
    return TamgaActionCard(
      key: ValueKey('media-${it.id}'),
      autofocus: _rememberedFocusExtId == it.extId,
      onFocused: () => _rememberFocusedItem(it),
      semanticLabel: '${it.name}, ${repo.isFav(it) ? 'favori' : 'favoriye eklenebilir'}',
      onActivate: () => _open(it, i),
      onLongActivate: () => _fav(it),
      child: row,
    );
  }

  Widget? _nextEpisodeText(MediaItem it) {
    if (src.spec.kind != ListKind.continueWatching || section != Section.series) {
      return null;
    }
    final next = repo.nextEpisode(it);
    if (next == null) return null;
    return Text('Sonraki: ${next.label}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall);
  }

  Widget _poster(MediaItem it, int i) {
    final fav = repo.isFav(it);
    final on = picked.containsKey(it.id);
    return TamgaActionCard(
      key: ValueKey('media-${it.id}'),
      autofocus: _rememberedFocusExtId == it.extId,
      onFocused: () => _rememberFocusedItem(it),
      semanticLabel: '${it.name}, ${fav ? 'favori' : 'favoriye eklenebilir'}',
      onActivate: () => _open(it, i),
      onLongActivate: () => _fav(it),
      child: Container(
        decoration: BoxDecoration(
          border: on ? Border.all(color: Theme.of(context).colorScheme.primary, width: 3) : null,
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: Stack(fit: StackFit.expand, children: [
              PosterImage(it.logo, icon: Icons.movie_outlined),
              Positioned(
                top: 0,
                right: 0,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(
                    fav ? Icons.star : Icons.star_border,
                    color: fav ? Colors.amber : Colors.white,
                    size: 20,
                  ),
                ),
              ),
            ]),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
            color: Theme.of(context).colorScheme.surface.withValues(alpha: .92),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  section == Section.series
                      ? (parseSeriesIdentity(it.name)?.title ?? it.name)
                      : it.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                if (_nextEpisodeText(it) case final next?) next,
              ],
            ),
          ),
        ]),
      ),
    );
  }

  Widget _content() {
    if (src.total == 0) {
      return const Center(child: Text('Bu listede içerik yok.'));
    }
    if (_isList) {
      return ListView.builder(
        key: PageStorageKey<String>(_focusScope),
        controller: _contentScroll,
        itemCount: src.total,
        itemExtent: 72, // sabit yükseklik: kaydırma ve yerleşim hesabı ucuz
        itemBuilder: (c, i) {
          final it = src.at(i);
          return it == null ? const SizedBox() : _row(it, i);
        },
      );
    }
    return GridView.builder(
      key: PageStorageKey<String>(_focusScope),
      controller: _contentScroll,
      padding: const EdgeInsets.all(8),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 150,
        childAspectRatio: 0.58,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
      ),
      itemCount: src.total,
      itemBuilder: (c, i) {
        final it = src.at(i);
        return it == null ? const SizedBox() : _poster(it, i);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final showPreviewPane = section == Section.live && _isAndroidTv;
    return Scaffold(
      appBar: _previewFullscreen ? null : _appBar(),
      drawer: wide || _previewFullscreen
          ? null
          : Drawer(child: SafeArea(child: _railView(inDrawer: true))),
      body: CinemaBackdrop(
       child: PopScope<void>(
        canPop: !_previewFullscreen,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _previewFullscreen) {
            _leavePreviewFullscreen();
          }
        },
        child: _previewFullscreen
            ? Focus(
                autofocus: true,
                onKeyEvent: _onPreviewFullscreenKey,
                child: _previewFullscreenView(),
              )
            : wide
                ? Row(children: [
                    SizedBox(width: 250, child: _railView(inDrawer: false)),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: showPreviewPane
                          ? Row(children: [
                              Expanded(flex: 6, child: _content()),
                              const VerticalDivider(width: 1),
                              Expanded(flex: 4, child: _livePreviewPane()),
                            ])
                          : _content(),
                    ),
                  ])
                : showPreviewPane
                    ? LivePreviewLayout(
                        channels: _content(),
                        preview: _compactLivePreviewPane(),
                      )
                    : _content(),
       ),
      ),
    );
  }

  @override
  void dispose() {
    _previewGeneration++;
    final controller = _previewController;
    if (controller != null) unawaited(controller.dispose());
    _contentScroll.dispose();
    super.dispose();
  }
}
