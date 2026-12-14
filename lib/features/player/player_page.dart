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
import '../../core/device_profile.dart';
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
  late PlaybackEnginePreference _enginePreference;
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
  final _controlsFocus = FocusNode(debugLabel: 'player-controls');
  final _firstControlFocus = FocusNode(debugLabel: 'player-controls-first');
  bool _androidTv = false;
  bool _controlsHaveFocus = false;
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
    _androidTv = await isAndroidTvDevice();
    _engine = choosePlaybackEngine(
      preference: _enginePreference,
      isAndroid: Platform.isAndroid,
      isAndroidTv: _androidTv,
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && controls) _firstControlFocus.requestFocus();
    });
  }

  Future<void> _selectEnginePreference(PlaybackEnginePreference preference) async {
    final previous = _enginePreference;
    _enginePreference = preference;
    ref.read(settingsProvider).playbackEngine = preference;
    final target = choosePlaybackEngine(
      preference: preference,
      isAndroid: Platform.isAndroid,
      isAndroidTv: _androidTv,
    );
    if (target != _engine && !await _switchEngine(target)) {
      _enginePreference = previous;
      ref.read(settingsProvider).playbackEngine = previous;
    }
    if (mounted) setState(() {});
  }

  Future<bool> _switchEngine(PlaybackEngine target) async {
    if (target == _engine) return true;
    final previous = _engine;
    final position = _position;
    final wasPlaying = _usingMedia3
        ? (_media3?.value.isPlaying ?? true)
        : ps.player.state.playing;
    if (_usingMedia3) {
      await _disposeMedia3();
    } else {
      await ps.stop();
    }
    _engine = target;
    if (mounted) setState(() => buffering = true);
    try {
      if (target == PlaybackEngine.media3) {
        await _openMedia3(entry, position);
        if (!wasPlaying) await _media3?.pause();
      } else {
        await _bootMpv();
        await ps.open(entry, start: position);
        if (!wasPlaying) await ps.player.pause();
      }
      if (mounted) setState(() => buffering = false);
    } catch (error) {
      _engine = previous;
      var recovered = false;
      try {
        if (previous == PlaybackEngine.media3) {
          await _openMedia3(entry, position);
          if (!wasPlaying) await _media3?.pause();
        } else {
          await _bootMpv();
          await ps.open(entry, start: position);
          if (!wasPlaying) await ps.player.pause();
        }
        recovered = true;
      } catch (_) {
        // Keep the original error visible; don't hide a failed recovery.
      }
      if (mounted) {
        setState(() {
          buffering = false;
          errorMessage = recovered
              ? 'Motor değiştirilemedi; önceki motor sürdürüldü (${error.runtimeType}).'
              : 'Motor değiştirilemedi ve önceki motor açılamadı (${error.runtimeType}).';
        });
      }
      return false;
    }
    _poke();
    return true;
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
    _scheduleHide();
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 10), () {
      if (mounted && !_controlsHaveFocus) _dismissControls();
    });
  }

  void _dismissControls() {
    _hide?.cancel();
    if (!mounted) return;
    setState(() => controls = false);
    _focus.requestFocus();
  }

  void _onControlsFocusChange(bool focused) {
    _controlsHaveFocus = focused;
    if (focused) {
      _hide?.cancel();
    } else if (controls) {
      _scheduleHide();
    }
  }

  // ───────────── Klavye / kumanda ─────────────
  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final live = entry.live;

    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack) {
      if (controls) {
        _dismissControls();
      } else {
        Navigator.maybePop(context);
      }
      return KeyEventResult.handled;
    }
    if (!_focus.hasPrimaryFocus) return KeyEventResult.ignored;

    void seek(int secs) {
      _seek(_position + Duration(seconds: secs));
    }

    void volume(double d) => _changeVolume(d);

    if (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.mediaPlayPause) {
      _togglePlayback();
    } else if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.select) {
      if (!controls) {
        _poke();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _firstControlFocus.requestFocus();
        });
      } else {
        _firstControlFocus.requestFocus();
      }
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
    } else {
      return KeyEventResult.ignored;
    }
    _poke();
    if (_focus.hasPrimaryFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && controls) _firstControlFocus.requestFocus();
      });
    }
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
      body: PopScope<void>(
        canPop: !controls,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && controls) _dismissControls();
        },
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (controls) {
                _dismissControls();
              } else {
                _poke();
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _firstControlFocus.requestFocus();
                });
              }
            },
            child: Stack(fit: StackFit.expand, children: [
              _video(),
              if (buffering) const Center(child: CircularProgressIndicator()),
              if (errorMessage != null)
                Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black87,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(errorMessage!, style: const TextStyle(color: Colors.white)),
                    ),
                  ),
                ),
              if (controls)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 8,
                  child: Focus(
                    focusNode: _controlsFocus,
                    onFocusChange: _onControlsFocusChange,
                    child: FocusTraversalGroup(
                      policy: ReadingOrderTraversalPolicy(),
                      child: _overlay(),
                    ),
                  ),
                ),
            ]),
          ),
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

  Future<void> _selectMedia3AudioTrack(String id) async {
    await _media3?.selectAudioTrack(id);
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
    _hide?.cancel();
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
    if (mounted) _poke();
  }

  Widget _menu<T>(
    IconData icon,
    String tip,
    List<PopupMenuEntry<T>> items,
    FutureOr<void> Function(T) onSel,
  ) =>
      PopupMenuButton<T>(
        tooltip: tip,
        icon: Icon(icon, color: Colors.white),
        itemBuilder: (_) => items,
        onOpened: () => _hide?.cancel(),
        onCanceled: _poke,
        onSelected: (v) async {
          _hide?.cancel();
          await onSel(v);
          if (mounted) _poke();
        },
      );

  Widget _overlay() {
    final title = entry.epTitle != null ? '${entry.title} — ${entry.epTitle}' : entry.title;
    final tracks = ps.player.state.tracks;

    Widget actionRow() => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            if (entry.live)
              IconButton(
                tooltip: 'Önceki kanal',
                icon: const Icon(Icons.skip_previous),
                onPressed: index > 0 ? () => _go(index - 1) : null,
              )
            else
              IconButton(
                tooltip: '10 saniye geri',
                icon: const Icon(Icons.replay_10),
                onPressed: _duration > Duration.zero
                    ? () => _seek(_position - const Duration(seconds: 10))
                    : null,
              ),
            IconButton(
              tooltip: 'Sesi azalt',
              icon: const Icon(Icons.volume_down),
              onPressed: () => _changeVolume(-5),
            ),
            if (_usingMedia3 && _media3 != null)
              ValueListenableBuilder<media3.VideoPlayerValue>(
                valueListenable: _media3!,
                builder: (context, value, _) => IconButton(
                  focusNode: _firstControlFocus,
                  tooltip: value.isPlaying ? 'Duraklat' : 'Oynat',
                  iconSize: 36,
                  icon: Icon(value.isPlaying ? Icons.pause_circle : Icons.play_circle),
                  onPressed: _togglePlayback,
                ),
              )
            else
              StreamBuilder<bool>(
                stream: ps.player.stream.playing,
                initialData: ps.player.state.playing,
                builder: (context, snapshot) => IconButton(
                  focusNode: _firstControlFocus,
                  tooltip: (snapshot.data ?? false) ? 'Duraklat' : 'Oynat',
                  iconSize: 36,
                  icon: Icon((snapshot.data ?? false)
                      ? Icons.pause_circle
                      : Icons.play_circle),
                  onPressed: _togglePlayback,
                ),
              ),
            if (entry.live)
              IconButton(
                tooltip: 'Sonraki kanal',
                icon: const Icon(Icons.skip_next),
                onPressed: _hasNext ? () => _go(index + 1) : null,
              )
            else
              IconButton(
                tooltip: '10 saniye ileri',
                icon: const Icon(Icons.forward_10),
                onPressed: _duration > Duration.zero
                    ? () => _seek(_position + const Duration(seconds: 10))
                    : null,
              ),
            _menu<PlaybackEnginePreference>(
              Icons.settings_input_component_outlined,
              'Oynatma motoru',
              [
                for (final preference in PlaybackEnginePreference.values)
                  CheckedPopupMenuItem(
                    value: preference,
                    checked: preference == _enginePreference,
                    child: Text(preference.label),
                  ),
              ],
              _selectEnginePreference,
            ),
            if (_usingMedia3)
              _menu<String>(Icons.audiotrack, 'Ses parçası', [
                if (_media3AudioTracks.isEmpty)
                  const PopupMenuItem(enabled: false, child: Text('Parça bilgisi yok')),
                for (final track in _media3AudioTracks)
                  PopupMenuItem(value: track.id, child: Text(_media3TrackName(track))),
              ], _selectMedia3AudioTrack)
            else
              _menu<AudioTrack>(Icons.audiotrack, 'Ses parçası', [
                if (tracks.audio.isEmpty)
                  const PopupMenuItem(enabled: false, child: Text('Parça bilgisi yok')),
                for (final track in tracks.audio)
                  PopupMenuItem(value: track, child: Text(_trackName(track))),
              ], ps.player.setAudioTrack),
            if (_usingMedia3)
              _menu<String>(Icons.subtitles_outlined, 'Altyazı', [
                const PopupMenuItem(
                  enabled: false,
                  child: Text('Gömülü altyazı seçimi desteklenmiyor'),
                ),
                const PopupMenuItem(value: 'file', child: Text('Harici SRT/VTT yükle…')),
                const PopupMenuItem(value: 'clear', child: Text('Altyazıyı kapat')),
              ], _onMedia3SubMenu)
            else
              _menu<Object>(Icons.subtitles_outlined, 'Altyazı', [
                for (final track in tracks.subtitle)
                  PopupMenuItem<Object>(value: track, child: Text(_trackName(track))),
                const PopupMenuDivider(),
                const PopupMenuItem<Object>(value: 'file', child: Text('Harici altyazı yükle…')),
                const PopupMenuItem<Object>(value: 'minus', child: Text('Gecikme −0,5 sn')),
                const PopupMenuItem<Object>(value: 'plus', child: Text('Gecikme +0,5 sn')),
                const PopupMenuItem<Object>(value: 'style', child: Text('Renk ve boyut…')),
              ], _onSubMenu),
            _menu<AspectMode>(Icons.aspect_ratio, 'Görüntü oranı', [
              for (final mode in AspectMode.values)
                CheckedPopupMenuItem(
                  value: mode,
                  checked: mode == aspect,
                  child: Text(mode.label),
                ),
            ], (mode) => setState(() => aspect = mode)),
            if (!_usingMedia3)
              _menu<VideoDecoderMode>(Icons.memory, 'Çözümleyici', [
                for (final mode in VideoDecoderMode.values)
                  CheckedPopupMenuItem(
                    value: mode,
                    checked: mode == ps.videoDecoder,
                    child: Text(mode.label),
                  ),
              ], (mode) {
                ref.read(settingsProvider).write('video_decoder_mode', mode.name);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Çözümleyici tercihi sonraki libmpv açılışında uygulanır.')),
                );
              }),
            if (!_usingMedia3)
              _menu<QualityProfile>(Icons.auto_fix_high, 'Görüntü iyileştirme', [
                for (final quality in QualityProfile.values)
                  CheckedPopupMenuItem(
                    value: quality,
                    checked: quality == ps.quality,
                    child: Text(quality.label),
                  ),
              ], (quality) async {
                await ps.applyQuality(quality);
                ref.read(settingsProvider).quality = quality;
                if (mounted) setState(() {});
              }),
            if (!entry.live && showNext)
              IconButton(
                tooltip: 'Sonraki bölüm',
                icon: const Icon(Icons.skip_next),
                onPressed: () => _go(index + 1),
              ),
            IconButton(
              tooltip: 'Sesi artır',
              icon: const Icon(Icons.volume_up),
              onPressed: () => _changeVolume(5),
            ),
          ]),
        );

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 140),
        child: Material(
          color: Colors.black.withValues(alpha: .82),
          borderRadius: BorderRadius.circular(14),
          child: Theme(
            data: Theme.of(context).copyWith(
              iconButtonTheme: IconButtonThemeData(
                style: IconButton.styleFrom(
                  foregroundColor: Colors.white,
                  focusColor: Colors.white24,
                ),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                  height: 32,
                  child: Row(children: [
                    Expanded(
                      child: Text(
                        '$title • ${_usingMedia3 ? 'Media3' : 'libmpv'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 14),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Oynatma bilgisi',
                      icon: const Icon(Icons.info_outline, color: Colors.white, size: 20),
                      onPressed: _showDiagnostics,
                    ),
                  ]),
                ),
                if (!entry.live) SizedBox(height: 34, child: _seekBar()),
                if (entry.live) const SizedBox(height: 8),
                SizedBox(height: 46, child: actionRow()),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _seekBar() {
    Widget build(Duration pos, Duration dur) {
      final maxMs = dur.inMilliseconds <= 0 ? 1 : dur.inMilliseconds;
      return Row(children: [
        const SizedBox(width: 12),
        Text(dur > Duration.zero ? fmtDuration(pos) : 'Bilinmiyor',
            style: const TextStyle(color: Colors.white)),
        Expanded(
          child: Slider(
            value: pos.inMilliseconds.clamp(0, maxMs).toDouble(),
            max: maxMs.toDouble(),
            onChanged: dur > Duration.zero
                ? (v) => _seek(Duration(milliseconds: v.round()))
                : null,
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
