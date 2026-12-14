// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/models.dart';
import '../../core/playback_engine.dart';
import '../../core/providers.dart';
import '../../core/util/text.dart';
import '../../data/net.dart';
import 'play_queue.dart';
import 'player_service.dart';
import 'package:video_player/video_player.dart' as media3;

/// Tam ekran oynatıcı. Fare/dokunmatik, klavye ve TV kumandası (D-Pad) ile kullanılır.
///
/// Kısayollar: Boşluk/Enter/Select = oynat-duraklat • ←/→ = 10 sn geri/ileri (film/dizi)
/// • ↑/↓ = kanal değiştir (canlı) veya ses (film) • PageUp/PageDown, CH+/CH- = kanal/bölüm
/// • M = sessiz • Esc/Geri = çık
class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({super.key, required this.queue, required this.index, this.start});
  final PlayQueue queue;
  final int index;
  final Duration? start;
  @override
  ConsumerState<PlayerPage> createState() => _State();
}

class _State extends ConsumerState<PlayerPage> {
  late final repo = ref.read(repoProvider);
  late final PlayerService ps;
  late final PlaybackEnginePreference _enginePreference;
  late PlaybackEngine _engine;
  media3.VideoPlayerController? _media3;
  List<media3.VideoAudioTrack> _media3AudioTracks = [];
  bool _mpvInitialized = false, _fallbackInProgress = false;
  String? errorMessage;
  late int index = widget.index;
  late PlayEntry entry = widget.queue.entryAt(widget.index);
  late SubStyle sub = ref.read(settingsProvider).subStyle;

  AspectMode aspect = AspectMode.fit;
  bool controls = true, buffering = false, showNext = false;
  bool _completionHandled = false;
  Timer? _hide;
  final _subs = <StreamSubscription<dynamic>>[];
  final _focus = FocusNode();
  int _lastSave = 0;
  double _preMute = 100;

  bool get _hasNext => index + 1 < widget.queue.length;
  bool get _mobile => Platform.isAndroid || Platform.isIOS;
  bool get _usingMedia3 => _engine == PlaybackEngine.media3;
  Duration get _position =>
      _usingMedia3 ? (_media3?.value.position ?? Duration.zero) : ps.player.state.position;
  Duration get _duration =>
      _usingMedia3 ? (_media3?.value.duration ?? Duration.zero) : ps.player.state.duration;
  double get _volume =>
      _usingMedia3 ? ((_media3?.value.volume ?? 1) * 100) : ps.player.state.volume;

