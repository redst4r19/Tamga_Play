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
import '../../core/screen_keep_alive.dart';
import '../../core/settings.dart';
import '../../core/tamga_themes.dart';
import '../../core/tamga_ui_tokens.dart';
import '../../core/util/back_key_latch.dart';
import '../../core/util/controls_hide_timer.dart';
import '../../core/util/live_preview.dart';
import '../../core/util/browse_initial_selection.dart';
import '../../core/util/series.dart';
import '../../core/util/text.dart';
import '../../data/api/xtream_client.dart';
import '../../data/content_repository.dart';
import '../../data/net.dart';
import '../../data/paged_source.dart';
import '../categories/category_manager_page.dart';
import '../common/cinema.dart';
import '../common/pin_dialog.dart';
import '../common/widgets.dart';
import '../detail/detail_page.dart';
import '../dvr/dvr_dialogs.dart';
import '../dvr/recordings_page.dart';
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
  bool _isAndroidTv = false,
      _previewFullscreen = false,
      _previewFullscreenControls = true,
      _previewQuickBanner = false,
      _previewLoading = false,
      _shortEpgLoading = false,
      _showPreviewTechInfo = false;
  final _previewBackKeyLatch = BackKeyLatch();
  late final ControlsHideTimer _previewHide = ControlsHideTimer(
    () {
      if (mounted && _previewFullscreen) {
        setState(() => _previewFullscreenControls = false);
        _previewFullscreenFocus.requestFocus();
      }
    },
    timeoutProvider: () => Duration(seconds: prefs.controlsHideSeconds),
  );
  Timer? _previewQuickBannerTimer;
  bool _recentFullscreenExit = false;
  Timer? _fullscreenExitTimer;
  final FocusNode _previewFullscreenFocus = FocusNode(debugLabel: 'preview-fullscreen');
  final FocusNode _previewReturnFocus = FocusNode(debugLabel: 'preview-return-btn');
  final FocusNode _previewTopBackFocus = FocusNode(debugLabel: 'preview-top-back');
  final Map<String, List<EpgProgram>> _shortEpgCache = {};
  String? _activePreviewRecId;
  MediaItem? _previewItem;
  int? _previewIndex;
  String? _previewError;
  media3.VideoPlayerController? _previewController;
  final GlobalKey _previewPlayerKey = GlobalKey();
  int _previewGeneration = 0;
  final ScrollController _contentScroll = ScrollController(keepScrollOffset: false);
  String? _rememberedFocusExtId;

  Server get server => widget.server;
  Section get section => widget.section;
  bool get _isList => section == Section.live || section == Section.local;
  bool get _canPick =>
      src.spec.kind == ListKind.favorites ||
      src.spec.kind == ListKind.history ||
      src.spec.kind == ListKind.continueWatching;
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
      if (section == Section.movie || section == Section.series)
        RailEntry('İzlemeye devam et', Icons.play_circle_outline, ListSpec(sv, section, ListKind.continueWatching))
      else
        RailEntry('Son izlenenler', Icons.history, ListSpec(sv, section, ListKind.history)),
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

  int _findInitialCategoryIndex() {
    final requested = widget.initialListKind == null
        ? -1
        : rail.indexWhere((e) => e.spec.kind == widget.initialListKind);
    final last = prefs.read(_lastCategoryKey);
    final remembered = rail.indexWhere(
      (e) =>
          e.cat?.extId == last &&
          e.spec.kind == ListKind.category &&
          !(e.cat?.locked ?? false),
    );
    // Önce varsa TR kodlu ilk kilitsiz kategori, yoksa ilk kilitsiz gerçek kategori.
    final firstTr = rail.indexWhere(
      (e) =>
          e.cat != null &&
          !e.cat!.locked &&
          e.spec.kind == ListKind.category &&
          (e.cat!.isTr || looksTurkish(e.cat!.name)),
    );
    final firstUnlocked = rail.indexWhere(
      (e) =>
          e.cat != null &&
          !e.cat!.locked &&
          e.spec.kind == ListKind.category,
    );
    return browseInitialSelection(
      requested: requested,
      remembered: remembered,
      firstAvailable: firstTr >= 0 ? firstTr : firstUnlocked,
    );
  }

  void _reload({bool first = false}) {
    rail = _buildRail();
    if (first) {
      sel = _findInitialCategoryIndex();
    } else {
      sel = math.min(sel, rail.length - 1);
      // Eğer başlangıçta kategoriler boş olduğu için Favoriler'de kaldıysa
      // ve artık gerçek kategoriler geldiyse doğrudan ilk kategoriye geç.
      if (widget.initialListKind == null &&
          rail[sel].spec.kind == ListKind.favorites) {
        final better = _findInitialCategoryIndex();
        if (better != sel && rail[better].cat != null) sel = better;
      }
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
    final activeCat = rail[sel].cat;
    if (activeCat != null && !activeCat.locked) {
      prefs.write(_lastCategoryKey, activeCat.extId);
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
            _enterPreviewFullscreen();
            return;
          }
          await _previewLiveChannel(it, index: i);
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

  Future<void> _previewLiveChannel(MediaItem item, {int? index}) async {
    if (_previewItem?.id == item.id && _previewController != null) return;
    final generation = ++_previewGeneration;
    final previous = _previewController;
    _previewController = null;
    if (mounted) {
      setState(() {
        _previewItem = item;
        _previewIndex = index ?? _previewIndex;
        _previewLoading = true;
        _previewError = null;
      });
    }
    unawaited(_loadShortEpgIfNeeded(item));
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
      repo.addHistory(item);
      if (mounted && generation == _previewGeneration) {
        TamgaScreenKeepAlive.instance.acquire('live_preview', isPlayback: true);
        setState(() => _previewLoading = false);
      }
    } catch (_) {
      await controller?.dispose();
      if (mounted && generation == _previewGeneration) {
        TamgaScreenKeepAlive.instance.release('live_preview');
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
          child: KeyedSubtree(
            key: _previewPlayerKey,
            child: media3.VideoPlayer(controller),
          ),
        ),
      ),
    );
  }

  String _fmtHm(int epochSec) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochSec * 1000);
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _loadShortEpgIfNeeded(MediaItem item) async {
    final epgId = item.epgId;
    if (epgId != null &&
        epgId.isNotEmpty &&
        repo.schedule(item.serverId, epgId, hours: 12).isNotEmpty) {
      return;
    }
    if (server.type != SourceType.xtream) return;
    if (_shortEpgCache.containsKey(item.extId)) return;
    if (mounted) setState(() => _shortEpgLoading = true);
    try {
      final list = await XtreamClient.of(server).shortEpg(item.extId);
      _shortEpgCache[item.extId] = list;
    } catch (_) {
      _shortEpgCache[item.extId] = const [];
    } finally {
      if (mounted && _previewItem?.id == item.id) {
        setState(() => _shortEpgLoading = false);
      }
    }
  }

  void _stepPreviewChannel(int delta, {bool quickBanner = false}) {
    final current = _previewIndex;
    if (current == null) return;
    final nextIdx = current + delta;
    if (nextIdx < 0 || nextIdx >= src.total) return;
    final nextItem = src.at(nextIdx);
    if (nextItem != null) {
      unawaited(_previewLiveChannel(nextItem, index: nextIdx));
      if (quickBanner && _previewFullscreen && !_previewFullscreenControls) {
        _previewQuickBannerTimer?.cancel();
        if (mounted) setState(() => _previewQuickBanner = true);
        _previewQuickBannerTimer = Timer(const Duration(seconds: 3), () {
          if (mounted) setState(() => _previewQuickBanner = false);
        });
      }
    }
  }

  void _enterPreviewFullscreen() {
    _previewQuickBannerTimer?.cancel();
    setState(() {
      _previewFullscreen = true;
      _previewFullscreenControls = true;
      _previewQuickBanner = false;
    });
    _previewHide.reset(suspended: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _previewFullscreen && _previewFullscreenControls) {
        _previewReturnFocus.requestFocus();
      }
    });
  }

  void _pokePreviewFullscreenControls() {
    _previewQuickBannerTimer?.cancel();
    final wasHidden = !_previewFullscreenControls;
    if ((!_previewFullscreenControls || _previewQuickBanner) && mounted) {
      setState(() {
        _previewFullscreenControls = true;
        _previewQuickBanner = false;
      });
    }
    _previewHide.reset(suspended: false);
    if (wasHidden) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _previewFullscreen && _previewFullscreenControls) {
          _previewReturnFocus.requestFocus();
        }
      });
    }
  }

  void _dismissPreviewFullscreenControls() {
    _previewHide.cancel();
    _previewBackKeyLatch.release();
    if (mounted) {
      setState(() => _previewFullscreenControls = false);
      _previewFullscreenFocus.requestFocus();
    }
  }

  Widget _liveThemeTopLogo({double size = 40}) {
    final palette = currentTamgaPalette();
    final path = palette.emblemAssetPath;
    if (!palette.isPremiumCollection || path == null) {
      return const SizedBox.shrink();
    }
    return Positioned(
      top: 10,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: IgnorePointer(
          child: Center(
            child: Opacity(
              opacity: 0.62,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .28),
                  shape: BoxShape.circle,
                ),
                child: Image.asset(
                  path,
                  width: size,
                  height: size,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _recordPreviewItem({required bool fromFullscreen}) async {
    final item = _previewItem;
    if (item == null) return;
    final activeId = _activePreviewRecId;
    if (activeId != null) {
      await ref.read(dvrProvider).stopRecording(activeId);
      if (mounted) {
        setState(() => _activePreviewRecId = null);
        snack(context, 'Kayıt durduruldu ve Kayıtlar listesine kaydedildi.');
      }
      if (mounted && fromFullscreen) _pokePreviewFullscreenControls();
      return;
    }
    final entry = PlayEntry.fromItem(server, item, liveFmt: prefs.liveFormat);
    if (fromFullscreen) _previewHide.cancel();
    final rec = await showDvrRecordDialog(
      context,
      ref,
      channelName: item.name,
      streamUrl: entry.url,
      headers: entry.httpHeaders,
    );
    if (mounted && rec != null) {
      setState(() => _activePreviewRecId = rec.id);
    }
    if (mounted && fromFullscreen) _pokePreviewFullscreenControls();
  }

  Widget _previewEpgTimeline(MediaItem? item) {
    final epgId = item?.epgId;
    final localPrograms = (item != null && epgId != null && epgId.isNotEmpty)
        ? repo.schedule(item.serverId, epgId, hours: 12)
        : const <EpgProgram>[];
    final programs = localPrograms.isNotEmpty
        ? localPrograms
        : (item != null ? (_shortEpgCache[item.extId] ?? const <EpgProgram>[]) : const <EpgProgram>[]);
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final shown = programs.take(6).toList();
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: TamgaUiTokens.glassPanel(context: context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.schedule, size: 16, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 6),
              const Text(
                'Yayın Akışı (EPG)',
                style: TextStyle(
                  color: TamgaUiTokens.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (item == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Text(
                'Yayın akışını görmek için bir kanal seçin.',
                style: TextStyle(color: TamgaUiTokens.textSecondary, fontSize: 12),
              ),
            )
          else if (_shortEpgLoading && shown.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 8),
                  Text(
                    'Yayın akışı kontrol ediliyor…',
                    style: TextStyle(color: TamgaUiTokens.textSecondary, fontSize: 12),
                  ),
                ],
              ),
            )
          else if (shown.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Icon(Icons.event_busy_outlined,
                      size: 15, color: TamgaUiTokens.textSecondary),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Yayın akışı bilgisi yok',
                      style: TextStyle(
                        color: TamgaUiTokens.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            for (var i = 0; i < shown.length; i++) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '${_fmtHm(shown[i].start)}–${_fmtHm(shown[i].end)}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w500,
                          color: i == 0
                              ? Theme.of(context).colorScheme.primary
                              : TamgaUiTokens.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          shown[i].title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w500,
                            color: i == 0
                                ? TamgaUiTokens.textPrimary
                                : TamgaUiTokens.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (i == 0) ...[
                    const SizedBox(height: 3),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: shown[i].progress(nowSec),
                        minHeight: 3,
                        color: Theme.of(context).colorScheme.primary,
                        backgroundColor: Colors.white12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _previewTechInfoCard() {
    final controller = _previewController;
    final size = controller?.value.size;
    final resolution = size == null || size.isEmpty
        ? 'Bilinmiyor'
        : '${size.width.round()} × ${size.height.round()}';
    final ratio = size == null || size.isEmpty || size.height <= 0
        ? 'Bilinmiyor'
        : (size.width / size.height).toStringAsFixed(2);
    final status = _previewLoading
        ? 'Yükleniyor'
        : controller == null
            ? 'Beklemede'
            : controller.value.isPlaying
                ? 'Oynatılıyor'
                : 'Duraklatıldı';

    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(color: TamgaUiTokens.textSecondary, fontSize: 12),
                ),
              ),
              Text(
                value,
                style: const TextStyle(
                  color: TamgaUiTokens.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        );

    return Container(
      width: 220,
      margin: const EdgeInsets.fromLTRB(0, 12, 12, 12),
      padding: const EdgeInsets.all(12),
      decoration: TamgaUiTokens.glassPanel(context: context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.analytics_outlined,
                  size: 16, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Teknik Bilgiler',
                  style: TextStyle(
                    color: TamgaUiTokens.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Kapat',
                icon: const Icon(Icons.close, size: 16),
                onPressed: () => setState(() => _showPreviewTechInfo = false),
              ),
            ],
          ),
          const Divider(height: 12),
          row('Motor', 'Media3'),
          row('Durum', status),
          row('Çözünürlük', resolution),
          row('En-Boy', ratio),
          row('Kodek', 'Bilinmiyor'),
          row('Akış hızı', 'Bilinmiyor'),
          const Spacer(),
          const Text(
            'Ölçülmeyen değerler Bilinmiyor olarak gösterilir.',
            style: TextStyle(color: TamgaUiTokens.textSecondary, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _livePreviewPane() {
    final controller = _previewController;
    final previewCard = Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 5,
            child: Container(
              decoration: TamgaUiTokens.glassPanel(surfaceColor: Colors.black),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(TamgaUiTokens.panelRadius - 1),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _previewVideo(),
                    _liveThemeTopLogo(size: 28),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: TamgaUiTokens.glassPanel(context: context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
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
                          Row(
                            children: [
                              if (_previewIndex != null)
                                Container(
                                  margin: const EdgeInsets.only(right: 8),
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: TamgaUiTokens.focusAmber.withValues(alpha: .2),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: TamgaUiTokens.focusAmber),
                                  ),
                                  child: Text(
                                    '${_previewIndex! + 1}',
                                    style: const TextStyle(
                                      color: TamgaUiTokens.focusAmber,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              Expanded(
                                child: Text(
                                  _previewItem?.name ?? 'Canlı TV önizlemesi',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.titleMedium,
                                ),
                              ),
                            ],
                          ),
                          if (_previewItem case final item?) ...[
                            const SizedBox(height: 2),
                            NowNextBar(repo: repo, item: item),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    _previewPlayPause(controller),
                    IconButton(
                      tooltip: 'Kaydet (DVR)',
                      icon: const Icon(Icons.fiber_manual_record, color: TamgaUiTokens.liveRed),
                      onPressed: _previewItem == null
                          ? null
                          : () => _recordPreviewItem(fromFullscreen: false),
                    ),
                    IconButton(
                      tooltip: 'Teknik Bilgiler',
                      icon: Icon(
                        Icons.info_outline,
                        color: _showPreviewTechInfo
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                      onPressed: () => setState(() => _showPreviewTechInfo = !_showPreviewTechInfo),
                    ),
                    const Spacer(),
                    FilledButton.tonalIcon(
                      onPressed: controller == null ? null : _enterPreviewFullscreen,
                      icon: const Icon(Icons.fullscreen),
                      label: const Text('Tam ekran'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Flexible(
            flex: 4,
            child: SingleChildScrollView(
              child: _previewEpgTimeline(_previewItem),
            ),
          ),
        ],
      ),
    );

    if (!_showPreviewTechInfo) return previewCard;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: previewCard),
        _previewTechInfoCard(),
      ],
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
    final item = _previewItem;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (_previewFullscreenControls) {
          _previewHide.cancel();
          setState(() => _previewFullscreenControls = false);
        } else {
          _pokePreviewFullscreenControls();
        }
      },
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(child: RepaintBoundary(child: _previewVideo())),
            _liveThemeTopLogo(size: 42),
            if (_activePreviewRecId != null)
              Positioned(
                top: 14,
                right: 16,
                child: SafeArea(
                  bottom: false,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: .72),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: TamgaUiTokens.liveRed, width: 1.4),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.fiber_manual_record,
                            color: TamgaUiTokens.liveRed, size: 12),
                        SizedBox(width: 5),
                        Text(
                          'KAYIT',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            letterSpacing: .6,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (!_previewFullscreenControls && _previewQuickBanner && item != null)
              Positioned(
                left: 16,
                bottom: 20,
                right: 16,
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: TamgaUiTokens.glassPanel(
                        context: context,
                        surfaceColor:
                            TamgaUiTokens.glassSurfaceFor(context, strong: true),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_previewIndex != null)
                            Container(
                              margin: const EdgeInsets.only(right: 10),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 9, vertical: 4),
                              decoration: BoxDecoration(
                                color: TamgaUiTokens.focusAmber.withValues(alpha: .22),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: TamgaUiTokens.focusAmber,
                                  width: 1.5,
                                ),
                              ),
                              child: Text(
                                '${_previewIndex! + 1}',
                                style: const TextStyle(
                                  color: TamgaUiTokens.focusAmber,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15,
                                ),
                              ),
                            ),
                          if (item.logo != null && item.logo!.isNotEmpty) ...[
                            PosterImage(item.logo, size: 34, fit: BoxFit.contain),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: TamgaUiTokens.textPrimary,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 15,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                NowNextBar(repo: repo, item: item),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (_previewFullscreenControls)
              Positioned(
                top: 10,
                left: 10,
                child: SafeArea(
                  bottom: false,
                  child: IconButton(
                    focusNode: _previewTopBackFocus,
                    tooltip: 'Ön İzlemeye Dön',
                    icon: const Icon(Icons.arrow_back, color: Colors.white),
                    onPressed: _leavePreviewFullscreen,
                  ),
                ),
              ),
            if (_previewFullscreenControls)
              Align(
                alignment: Alignment.bottomCenter,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    _pokePreviewFullscreenControls();
                    if (!_previewFullscreenFocus.hasFocus) {
                      _previewReturnFocus.requestFocus();
                    }
                  },
                  child: SafeArea(
                    top: false,
                    child: Container(
                      margin: const EdgeInsets.all(16),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: TamgaUiTokens.glassPanel(
                        context: context,
                        surfaceColor:
                            TamgaUiTokens.glassSurfaceFor(context, strong: true),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              if (_previewIndex != null)
                                Container(
                                  margin: const EdgeInsets.only(right: 10),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color:
                                        TamgaUiTokens.focusAmber.withValues(alpha: .22),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: TamgaUiTokens.focusAmber,
                                      width: 1.5,
                                    ),
                                  ),
                                  child: Text(
                                    '${_previewIndex! + 1}',
                                    style: const TextStyle(
                                      color: TamgaUiTokens.focusAmber,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 15,
                                    ),
                                  ),
                                ),
                              if (item?.logo != null && item!.logo!.isNotEmpty) ...[
                                PosterImage(item.logo, size: 36, fit: BoxFit.contain),
                                const SizedBox(width: 10),
                              ],
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item?.name ?? 'Canlı TV',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: TamgaUiTokens.textPrimary,
                                        fontSize: 17,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    if (item != null) ...[
                                      const SizedBox(height: 3),
                                      NowNextBar(repo: repo, item: item),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                IconButton(
                                  tooltip: 'Önceki kanal',
                                  onPressed: (_previewIndex ?? 0) > 0
                                      ? () {
                                          _stepPreviewChannel(-1);
                                          _pokePreviewFullscreenControls();
                                        }
                                      : null,
                                  icon: const Icon(Icons.skip_previous,
                                      color: Colors.white),
                                ),
                                _previewPlayPause(controller, color: Colors.white),
                                IconButton(
                                  tooltip: 'Sonraki kanal',
                                  onPressed: _previewIndex != null &&
                                          _previewIndex! + 1 < src.total
                                      ? () {
                                          _stepPreviewChannel(1);
                                          _pokePreviewFullscreenControls();
                                        }
                                      : null,
                                  icon:
                                      const Icon(Icons.skip_next, color: Colors.white),
                                ),
                                IconButton(
                                  tooltip: _activePreviewRecId != null
                                      ? 'Kaydı durdur'
                                      : 'Kaydet (DVR)',
                                  onPressed: item == null
                                      ? null
                                      : () => _recordPreviewItem(fromFullscreen: true),
                                  icon: Icon(
                                    _activePreviewRecId != null
                                        ? Icons.stop_circle
                                        : Icons.fiber_manual_record,
                                    color: TamgaUiTokens.liveRed,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                OutlinedButton.icon(
                                  focusNode: _previewReturnFocus,
                                  autofocus: true,
                                  onPressed: _leavePreviewFullscreen,
                                  icon: const Icon(Icons.fullscreen_exit,
                                      color: Colors.white, size: 18),
                                  label: const Text(
                                    'Ön İzlemeye Dön',
                                    style: TextStyle(color: Colors.white),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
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
    final k = event.logicalKey;
    final isBack = k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack;
    if (event is KeyUpEvent) {
      if (isBack) _previewBackKeyLatch.release();
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent && isBack) return KeyEventResult.handled;
    if (event is KeyDownEvent && isBack) {
      if (!_previewBackKeyLatch.acceptDown()) return KeyEventResult.handled;
      if (_previewFullscreenControls) {
        _dismissPreviewFullscreenControls();
      } else {
        _leavePreviewFullscreen();
      }
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent) {
      final isChUp = k == LogicalKeyboardKey.channelUp ||
          k == LogicalKeyboardKey.pageUp ||
          k == LogicalKeyboardKey.mediaTrackNext;
      final isChDown = k == LogicalKeyboardKey.channelDown ||
          k == LogicalKeyboardKey.pageDown ||
          k == LogicalKeyboardKey.mediaTrackPrevious;
      if (isChUp) {
        _stepPreviewChannel(1, quickBanner: !_previewFullscreenControls);
        if (_previewFullscreenControls) _previewHide.reset(suspended: false);
        return KeyEventResult.handled;
      }
      if (isChDown) {
        _stepPreviewChannel(-1, quickBanner: !_previewFullscreenControls);
        if (_previewFullscreenControls) _previewHide.reset(suspended: false);
        return KeyEventResult.handled;
      }

      if (!_previewFullscreenControls) {
        if (k == LogicalKeyboardKey.arrowUp) {
          _stepPreviewChannel(1, quickBanner: true);
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.arrowDown) {
          _stepPreviewChannel(-1, quickBanner: true);
          return KeyEventResult.handled;
        }
        final isConfirm = k == LogicalKeyboardKey.select ||
            k == LogicalKeyboardKey.enter ||
            k == LogicalKeyboardKey.numpadEnter ||
            k == LogicalKeyboardKey.space;
        _pokePreviewFullscreenControls();
        return isConfirm ? KeyEventResult.handled : KeyEventResult.ignored;
      }

      // Alt bar açıkken Yukarı/Aşağı üst Geri düğmesi ile alt kontrol satırı arasında net geçiş sağlar.
      if (k == LogicalKeyboardKey.arrowUp && !_previewTopBackFocus.hasFocus) {
        _previewTopBackFocus.requestFocus();
        _previewHide.reset(suspended: false);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowDown && _previewTopBackFocus.hasFocus) {
        _previewReturnFocus.requestFocus();
        _previewHide.reset(suspended: false);
        return KeyEventResult.handled;
      }
      _previewHide.reset(suspended: false);
    }
    return KeyEventResult.ignored;
  }

  void _leavePreviewFullscreen() {
    _previewHide.cancel();
    _fullscreenExitTimer?.cancel();
    _recentFullscreenExit = true;
    _fullscreenExitTimer = Timer(const Duration(milliseconds: 320), () {
      if (mounted) setState(() => _recentFullscreenExit = false);
    });
    setState(() {
      _previewFullscreen = false;
      _previewFullscreenControls = true;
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
        if (section == Section.live)
          IconButton(
            tooltip: 'Kayıtlar (DVR)',
            icon: const Icon(Icons.video_library_outlined),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => const RecordingsPage()),
            ),
          ),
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
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        itemCount: rail.length,
        itemBuilder: (c, i) {
          final e = rail[i];
          return _CategoryRailTile(
            key: ValueKey('rail-${e.spec.kind.name}-${e.cat?.id ?? i}'),
            label: e.label,
            selected: i == sel,
            autofocus: !inDrawer && i == sel && _rememberedFocusExtId == null,
            leading: e.cat != null ? CategoryIcon(e.cat!) : Icon(e.icon, size: 22),
            locked: e.cat?.locked ?? false,
            onTap: () {
              if (inDrawer) Navigator.pop(context);
              _select(i);
            },
          );
        },
      );

  Widget _row(MediaItem it, int i) {
    final on = picked.containsKey(it.id);
    final isPreviewing = section == Section.live && _previewItem?.id == it.id;
    final accent = Theme.of(context).colorScheme.primary;
    final row = Material(
      color: isPreviewing
          ? accent.withValues(alpha: .22)
          : TamgaUiTokens.glassSurfaceFor(context),
      child: ListTile(
        selected: on,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (section == Section.live)
              SizedBox(
                width: 30,
                child: Text(
                  '${i + 1}',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: isPreviewing
                        ? TamgaUiTokens.focusAmber
                        : TamgaUiTokens.textSecondary,
                  ),
                ),
              ),
            SizedBox(
              width: 40,
              height: 40,
              child: PosterImage(it.logo, size: 40, fit: BoxFit.contain),
            ),
          ],
        ),
        title: Text(
          section == Section.series ? (parseSeriesIdentity(it.name)?.title ?? it.name) : it.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: section == Section.live
            ? NowNextBar(repo: repo, item: it)
            : _nextEpisodeText(it),
        trailing: Icon(
          repo.isFav(it) ? Icons.star : Icons.star_border,
          color: repo.isFav(it) ? TamgaUiTokens.focusAmber : TamgaUiTokens.textSecondary,
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      child: TamgaActionCard(
        key: ValueKey('media-${it.id}'),
        autofocus: _rememberedFocusExtId == it.extId,
        onFocused: () => _rememberFocusedItem(it),
        semanticLabel: '${it.name}, ${repo.isFav(it) ? 'favori' : 'favoriye eklenebilir'}',
        onActivate: () => _open(it, i),
        onLongActivate: () => _fav(it),
        child: row,
      ),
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
        style: TextStyle(
          color: Theme.of(context).colorScheme.primary,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ));
  }

  double? _posterProgressFraction(MediaItem it) {
    final pr = repo.itemProgress(it);
    if (pr == null || pr.dur <= 0 || pr.pos <= 0) return null;
    return (pr.pos / pr.dur).clamp(0.0, 1.0).toDouble();
  }

  Widget _poster(MediaItem it, int i) {
    final fav = repo.isFav(it);
    final on = picked.containsKey(it.id);
    final progress = _posterProgressFraction(it);
    final displayTitle = section == Section.series
        ? (parseSeriesIdentity(it.name)?.title ?? it.name)
        : it.name;
    return TamgaActionCard(
      key: ValueKey('media-${it.id}'),
      autofocus: _rememberedFocusExtId == it.extId,
      onFocused: () => _rememberFocusedItem(it),
      semanticLabel: '$displayTitle, ${fav ? 'favori' : 'favoriye eklenebilir'}',
      onActivate: () => _open(it, i),
      onLongActivate: () => _fav(it),
      child: Container(
        decoration: BoxDecoration(
          border: on ? Border.all(color: TamgaUiTokens.tealBright, width: 3) : null,
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            PosterImage(it.logo, icon: Icons.movie_outlined),
            Positioned(
              top: 6,
              right: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .55),
                  shape: BoxShape.circle,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    fav ? Icons.star : Icons.star_border,
                    color: fav ? TamgaUiTokens.focusAmber : Colors.white70,
                    size: 18,
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: EdgeInsets.fromLTRB(8, 28, 8, progress != null ? 10 : 8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Color(0xB80B0F17),
                      Color(0xF00B0F17),
                    ],
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: TamgaUiTokens.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        height: 1.2,
                      ),
                    ),
                    if (_nextEpisodeText(it) case final next?) ...[
                      const SizedBox(height: 2),
                      next,
                    ],
                  ],
                ),
              ),
            ),
            if (progress != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 3,
                  color: Theme.of(context).colorScheme.primary,
                  backgroundColor: Colors.white24,
                ),
              ),
          ],
        ),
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
        itemExtent: 78, // sabit yükseklik: kaydırma ve yerleşim hesabı ucuz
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

  Widget _liveHintBar() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: TamgaUiTokens.glassSurfaceFor(context, strong: true),
          border: Border(
            top: BorderSide(
              color: Theme.of(context).colorScheme.primary.withValues(alpha: .26),
            ),
          ),
        ),
        child: const Text(
          'Kısa OK: Ön İzleme / Tam Ekran • Uzun OK: Favori • Geri: Dön',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(color: TamgaUiTokens.textSecondary, fontSize: 12),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final showPreviewPane = section == Section.live && _isAndroidTv;
    return Scaffold(
      appBar: _previewFullscreen ? null : _appBar(),
      drawer: wide || _previewFullscreen
          ? null
          : Drawer(child: SafeArea(child: _railView(inDrawer: true))),
      bottomNavigationBar:
          !_previewFullscreen && section == Section.live ? _liveHintBar() : null,
      body: CinemaBackdrop(
       child: PopScope<void>(
        canPop: !_previewFullscreen && !_recentFullscreenExit,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _previewFullscreen) {
            if (_previewFullscreenControls) {
              _dismissPreviewFullscreenControls();
            } else {
              _leavePreviewFullscreen();
            }
          }
        },
        child: _previewFullscreen
            ? Focus(
                focusNode: _previewFullscreenFocus,
                autofocus: true,
                onKeyEvent: _onPreviewFullscreenKey,
                child: _previewFullscreenView(),
              )
            : wide
                ? Row(children: [
                    Container(
                      width: 240,
                      color: TamgaUiTokens.glassSurfaceFor(context).withValues(alpha: .68),
                      child: _railView(inDrawer: false),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: showPreviewPane
                          ? Row(children: [
                              Expanded(flex: 5, child: _content()),
                              const VerticalDivider(width: 1),
                              Expanded(flex: 5, child: _livePreviewPane()),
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
    TamgaScreenKeepAlive.instance.release('live_preview');
    _previewHide.cancel();
    _previewQuickBannerTimer?.cancel();
    _fullscreenExitTimer?.cancel();
    _previewFullscreenFocus.dispose();
    _previewReturnFocus.dispose();
    _previewTopBackFocus.dispose();
    _previewGeneration++;
    final controller = _previewController;
    if (controller != null) unawaited(controller.dispose());
    _contentScroll.dispose();
    super.dispose();
  }
}

/// TV kumandasında 3 metreden net görülen kehribar odak çerçeveli kategori satırı.
class _CategoryRailTile extends StatefulWidget {
  const _CategoryRailTile({
    super.key,
    required this.label,
    required this.selected,
    required this.leading,
    required this.locked,
    required this.onTap,
    this.autofocus = false,
  });

  final String label;
  final bool selected;
  final Widget leading;
  final bool locked;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  State<_CategoryRailTile> createState() => _CategoryRailTileState();
}

class _CategoryRailTileState extends State<_CategoryRailTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final duration = reduceMotion ? Duration.zero : TamgaUiTokens.focusAnimation;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: AnimatedContainer(
        duration: duration,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: _focused
              ? TamgaUiTokens.focusAmber.withValues(alpha: .26)
              : widget.selected
                  ? accent.withValues(alpha: .22)
                  : Colors.transparent,
          border: Border.all(
            color: _focused
                ? TamgaUiTokens.focusAmber
                : widget.selected
                    ? accent.withValues(alpha: .72)
                    : Colors.transparent,
            width: _focused ? 2.6 : 1.3,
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
            borderRadius: BorderRadius.circular(10),
            onFocusChange: (focused) {
              if (mounted) {
                setState(() => _focused = focused);
                if (focused) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) {
                      unawaited(Scrollable.ensureVisible(
                        context,
                        alignment: 0.4,
                        duration: reduceMotion ? Duration.zero : TamgaUiTokens.focusScroll,
                      ));
                    }
                  });
                }
              }
            },
            onTap: widget.onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: Row(
                children: [
                  Container(
                    width: 3,
                    height: 18,
                    margin: const EdgeInsets.only(right: 8),
                    decoration: BoxDecoration(
                      color: _focused
                          ? TamgaUiTokens.focusAmber
                          : widget.selected
                              ? accent
                              : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  IconTheme(
                    data: IconThemeData(
                      size: 20,
                      color: _focused
                          ? TamgaUiTokens.focusAmber
                          : widget.selected
                              ? accent
                              : TamgaUiTokens.textSecondary,
                    ),
                    child: widget.leading,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: (_focused || widget.selected)
                            ? FontWeight.w800
                            : FontWeight.w500,
                        color: (_focused || widget.selected)
                            ? TamgaUiTokens.textPrimary
                            : TamgaUiTokens.textSecondary,
                      ),
                    ),
                  ),
                  if (widget.locked)
                    const Padding(
                      padding: EdgeInsets.only(left: 4),
                      child: Icon(Icons.lock_outline, size: 15),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