  @override
  void initState() {
    super.initState();
    if (_mobile) SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WakelockPlus.enable();
    final settings = ref.read(settingsProvider);
    _enginePreference = settings.playbackEngine;
    _engine = PlaybackEngine.libmpv;
    final decoderName = settings.read('video_decoder_mode');
    final decoder = VideoDecoderMode.values.firstWhere(
      (m) => m.name == decoderName,
      orElse: () => VideoDecoderMode.automatic,
    );
    ps = PlayerService(live: entry.live, quality: settings.quality, videoDecoder: decoder);
    ps.onNotice = (m) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
    };
    _boot();
  }

  Future<void> _boot() async {
    _engine = choosePlaybackEngine(
      preference: _enginePreference,
      isAndroid: Platform.isAndroid,
      directionalNavigation:
          MediaQuery.navigationModeOf(context) == NavigationMode.directional,
    );
    if (_usingMedia3) {
      try {
        await _openMedia3(entry, widget.start);
      } catch (_) {
        await _disposeMedia3();
        if (_enginePreference != PlaybackEnginePreference.auto) {
          if (mounted) setState(() => errorMessage = 'Media3 başlatılamadı.');
          return;
        }
        _engine = PlaybackEngine.libmpv;
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Media3 başlatılamadı; libmpv kullanılıyor.')),
          );
        }
        await _bootMpv();
        await ps.open(entry, start: widget.start);
      }
    } else {
      await _bootMpv();
      await ps.open(entry, start: widget.start);
    }
    _poke();
  }

  Future<void> _bootMpv() async {
    if (_mpvInitialized) return;
    await ps.init();
    _mpvInitialized = true;
    _subs.addAll([
      ps.player.stream.buffering.listen((b) {
        if (mounted) setState(() => buffering = b);
      }),
      ps.player.stream.position.listen(_onPosition),
      ps.player.stream.completed.listen((done) {
        if (done && !entry.live && !_completionHandled) {
          _completionHandled = true;
          _markEpisodeWatched();
          if (_hasNext) _go(index + 1);
        }
      }),
    ]);
  }

  Future<void> _start(int i, Duration? start) async {
    index = i;
    entry = widget.queue.entryAt(i);
    _completionHandled = false;
    errorMessage = null;
    showNext = false;
    if (entry.item != null) repo.addHistory(entry.item!, epTitle: entry.epTitle);
    if (mounted) setState(() {});
    if (_usingMedia3) {
      try {
        await _openMedia3(entry, start);
      } catch (_) {
        if (_enginePreference == PlaybackEnginePreference.auto) {
          await _fallbackToMpv(start);
        } else if (mounted) {
          setState(() => errorMessage = 'Media3 bu kaynağı oynatamadı.');
        }
      }
    } else {
      await ps.open(entry, start: start);
    }
  }

  Future<void> _openMedia3(PlayEntry e, Duration? start) async {
    await _disposeMedia3();
    final controller = media3.VideoPlayerController.networkUrl(
      Uri.parse(e.url),
      httpHeaders: {
        ...e.httpHeaders,
        if (!e.httpHeaders.keys.any((key) => key.toLowerCase() == 'user-agent'))
          'User-Agent': kUserAgent,
      },
    );
    _media3 = controller;
    await controller.initialize();
    controller.addListener(_onMedia3Changed);
    if (start != null) await controller.seekTo(start);
    if (controller.isAudioTrackSupportAvailable()) {
      _media3AudioTracks = await controller.getAudioTracks();
    }
    await controller.play();
    if (mounted) setState(() {
      buffering = controller.value.isBuffering;
      errorMessage = null;
    });
  }

  void _onMedia3Changed() {
    final controller = _media3;
    if (controller == null || !mounted) return;
    final value = controller.value;
    if (value.hasError &&
        _enginePreference == PlaybackEnginePreference.auto &&
        !_fallbackInProgress) {
      _fallbackToMpv(value.position);
      return;
    }
    if (value.hasError && errorMessage == null) {
      setState(() => errorMessage = 'Media3 bu kaynağı oynatamadı.');
    }
    if (value.isCompleted && !entry.live && !_completionHandled) {
      _completionHandled = true;
      _markEpisodeWatched();
      if (_hasNext) _go(index + 1);
    }
    if (value.position > Duration.zero) _onPosition(value.position);
    if (buffering != value.isBuffering) {
      setState(() => buffering = value.isBuffering);
    }
  }

  Future<void> _fallbackToMpv(Duration? start) async {
    if (_fallbackInProgress) return;
    _fallbackInProgress = true;
    await _disposeMedia3();
    _engine = PlaybackEngine.libmpv;
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Media3 oynatma hatası; libmpv deneniyor.')),
      );
    }
    try {
      await _bootMpv();
      await ps.open(entry, start: start);
    } finally {
      _fallbackInProgress = false;
    }
  }

  Future<void> _disposeMedia3() async {
    final controller = _media3;
    _media3 = null;
    _media3AudioTracks = [];
    if (controller != null) {
      controller.removeListener(_onMedia3Changed);
      await controller.dispose();
    }
  }

  void _markEpisodeWatched() {
    final seriesKey = entry.seriesKey;
    final episodeId = entry.episodeId;
    final item = entry.item;
    if (seriesKey != null && episodeId != null && item != null) {
      repo.markEpisodeWatched(item.serverId, seriesKey, episodeId);
    }
  }

  Future<void> _togglePlayback() async {
    if (_usingMedia3) {
      final controller = _media3;
      if (controller == null) return;
      if (controller.value.isPlaying) {
        await controller.pause();
      } else {
        await controller.play();
      }
    } else {
      ps.player.playOrPause();
    }
  }

  Future<void> _seek(Duration position) async {
    final target = position < Duration.zero ? Duration.zero : position;
    if (_usingMedia3) {
      await _media3?.seekTo(target);
    } else {
      await ps.player.seek(target);
    }
  }

  Future<void> _changeVolume(double delta) async {
    final volume = (_volume + delta).clamp(0, 100).toDouble();
    if (_usingMedia3) {
      await _media3?.setVolume(volume / 100);
    } else {
      await ps.player.setVolume(volume);
    }
  }

  void _go(int i) {
    if (i < 0 || i >= widget.queue.length) return;
    _saveProgress(force: true);
    _start(i, null);
    _poke();
  }

  void _saveProgress({bool force = false}) {
    final key = entry.progressKey;
    final dur = _duration;
    if (key == null || dur <= Duration.zero) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - _lastSave < 10000) return; // en çok 10 sn'de bir yaz
    _lastSave = now;
    final pos = _position;
    if (pos.inMilliseconds > dur.inMilliseconds * 0.95) {
      repo.clearProgress(key); // izlenmiş say
    } else {
      repo.saveProgress(key, pos.inMilliseconds, dur.inMilliseconds);
    }
  }

  void _onPosition(Duration pos) {
    if (entry.live) return;
    _saveProgress();
    final dur = _duration;
    final near = _hasNext && dur > Duration.zero && dur - pos < const Duration(seconds: 40);
    if (near != showNext && mounted) setState(() => showNext = near);
  }

  void _poke() {
    _hide?.cancel();
    if (!controls && mounted) setState(() => controls = true);
    _hide = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => controls = false);
    });
  }

  // ───────────── Klavye / kumanda ─────────────
  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final live = entry.live;

    void seek(int secs) {
      _seek(_position + Duration(seconds: secs));
    }

    void volume(double d) => _changeVolume(d);

    if (k == LogicalKeyboardKey.space ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.mediaPlayPause) {
      _togglePlayback();
    } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaRewind) {
      if (!live) seek(-10);
    } else if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.mediaFastForward) {
      if (!live) seek(10);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      live ? _go(index + 1) : volume(5);
    } else if (k == LogicalKeyboardKey.arrowDown) {
      live ? _go(index - 1) : volume(-5);
    } else if (k == LogicalKeyboardKey.pageUp || k == LogicalKeyboardKey.channelUp) {
      _go(index + 1);
    } else if (k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.channelDown) {
      _go(index - 1);
    } else if (k == LogicalKeyboardKey.keyM) {
      final v = _volume;
      if (v > 0) {
        _preMute = v;
        _changeVolume(-v);
      } else {
        _changeVolume(_preMute - v);
      }
    } else if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack) {
      Navigator.maybePop(context);
    } else {
      return KeyEventResult.ignored;
    }
    _poke();
    return KeyEventResult.handled;
  }

  // ───────────── Video + en-boy oranı ─────────────
  Widget _video() {
    final media3Controller = _media3;
    if (_usingMedia3 && media3Controller == null) return const SizedBox.expand();
    if (_usingMedia3) {
      final controller = media3Controller!;
      final nativeRatio = controller.value.aspectRatio > 0
          ? controller.value.aspectRatio
          : 16 / 9;
      final ratio = switch (aspect) {
        AspectMode.r16x9 => 16 / 9,
        AspectMode.r4x3 => 4 / 3,
        _ => nativeRatio,
      };
      final fit = switch (aspect) {
        AspectMode.fill || AspectMode.r16x9 || AspectMode.r4x3 => BoxFit.fill,
        AspectMode.zoom => BoxFit.cover,
        _ => BoxFit.contain,
      };
      return Center(
        child: ClipRect(
          child: FittedBox(
            fit: fit,
            child: SizedBox(
              width: ratio * 720,
              height: 720,
              child: media3.VideoPlayer(controller),
            ),
          ),
        ),
      );
    }
    final c = ps.controller;
    final cfg = SubtitleViewConfiguration(
      style: TextStyle(
        fontSize: sub.size,
        height: 1.3,
        color: Color(sub.color),
        backgroundColor: sub.box ? const Color(0x99000000) : null, // yarı saydam kutu
        shadows: sub.box ? null : const [Shadow(blurRadius: 3, color: Colors.black)],
      ),
      textAlign: TextAlign.center,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 48),
    );
    Widget v(BoxFit fit, {double? ratio}) => Video(
          controller: c,
          controls: NoVideoControls,
          fit: fit,
          aspectRatio: ratio,
          subtitleViewConfiguration: cfg,
        );
    switch (aspect) {
      case AspectMode.fit:
        return v(BoxFit.contain);
      case AspectMode.fill:
        return v(BoxFit.fill); // ekranı doldurur (görüntü gerilebilir)
      case AspectMode.zoom:
        return v(BoxFit.cover); // kenarları kırparak doldurur
      case AspectMode.r16x9:
        return v(BoxFit.fill, ratio: 16 / 9);
      case AspectMode.r4x3:
        return v(BoxFit.fill, ratio: 4 / 3);
      case AspectMode.original:
        final w = ps.player.state.width, h = ps.player.state.height;
        if (w == null || h == null || w == 0 || h == 0) return v(BoxFit.contain);
        // 1:1 piksel boyutu; ekrandan büyükse küçültülür.
        return Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox(width: w.toDouble(), height: h.toDouble(), child: v(BoxFit.fill)),
          ),
        );
    }
  }

  // ───────────── Arayüz ─────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (controls) {
              setState(() => controls = false);
            } else {
              _poke();
            }
          },
          child: Stack(fit: StackFit.expand, children: [
            _video(),
            if (buffering) const Center(child: CircularProgressIndicator()),
            if (errorMessage != null)
              Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(8)),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(errorMessage!, style: const TextStyle(color: Colors.white)),
                  ),
                ),
              ),
            if (controls) _overlay(),
          ]),
        ),
      ),
    );
  }

  String _trackName(dynamic t) {
    final id = t.id as String;
    if (id == 'auto') return 'Otomatik';
    if (id == 'no') return 'Kapalı';
    final title = t.title as String?, lang = t.language as String?;
    final parts = [
      if (title != null && title.isNotEmpty) title,
      if (lang != null && lang.isNotEmpty) lang,
    ];
    return parts.isEmpty ? 'Parça $id' : parts.join(' • ');
  }

  String _media3TrackName(media3.VideoAudioTrack track) {
    final parts = [
      if (track.label?.isNotEmpty ?? false) track.label!,
      if (track.language?.isNotEmpty ?? false) track.language!,
    ];
    return parts.isEmpty ? 'Ses parçası' : parts.join(' • ');
  }

  Future<void> _onMedia3SubMenu(String value) async {
    final controller = _media3;
    if (controller == null) return;
    if (value == 'clear') {
      await controller.setClosedCaptionFile(null);
      return;
    }
    final picked = await FilePicker.platform.pickFiles(type: FileType.any);
    final path = picked?.files.single.path;
    if (path == null) return;
    final lowerPath = path.toLowerCase();
    final contents = await File(path).readAsString();
    final media3.ClosedCaptionFile captionFile;
    if (lowerPath.endsWith('.srt')) {
      captionFile = media3.SubRipCaptionFile(contents);
    } else if (lowerPath.endsWith('.vtt')) {
      captionFile = media3.WebVTTCaptionFile(contents);
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Yalnızca SRT veya WebVTT altyazısı desteklenir.')),
        );
      }
      return;
    }
    await controller.setClosedCaptionFile(Future.value(captionFile));
  }

  Future<void> _showDiagnostics() async {
    final controller = _media3;
    final size = _usingMedia3
        ? controller?.value.size
        : Size(
            (ps.player.state.width ?? 0).toDouble(),
            (ps.player.state.height ?? 0).toDouble(),
          );
    final resolution = size == null || size.isEmpty
        ? 'Bilinmiyor'
        : '${size.width.round()} × ${size.height.round()}';
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Oynatma bilgisi'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Motor: ${_usingMedia3 ? 'Media3' : 'libmpv'}'),
            Text('Çözümleyici: ${_usingMedia3 ? 'Media3 otomatik' : ps.videoDecoder.label}'),
            Text('Çözünürlük: $resolution'),
            Text('Süre: ${_duration > Duration.zero ? fmtDuration(_duration) : 'Bilinmiyor'}'),
            Text('Konum: ${fmtDuration(_position)}'),
            Text('Arabelleğe alma: ${buffering ? 'Evet' : 'Hayır'}'),
            Text('Ağ hızı: Bilinmiyor'),
            if (errorMessage != null) Text('Durum: $errorMessage'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Kapat'),
          ),
        ],
      ),
    );
  }

  Widget _menu<T>(IconData icon, String tip, List<PopupMenuEntry<T>> items, void Function(T) onSel) =>
      PopupMenuButton<T>(
        tooltip: tip,
        icon: Icon(icon, color: Colors.white),
        itemBuilder: (_) => items,
        onSelected: (v) {
          onSel(v);
          _poke();
        },
      );

  Widget _overlay() {
    final live = entry.live;
    final title = entry.epTitle != null ? '${entry.title} — ${entry.epTitle}' : entry.title;
    final tracks = _usingMedia3 ? null : ps.player.state.tracks;

    final top = Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: [Colors.black87, Colors.transparent]),
      ),
      child: SafeArea(
        bottom: false,
        child: Row(children: [
          const BackButton(color: Colors.white),
          Expanded(child: Text('$title • ${_usingMedia3 ? 'Media3' : 'libmpv'}',
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 16))),
          IconButton(
            tooltip: 'Oynatma bilgisi',
            icon: const Icon(Icons.info_outline, color: Colors.white),
            onPressed: _showDiagnostics,
          ),
          // Ses parçası (dublaj / orijinal dil) — anlık geçiş
          if (_usingMedia3)
            _menu<String>(Icons.audiotrack, 'Ses', [
              if (_media3AudioTracks.isEmpty)
                const PopupMenuItem(enabled: false, child: Text('Parça bilgisi yok')),
              for (final t in _media3AudioTracks)
                PopupMenuItem(value: t.id, child: Text(_media3TrackName(t))),
            ], (id) => _media3?.selectAudioTrack(id))
          else
            _menu<AudioTrack>(Icons.audiotrack, 'Ses',
                [for (final t in tracks!.audio) PopupMenuItem(value: t, child: Text(_trackName(t)))],
                ps.player.setAudioTrack),
          // Altyazı
          if (_usingMedia3)
            _menu<String>(Icons.subtitles_outlined, 'Altyazı', [
              const PopupMenuItem(enabled: false, child: Text('Gömülü altyazı seçimi desteklenmiyor')),
              const PopupMenuItem(value: 'file', child: Text('Harici SRT/VTT yükle…')),
              const PopupMenuItem(value: 'clear', child: Text('Altyazıyı kapat')),
            ], _onMedia3SubMenu)
          else
            _menu<Object>(Icons.subtitles_outlined, 'Altyazı', [
              for (final t in tracks!.subtitle) PopupMenuItem<Object>(value: t, child: Text(_trackName(t))),
              const PopupMenuDivider(),
              const PopupMenuItem<Object>(value: 'file', child: Text('Harici altyazı yükle…')),
              const PopupMenuItem<Object>(value: 'minus', child: Text('Gecikme −0,5 sn')),
              const PopupMenuItem<Object>(value: 'plus', child: Text('Gecikme +0,5 sn')),
              const PopupMenuItem<Object>(value: 'style', child: Text('Renk ve boyut…')),
            ], _onSubMenu),
          _menu<AspectMode>(Icons.aspect_ratio, 'En-boy oranı', [
            for (final m in AspectMode.values)
              CheckedPopupMenuItem(value: m, checked: m == aspect, child: Text(m.label)),
          ], (m) => setState(() => aspect = m)),
          if (!_usingMedia3)
          _menu<QualityProfile>(Icons.auto_fix_high, 'Görüntü iyileştirme', [
            for (final q in QualityProfile.values)
              CheckedPopupMenuItem(value: q, checked: q == ps.quality, child: Text(q.label)),
          ], (q) async {
            await ps.applyQuality(q);
            ref.read(settingsProvider).quality = q;
            if (mounted) setState(() {});
          }),
        ]),
      ),
    );

    final media3Controller = _media3;
    Widget playBtn() => _usingMedia3 && media3Controller != null
        ? ValueListenableBuilder<media3.VideoPlayerValue>(
            valueListenable: media3Controller,
            builder: (c, value, _) => IconButton(
              iconSize: 40,
              color: Colors.white,
              icon: Icon(value.isPlaying ? Icons.pause_circle : Icons.play_circle),
              onPressed: _togglePlayback,
            ),
          )
        : StreamBuilder<bool>(
            stream: ps.player.stream.playing,
            initialData: ps.player.state.playing,
            builder: (c, s) => IconButton(
              iconSize: 40,
              color: Colors.white,
              icon: Icon((s.data ?? false) ? Icons.pause_circle : Icons.play_circle),
              onPressed: _togglePlayback,
            ),
          );

    final bottom = Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter,
            colors: [Colors.black87, Colors.transparent]),
      ),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (!live) _seekBar(),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            if (live)
              IconButton(color: Colors.white, tooltip: 'Önceki kanal', icon: const Icon(Icons.skip_previous),
                  onPressed: index > 0 ? () => _go(index - 1) : null),
            if (!live)
              IconButton(color: Colors.white, tooltip: '10 sn geri', icon: const Icon(Icons.replay_10),
                  onPressed: () => _seek(_position - const Duration(seconds: 10))),
            playBtn(),
            if (!live)
              IconButton(color: Colors.white, tooltip: '10 sn ileri', icon: const Icon(Icons.forward_10),
                  onPressed: () => _seek(_position + const Duration(seconds: 10))),
            if (live)
              IconButton(color: Colors.white, tooltip: 'Sonraki kanal', icon: const Icon(Icons.skip_next),
                  onPressed: _hasNext ? () => _go(index + 1) : null),
            if (!live && showNext) ...[
              const SizedBox(width: 16),
              FilledButton.icon(
                onPressed: () => _go(index + 1),
                icon: const Icon(Icons.skip_next),
                label: const Text('Sonraki bölüm'),
              ),
            ],
          ]),
        ]),
      ),
    );

    return Column(children: [top, const Spacer(), bottom]);
  }

  Widget _seekBar() {
    Widget build(Duration pos, Duration dur) {
      final maxMs = dur.inMilliseconds <= 0 ? 1 : dur.inMilliseconds;
      return Row(children: [
        const SizedBox(width: 12),
        Text(fmtDuration(pos), style: const TextStyle(color: Colors.white)),
        Expanded(
          child: Slider(
            value: pos.inMilliseconds.clamp(0, maxMs).toDouble(),
            max: maxMs.toDouble(),
            onChanged: (v) => _seek(Duration(milliseconds: v.round())),
          ),
        ),
        Text(dur > Duration.zero ? fmtDuration(dur) : 'Bilinmiyor',
            style: const TextStyle(color: Colors.white)),
        const SizedBox(width: 12),
      ]);
    }

    final controller = _media3;
    if (_usingMedia3 && controller != null) {
      return ValueListenableBuilder<media3.VideoPlayerValue>(
        valueListenable: controller,
        builder: (context, value, _) => build(value.position, value.duration),
      );
    }
    return StreamBuilder<Duration>(
      stream: ps.player.stream.position,
      initialData: ps.player.state.position,
      builder: (context, snapshot) => build(snapshot.data ?? Duration.zero, _duration),
    );
  }

  Future<void> _onSubMenu(Object v) async {
    if (v is SubtitleTrack) {
      await ps.player.setSubtitleTrack(v);
    } else if (v == 'file') {
      // Harici .srt / .vtt / .ass
      final r = await FilePicker.platform.pickFiles(type: FileType.any);
      final path = r?.files.single.path;
      if (path != null) {
        await ps.player.setSubtitleTrack(SubtitleTrack.uri(Uri.file(path).toString(), title: 'Harici'));
      }
    } else if (v == 'minus' || v == 'plus') {
      _subDelay += v == 'plus' ? 0.5 : -0.5; // zamanlama kaydırma (sync ±)
      await ps.setSubDelay(_subDelay);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            duration: const Duration(seconds: 1),
            content: Text('Altyazı gecikmesi: ${_subDelay.toStringAsFixed(1)} sn')));
      }
    } else if (v == 'style') {
      await _styleDialog();
    }
  }

  double _subDelay = 0;

  Future<void> _styleDialog() async {
    const colors = [Colors.white, Colors.yellow, Colors.cyanAccent, Colors.lightGreenAccent];
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, setS) {
        void upd(SubStyle s) {
          setS(() {});
          setState(() => sub = s);
          ref.read(settingsProvider).subStyle = s;
        }

        return AlertDialog(
          title: const Text('Altyazı görünümü'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Wrap(spacing: 8, children: [
              for (final col in colors)
                ChoiceChip(
                  label: const SizedBox(width: 20, height: 12),
                  backgroundColor: col,
                  selectedColor: col,
                  side: BorderSide(
                      width: sub.color == col.value ? 3 : 1,
                      color: sub.color == col.value ? Colors.blue : Colors.grey),
                  selected: sub.color == col.value,
                  onSelected: (_) => upd(sub.copyWith(color: col.value)),
                ),
            ]),
            Slider(
              min: 20,
              max: 56,
              divisions: 12,
              label: '${sub.size.round()}',
              value: sub.size.clamp(20, 56).toDouble(),
              onChanged: (v) => upd(sub.copyWith(size: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Yarı saydam arka plan'),
              value: sub.box,
              onChanged: (v) => upd(sub.copyWith(box: v)),
            ),
          ]),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Tamam'))],
        );
      }),
    );
  }

  @override
  void dispose() {
    _hide?.cancel();
    _saveProgress(force: true);
    for (final s in _subs) {
      s.cancel();
    }
    _focus.dispose();
    unawaited(_disposeMedia3());
    ps.dispose();
    WakelockPlus.disable();
    if (_mobile) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }
}
