// ignore_for_file: deprecated_member_use, invalid_use_of_visible_for_testing_member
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
import '../../core/feature_registry.dart';
import '../../core/media3_diagnostics.dart';
import '../../core/media3_playback.dart';
import '../../core/playback_engine.dart';
import '../../core/providers.dart';
import '../../core/util/back_key_latch.dart';
import '../../core/util/controls_hide_timer.dart';
import '../../core/util/deferred_resume.dart';
import '../../core/util/playback_seek.dart';
import '../../core/media3_subtitles.dart';
import '../../core/util/subtitle_captions.dart';
import '../../core/util/text.dart';
import '../../data/net.dart';
import 'control_key_activity.dart';
import 'play_queue.dart';
import 'player_service.dart';
import 'seek_action_button.dart';
import 'subtitle_caption.dart';
import 'subtitle_style_dialog.dart';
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

class _State extends ConsumerState<PlayerPage> with WidgetsBindingObserver {
  late final repo = ref.read(repoProvider);
  late final PlayerService ps;
  late PlaybackEnginePreference _enginePreference;
  late PlaybackEngine _engine;
  media3.VideoPlayerController? _media3;
  media3.VideoPlayerController? _resumeSeekController;
  Duration? _media3SeekableDuration;
  List<media3.VideoAudioTrack> _media3AudioTracks = [];
  final _media3SubtitleBridge = Media3SubtitleBridge();
  final _media3PlaybackBridge = Media3PlaybackBridge();
  List<Media3SubtitleTrack> _media3SubtitleTracks = const [];
  List<String> _media3NativeSubtitleCues = const [];
  StreamSubscription<List<String>>? _media3SubtitleCueSubscription;
  String? _selectedMedia3SubtitleTrackId;
  String? _media3SubtitleBridgeError;
  List<SubtitleCue> _media3SubtitleCues = const [];
  String? _media3SubtitleName;
  bool _media3SubtitlesEnabled = true, _modalActive = false;
  bool _mpvInitialized = false, _fallbackInProgress = false;
  String? errorMessage;
  late int index = widget.index;
  late PlayEntry entry = widget.queue.entryAt(widget.index);
  late SubStyle sub = ref.read(settingsProvider).subStyle;

  AspectMode aspect = AspectMode.fit;
  bool controls = true, buffering = false, showNext = false;
  bool _completionHandled = false;
  final _backKeyLatch = BackKeyLatch();
  final _deferredResume = DeferredResume();
  final _resumeGuard = ResumeProgressGuard();
  final _scrub = TimelineScrub();
  int _scrubRepeats = 0;
  final _seekQueue = SerialSeekQueue();
  final _seekabilityProbes =
      SeekableDurationProbeRegistry<media3.VideoPlayerController>();
  Timer? _seekableDurationTimer;
  DateTime? _lastSeekabilityProbeAt;
  late final _hide = ControlsHideTimer(() {
    if (mounted) _dismissControls();
  });
  bool _adjustingSlider = false;
  final _controlPointers = <int>{};
  Duration? _pendingSeekTarget;
  Timer? _pendingSeekResetTimer;
  final _subs = <StreamSubscription<dynamic>>[];
  final _focus = FocusNode();
  final _controlsFocus = FocusNode(debugLabel: 'player-controls');
  final _firstControlFocus = FocusNode(debugLabel: 'player-controls-first');
  final _controlsOverlayKey = GlobalKey();
  bool _androidTv = false;
  Size? _media3Viewport;
  int _lastSave = 0;
  double _preMute = 100;

  bool get _hasNext => index + 1 < widget.queue.length;
  bool get _mobile => Platform.isAndroid || Platform.isIOS;
  bool get _usingMedia3 => _engine == PlaybackEngine.media3;
  String get _engineScope => playbackPreferenceScope(
        platform: Platform.operatingSystem,
        isTv: _androidTv,
        section: entry.item?.section ?? (entry.live ? Section.live : Section.movie),
      );
  Duration get _position =>
      _usingMedia3 ? (_media3?.value.position ?? Duration.zero) : ps.player.state.position;
  Duration get _duration =>
      _usingMedia3 ? (_media3?.value.duration ?? Duration.zero) : ps.player.state.duration;
  Duration get _seekDuration =>
      _usingMedia3 ? (_media3SeekableDuration ?? Duration.zero) : _duration;
  double get _volume =>
      _usingMedia3 ? ((_media3?.value.volume ?? 1) * 100) : ps.player.state.volume;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _media3;
    if (state == AppLifecycleState.resumed && controller != null) {
      _startSeekableDurationPolling(controller);
    } else {
      _stopSeekableDurationPolling();
    }
  }

  Future<void> _boot() async {
    _androidTv = await isAndroidTvDevice();
    _enginePreference = ref.read(settingsProvider).playbackEngineFor(_engineScope);
    _engine = choosePlaybackEngine(
      preference: _enginePreference,
      isAndroid: Platform.isAndroid,
      isAndroidTv: _androidTv,
    );
    if (_usingMedia3) {
      try {
        await _openMedia3(entry, widget.start);
      } catch (error) {
        await _disposeMedia3();
        if (_enginePreference == PlaybackEnginePreference.auto &&
            shouldFallbackToLibmpv(error.toString())) {
          await _fallbackToMpv(widget.start);
        } else if (mounted) {
          setState(() =>
              errorMessage = 'Media3 başlatılamadı; kaynağı veya motoru denetleyin.');
        }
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
    _openEpoch.bump();
    _clearPendingSeek();
    index = i;
    entry = widget.queue.entryAt(i);
    _completionHandled = false;
    errorMessage = null;
    showNext = false;
    _media3SubtitleCues = const [];
    _media3NativeSubtitleCues = const [];
    _media3SubtitleTracks = const [];
    _selectedMedia3SubtitleTrackId = null;
    _media3SubtitleBridgeError = null;
    _media3SubtitleName = null;
    _media3SubtitlesEnabled = true;
    if (entry.item != null) repo.addHistory(entry.item!, epTitle: entry.epTitle);
    if (mounted) setState(() {});
    if (_usingMedia3) {
      try {
        await _openMedia3(entry, start);
      } catch (error) {
        if (_enginePreference == PlaybackEnginePreference.auto &&
            shouldFallbackToLibmpv(error.toString())) {
          await _fallbackToMpv(start);
        } else if (mounted) {
          setState(() => errorMessage =
              'Media3 bu kaynağı oynatamadı; kaynağı veya motoru denetleyin.');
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
      viewType: media3.VideoViewType.textureView,
    );
    _media3 = controller;
    await controller.initialize();
    if (!mounted || !identical(_media3, controller)) return;
    controller.addListener(_onMedia3Changed);
    if (Platform.isAndroid) await _attachMedia3Subtitles(controller);
    if (!mounted || !identical(_media3, controller)) return;
    if (start != null && start > Duration.zero) {
      _resumeGuard.arm(start);
      _deferredResume.start(
        position: start,
        onSeek: (target) {
          if (mounted && identical(_media3, controller)) {
            unawaited(_resumeMedia3(controller, target));
          }
        },
        onTimeout: () {
          if (mounted && identical(_media3, controller)) {
            _notifyUnknownDuration();
          }
        },
      );
    }
    _startSeekableDurationPolling(controller);
    if (controller.isAudioTrackSupportAvailable()) {
      final audioTracks = await controller.getAudioTracks();
      if (!mounted || !identical(_media3, controller)) return;
      _media3AudioTracks = audioTracks;
    }
    if (!mounted || !identical(_media3, controller)) return;
    await controller.play();
    if (mounted && identical(_media3, controller)) setState(() {
      buffering = controller.value.isBuffering;
      errorMessage = null;
    });
  }

  void _onMedia3Changed() {
    final controller = _media3;
    if (controller == null || !mounted) return;
    final value = controller.value;
    if (value.hasError) {
      _cancelDeferredResume();
      _stopSeekableDurationPolling();
    }
    if (value.hasError &&
        _enginePreference == PlaybackEnginePreference.auto &&
        shouldFallbackToLibmpv(value.errorDescription) &&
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
    _cancelDeferredResume();
    _stopSeekableDurationPolling();
    final controller = _media3;
    _media3 = null;
    _userSeekGeneration++;
    _media3SeekableDuration = null;
    _lastSeekabilityProbeAt = null;
    _media3AudioTracks = [];
    final cueSubscription = _media3SubtitleCueSubscription;
    _media3SubtitleCueSubscription = null;
    await cueSubscription?.cancel();
    _media3SubtitleTracks = const [];
    _media3NativeSubtitleCues = const [];
    _selectedMedia3SubtitleTrackId = null;
    _media3SubtitleBridgeError = null;
    if (controller != null) {
      controller.removeListener(_onMedia3Changed);
      await controller.dispose();
    }
  }

  Future<void> _attachMedia3Subtitles(
    media3.VideoPlayerController controller,
  ) async {
    final playerId = controller.playerId;
    _media3SubtitleCueSubscription = _media3SubtitleBridge.cues(playerId).listen(
      (cues) {
        if (!mounted || !identical(_media3, controller)) return;
        setState(() => _media3NativeSubtitleCues = cues);
      },
      onError: (Object _, StackTrace __) {
        if (!mounted || !identical(_media3, controller)) return;
        setState(() {
          _media3SubtitleBridgeError = 'Media3 altyazı verisi okunamadı.';
        });
      },
    );
    await _refreshMedia3SubtitleTracks(controller);
  }

  Future<void> _refreshMedia3SubtitleTracks(
    media3.VideoPlayerController controller,
  ) async {
    try {
      final tracks = await _media3SubtitleBridge.tracks(controller.playerId);
      if (!mounted || !identical(_media3, controller)) return;
      final sorted = [...tracks]..sort(compareMedia3SubtitleTracks);
      String? selectedId;
      for (final track in tracks) {
        if (track.selected) {
          selectedId = track.id;
          break;
        }
      }
      setState(() {
        _media3SubtitleTracks = sorted;
        _selectedMedia3SubtitleTrackId = selectedId;
        _media3SubtitleBridgeError = null;
      });
    } on PlatformException {
      if (mounted && identical(_media3, controller)) {
        setState(() {
          _media3SubtitleBridgeError = 'Media3 altyazı parça bilgisi alınamadı.';
        });
      }
    } on MissingPluginException {
      if (mounted && identical(_media3, controller)) {
        setState(() {
          _media3SubtitleBridgeError = 'Bu Android oynatıcı altyazı parçası sunmuyor.';
        });
      }
    } on FormatException {
      if (mounted && identical(_media3, controller)) {
        setState(() {
          _media3SubtitleBridgeError = 'Media3 altyazı parça bilgisi geçersiz.';
        });
      }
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

  int _userSeekGeneration = 0;
  final _openEpoch = PlaybackEpoch();

  Future<void> _seek(Duration position) {
    _userSeekGeneration++;
    final controller = _media3;
    final engine = _usingMedia3;
    final epoch = _openEpoch.value;
    return runUserSeek(
      queue: _seekQueue,
      cancelDeferredResume: _cancelDeferredResume,
      operation: () async {
        if (!mounted ||
            !_openEpoch.isCurrent(epoch) ||
            _usingMedia3 != engine ||
            !identical(_media3, controller)) {
          return;
        }
        await _seekNow(position, epoch: epoch);
      },
    );
  }

  Future<void> _seekNow(
    Duration position, {
    bool refreshSeekability = true,
    int? epoch,
  }) async {
    final controller = _media3;
    final openEpoch = epoch ?? _openEpoch.value;
    if (_usingMedia3 && controller != null && refreshSeekability) {
      await _refreshSeekableDuration(controller);
      if (!mounted ||
          !identical(_media3, controller) ||
          !_openEpoch.isCurrent(openEpoch)) {
        return;
      }
    }
    final target = clampSeekPosition(position, _seekDuration);
    if (target == null) {
      _notifyUnknownDuration();
      return;
    }
    if (!_openEpoch.isCurrent(openEpoch)) return;
    _setPendingSeekTarget(target);
    if (_usingMedia3) {
      if (controller == null) return;
      await controller.seekTo(target);
      if (!mounted ||
          !identical(_media3, controller) ||
          !_openEpoch.isCurrent(openEpoch)) {
        return;
      }
    } else {
      await ps.player.seek(target);
      if (!mounted || !_openEpoch.isCurrent(openEpoch)) return;
    }
    _resumeGuard.release();
  }

  Future<void> _seekBy(Duration delta) {
    _userSeekGeneration++;
    final controller = _media3;
    final requestedIndex = index;
    final requestedEngine = _usingMedia3;
    final requestedEpoch = _openEpoch.value;
    bool isCurrent() =>
        mounted &&
        _openEpoch.isCurrent(requestedEpoch) &&
        index == requestedIndex &&
        _usingMedia3 == requestedEngine &&
        identical(_media3, controller);

    return runUserSeek(
      queue: _seekQueue,
      cancelDeferredResume: _cancelDeferredResume,
      operation: () async {
        if (!isCurrent()) return;
        if (requestedEngine && controller != null) {
          final target = await seekMedia3Relative(
            controller: controller,
            pendingTarget: () => _pendingSeekTarget,
            delta: delta,
            isCurrent: isCurrent,
            onTarget: _setPendingSeekTarget,
            refreshDuration: () => _refreshSeekableDuration(controller),
          );
          if (target == null && isCurrent()) _notifyUnknownDuration();
          if (target != null && isCurrent()) _resumeGuard.release();
          return;
        }

        final target = nextSeekTarget(
          current: _position,
          pending: _pendingSeekTarget,
          delta: delta,
          duration: _seekDuration,
        );
        if (target == null) {
          _notifyUnknownDuration();
          return;
        }
        await _seekNow(target,
            refreshSeekability: false, epoch: requestedEpoch);
      },
    );
  }

  void _setPendingSeekTarget(Duration target) {
    _pendingSeekTarget = target;
    _pendingSeekResetTimer?.cancel();
    _pendingSeekResetTimer = Timer(const Duration(milliseconds: 1500), () {
      _pendingSeekTarget = null;
      _pendingSeekResetTimer = null;
    });
  }

  void _clearPendingSeek() {
    _pendingSeekResetTimer?.cancel();
    _pendingSeekResetTimer = null;
    _pendingSeekTarget = null;
  }

  void _observeSeekPosition(Duration position) {
    final target = _pendingSeekTarget;
    if (target == null ||
        (position.inMilliseconds - target.inMilliseconds).abs() > 1500) {
      return;
    }
    _clearPendingSeek();
  }

  Future<void> _pollSeekableDuration(
    media3.VideoPlayerController controller,
  ) async {
    if (!mounted || !identical(_media3, controller)) return;
    if (_seekabilityProbes.hasActive(controller)) {
      await _seekabilityProbes.run(controller, () async => null);
      return;
    }
    await _querySeekableDuration(controller);
  }

  Future<void> _querySeekableDuration(
    media3.VideoPlayerController controller,
  ) async {
    _lastSeekabilityProbeAt = DateTime.now();
    try {
      final duration = await _seekabilityProbes.run(
        controller,
        () => _media3PlaybackBridge
            .seekableDuration(controller.playerId)
            .timeout(const Duration(seconds: 2)),
      );
      _acceptSeekableDuration(controller, duration);
    } on PlatformException {
      _clearSeekableDuration(controller);
    } on MissingPluginException {
      _clearSeekableDuration(controller);
    } on FormatException {
      _clearSeekableDuration(controller);
    } on TimeoutException {
      _clearSeekableDuration(controller);
    }
  }

  void _acceptSeekableDuration(
    media3.VideoPlayerController controller,
    Duration? duration,
  ) {
    if (!mounted || !identical(_media3, controller)) return;
    final changed = _media3SeekableDuration != duration;
    _media3SeekableDuration = duration;
    if (duration != null) {
      applyMedia3SeekableDuration(controller, duration);
      _deferredResume.durationAvailable(duration);
    }
    if (changed) setState(() {});
  }

  void _clearSeekableDuration(media3.VideoPlayerController controller) {
    if (!mounted ||
        !identical(_media3, controller) ||
        _media3SeekableDuration == null) {
      return;
    }
    setState(() => _media3SeekableDuration = null);
  }

  void _stopSeekableDurationPolling() {
    _seekableDurationTimer?.cancel();
    _seekableDurationTimer = null;
  }

  void _startSeekableDurationPolling(
    media3.VideoPlayerController controller,
  ) {
    if (!mounted ||
        !identical(_media3, controller) ||
        _seekableDurationTimer != null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.inactive ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.hidden ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.detached) {
      return;
    }
    _seekableDurationTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(
        _refreshSeekableDuration(controller).then<void>((_) {}),
      ),
    );
    unawaited(_refreshSeekableDuration(controller).then<void>((_) {}));
  }

  Future<Duration?> _refreshSeekableDuration(
    media3.VideoPlayerController controller,
  ) async {
    if (!mounted || !identical(_media3, controller)) return null;
    final lastProbe = _lastSeekabilityProbeAt;
    if (_seekabilityProbes.hasActive(controller)) {
      await _pollSeekableDuration(controller);
      return _media3SeekableDuration;
    }
    if (lastProbe != null &&
        DateTime.now().difference(lastProbe) < const Duration(seconds: 1)) {
      return _media3SeekableDuration;
    }
    await _pollSeekableDuration(controller);
    return _media3SeekableDuration;
  }

  void _cancelDeferredResume() {
    _deferredResume.cancel();
  }

  Future<void> _resumeMedia3(
    media3.VideoPlayerController controller,
    Duration target,
  ) async {
    _resumeSeekController = controller;
    final generation = _userSeekGeneration;
    final epoch = _openEpoch.value;
    try {
      await _seekQueue.run(() async {
        if (!mounted ||
            generation != _userSeekGeneration ||
            !_openEpoch.isCurrent(epoch) ||
            !identical(_media3, controller)) {
          return;
        }
        await controller.seekTo(target);
        if (mounted &&
            _openEpoch.isCurrent(epoch) &&
            identical(_media3, controller)) {
          _resumeGuard.release();
        }
      });
    } finally {
      if (identical(_resumeSeekController, controller)) {
        _resumeSeekController = null;
      }
    }
  }

  void _notifyUnknownDuration() {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Bu akış şu anda kullanılabilir bir kaydırma aralığı sunmuyor.'),
      ));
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
    if (_deferredResume.isPending ||
        (_media3 != null && identical(_resumeSeekController, _media3))) {
      return;
    }
    final key = entry.progressKey;
    final dur = _duration;
    if (key == null || dur <= Duration.zero) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - _lastSave < 10000) return; // en çok 10 sn'de bir yaz
    _lastSave = now;
    final pos = _position;
    if (!_resumeGuard.allowsSave(pos)) return;
    if (pos.inMilliseconds > dur.inMilliseconds * 0.95) {
      repo.clearProgress(key); // izlenmiş say
    } else {
      repo.saveProgress(key, pos.inMilliseconds, dur.inMilliseconds);
    }
  }

  void _onPosition(Duration pos) {
    _observeSeekPosition(pos);
    if (entry.live) return;
    _saveProgress();
    final dur = _duration;
    final near = _hasNext && dur > Duration.zero && dur - pos < const Duration(seconds: 40);
    if (near != showNext && mounted) setState(() => showNext = near);
  }

  void _poke() {
    if (!controls && mounted) setState(() => controls = true);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hide.reset(
      suspended: _modalActive || _adjustingSlider || _controlPointers.isNotEmpty,
    );
  }

  void _dismissControls() {
    _hide.cancel();
    _adjustingSlider = false;
    _controlPointers.clear();
    if (!mounted) return;
    setState(() => controls = false);
    _focus.requestFocus();
  }

  // ───────────── Klavye / kumanda ─────────────
  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final k = e.logicalKey;
    final live = entry.live;
    final isBack = k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack;

    if (e is KeyUpEvent) {
      if (isBack) _backKeyLatch.release();
      return KeyEventResult.ignored;
    }
    if (e is KeyRepeatEvent && isBack) return KeyEventResult.handled;

    if (isBack) {
      if (!_backKeyLatch.acceptDown()) return KeyEventResult.handled;
      if (_scrub.isActive) {
        setState(_scrub.cancel);
        _poke();
        return KeyEventResult.handled;
      }
      if (controls) {
        _dismissControls();
      } else {
        Navigator.maybePop(context);
      }
      return KeyEventResult.handled;
    }
    if (_scrub.isActive) return _onScrubKey(e, k);
    if (!_focus.hasPrimaryFocus) return KeyEventResult.ignored;
    if (e is KeyRepeatEvent) {
      _poke();
      return KeyEventResult.handled;
    }

    void seek(int secs) {
      _seekBy(Duration(seconds: secs));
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
    return KeyEventResult.handled;
  }

  KeyEventResult _onScrubKey(KeyEvent e, LogicalKeyboardKey k) {
    final repeating = e is KeyRepeatEvent;
    final left = k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.mediaRewind;
    final right = k == LogicalKeyboardKey.arrowRight ||
        k == LogicalKeyboardKey.mediaFastForward;
    if (left || right) {
      _scrubRepeats = repeating ? _scrubRepeats + 1 : 0;
      setState(() => _scrub.adjust(left ? -1 : 1, repeatCount: _scrubRepeats));
      _poke();
      return KeyEventResult.handled;
    }
    final confirm = k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.numpadEnter;
    if (confirm && !repeating) {
      final target = _scrub.commit();
      setState(() {});
      if (target != null) unawaited(_seek(target));
      _poke();
      return KeyEventResult.handled;
    }
    return KeyEventResult.handled;
  }

  void _toggleScrub() {
    if (_scrub.isActive) {
      setState(_scrub.cancel);
      return;
    }
    final duration = _seekDuration;
    final started =
        _scrub.begin(position: _position, duration: duration);
    if (!started) {
      _notifyUnknownDuration();
      return;
    }
    _scrubRepeats = 0;
    setState(() {});
    _focus.requestFocus();
    _poke();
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
      return ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  _media3Viewport = Size(constraints.maxWidth, constraints.maxHeight);
                  final frameHeight =
                      constraints.maxHeight.isFinite && constraints.maxHeight > 0
                          ? constraints.maxHeight
                          : 720.0;
                  return FittedBox(
                    fit: fit,
                    child: SizedBox(
                      width: ratio * frameHeight,
                      height: frameHeight,
                      child: media3.VideoPlayer(controller),
                    ),
                  );
                },
              ),
            ),
            if (_media3SubtitlesEnabled &&
                (_media3SubtitleCues.isNotEmpty ||
                    _media3NativeSubtitleCues.isNotEmpty))
              ValueListenableBuilder<media3.VideoPlayerValue>(
                valueListenable: controller,
                builder: (context, value, _) => _media3Caption(value.position),
              ),
          ],
        ),
      );
    }
    final c = ps.controller;
    final cfg = SubtitleViewConfiguration(
      style: TextStyle(
        fontSize: sub.size,
        height: 1.3,
        color: Color(sub.color),
        backgroundColor: sub.box
            ? Colors.black.withValues(alpha: sub.backgroundOpacity)
            : null,
        shadows: sub.outline
            ? const [Shadow(blurRadius: 3, color: Colors.black)]
            : null,
      ),
      textAlign: TextAlign.center,
      padding: EdgeInsets.fromLTRB(16, 0, 16, (48 + sub.position * 44).toDouble()),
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

  Widget _media3Caption(Duration position) {
    if (!_media3SubtitlesEnabled) return const SizedBox.expand();
    if (_media3NativeSubtitleCues.isNotEmpty) {
      return SubtitleCaption(text: _media3NativeSubtitleCues.join('\n'), style: sub);
    }
    SubtitleCue? active;
    for (final cue in _media3SubtitleCues) {
      if (position >= cue.start && position < cue.end) {
        active = cue;
        break;
      }
    }
    if (active == null) return const SizedBox.expand();
    return SubtitleCaption(text: active.text, style: sub);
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
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.hardEdge,
              children: [
                Positioned.fill(child: RepaintBoundary(child: _video())),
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
                        child: Text(errorMessage!,
                            style: const TextStyle(color: Colors.white)),
                      ),
                    ),
                  ),
                if (controls)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Focus(
                      focusNode: _controlsFocus,
                      child: ControlKeyActivity(
                        focusNode: _controlsFocus,
                        onActivity: _scheduleHide,
                        child: Listener(
                          onPointerDown: (event) {
                            _controlPointers.add(event.pointer);
                            _poke();
                          },
                          onPointerUp: (event) {
                            _controlPointers.remove(event.pointer);
                            if (controls) _poke();
                          },
                          onPointerCancel: (event) {
                            _controlPointers.remove(event.pointer);
                            if (controls) _poke();
                          },
                          child: FocusTraversalGroup(
                            policy: ReadingOrderTraversalPolicy(),
                            child: _overlay(),
                          ),
                        ),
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
    if (value == 'clear' || value == 'toggle') {
      setState(() {
        if (value == 'clear') {
          _media3SubtitleCues = const [];
          _media3SubtitleName = null;
          _media3SubtitlesEnabled = true;
        } else {
          _media3SubtitlesEnabled = !_media3SubtitlesEnabled;
        }
      });
      return;
    }
    if (value == 'style') {
      await _styleDialog();
      return;
    }
    final controller = _media3;
    if (controller == null) return;
    if (value == 'refreshTracks') {
      await _refreshMedia3SubtitleTracks(controller);
      return;
    }
    if (value == 'disableNative') {
      try {
        await _media3SubtitleBridge.disableTracks(controller.playerId);
        if (mounted) {
          setState(() {
            _selectedMedia3SubtitleTrackId = null;
            _media3NativeSubtitleCues = const [];
            _media3SubtitleTracks = [
              for (final track in _media3SubtitleTracks)
                track.copyWith(selected: false),
            ];
          });
        }
      } on PlatformException {
        _showMedia3SubtitleError('Gömülü altyazı kapatılamadı.');
      }
      return;
    }
    if (value.startsWith('track:')) {
      final idParts = value.substring('track:'.length).split(':');
      if (idParts.length != 2) return;
      final groupIndex = int.tryParse(idParts[0]);
      final trackIndex = int.tryParse(idParts[1]);
      if (groupIndex == null || trackIndex == null) return;
      Media3SubtitleTrack? selected;
      for (final track in _media3SubtitleTracks) {
        if (track.groupIndex == groupIndex && track.trackIndex == trackIndex) {
          selected = track;
          break;
        }
      }
      final selectedTrack = selected;
      if (selectedTrack == null) return;
      try {
        await _media3SubtitleBridge.selectTrack(controller.playerId, selectedTrack);
        if (mounted) {
          setState(() {
            _selectedMedia3SubtitleTrackId = selectedTrack.id;
            _media3SubtitleTracks = [
              for (final track in _media3SubtitleTracks)
                track.copyWith(selected: track.id == selectedTrack.id),
            ];
            _media3SubtitleCues = const [];
            _media3SubtitleName = null;
            _media3SubtitlesEnabled = true;
          });
        }
      } on PlatformException {
        _showMedia3SubtitleError('Media3 altyazı parçası seçilemedi.');
      }
      return;
    }
    if (value != 'file') return;
    final picked = await FilePicker.platform.pickFiles(type: FileType.any);
    final path = picked?.files.single.path;
    if (path == null) return;
    final lowerPath = path.toLowerCase();
    if (!lowerPath.endsWith('.srt') && !lowerPath.endsWith('.vtt')) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Yalnızca SRT veya WebVTT altyazısı desteklenir.')),
        );
      }
      return;
    }
    final subtitleFile = File(path);
    if (await subtitleFile.length() > 5 * 1024 * 1024) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Altyazı dosyası 5 MiB sınırını aşıyor.')),
        );
      }
      return;
    }
    final contents = await subtitleFile.readAsString();
    final cues = parseSubtitleCues(contents);
    if (cues.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Altyazı dosyasında okunabilir zamanlı metin bulunamadı.')),
        );
      }
      return;
    }
    if (mounted) {
      try {
        await _media3SubtitleBridge.disableTracks(controller.playerId);
        setState(() {
          _selectedMedia3SubtitleTrackId = null;
          _media3NativeSubtitleCues = const [];
          _media3SubtitleCues = cues;
          _media3SubtitleName = File(path).uri.pathSegments.last;
          _media3SubtitlesEnabled = true;
        });
      } on PlatformException {
        _showMedia3SubtitleError('Önceki Media3 altyazısı kapatılamadı.');
      }
    }
  }

  void _showMedia3SubtitleError(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _showSubtitleStudio() async {
    _hide.cancel();
    _modalActive = true;
    final names = media3SubtitleTrackDisplayNames(_media3SubtitleTracks);
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Altyazı Stüdyosu'),
        children: [
          if (_media3SubtitleTracks.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: Text(
                _media3SubtitleBridgeError ??
                    'Bu akışta seçilebilir yazı altyazısı bulunamadı. '
                        'Görüntü tabanlı (bitmap) parçalar bu oynatıcıda listelenmez.',
              ),
            ),
          for (final track in _media3SubtitleTracks)
            ListTile(
              autofocus: track.id == _selectedMedia3SubtitleTrackId,
              leading: Icon(_selectedMedia3SubtitleTrackId == track.id
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked),
              title: Text(names[track.id] ?? track.displayName),
              subtitle: Text(track.mimeType),
              onTap: () => Navigator.pop(context, 'track:${track.id}'),
            ),
          ListTile(
            leading: const Icon(Icons.subtitles_off_outlined),
            title: const Text('Gömülü/HLS altyazıyı kapat'),
            onTap: () => Navigator.pop(context, 'disableNative'),
          ),
          ListTile(
            leading: const Icon(Icons.refresh),
            title: const Text('Altyazı parçalarını yenile'),
            onTap: () => Navigator.pop(context, 'refreshTracks'),
          ),
          ListTile(
            leading: const Icon(Icons.file_open_outlined),
            title: const Text('Harici SRT/VTT yükle…'),
            onTap: () => Navigator.pop(context, 'file'),
          ),
          if (_media3SubtitleName != null || _selectedMedia3SubtitleTrackId != null)
            ListTile(
              leading: Icon(_media3SubtitlesEnabled
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined),
              title: Text(_media3SubtitlesEnabled
                  ? 'Altyazıyı gizle'
                  : 'Altyazıyı göster'),
              onTap: () => Navigator.pop(context, 'toggle'),
            ),
          if (_media3SubtitleName != null)
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Harici altyazıyı kaldır'),
              onTap: () => Navigator.pop(context, 'clear'),
            ),
          ListTile(
            leading: const Icon(Icons.format_size),
            title: const Text('Altyazı görünümü…'),
            onTap: () => Navigator.pop(context, 'style'),
          ),
        ],
      ),
    );
    _modalActive = false;
    if (choice != null && mounted) await _onMedia3SubMenu(choice);
    if (mounted) _poke();
  }

  Future<void> _showDiagnostics() async {
    _hide.cancel();
    _modalActive = true;
    final controller = _media3;
    Media3VideoDiagnostics? nativeVideo;
    if (_usingMedia3 && controller != null) {
      try {
        nativeVideo =
            await _media3PlaybackBridge.videoDiagnostics(controller.playerId);
      } catch (_) {
        nativeVideo = null;
      }
      if (!mounted) return;
    }
    final size = _usingMedia3
        ? controller?.value.size
        : Size(
            (ps.player.state.width ?? 0).toDouble(),
            (ps.player.state.height ?? 0).toDouble(),
          );
    final resolution = size == null || size.isEmpty
        ? 'Bilinmiyor'
        : '${size.width.round()} × ${size.height.round()}';
    final viewport = _media3Viewport;
    final viewportSize = viewport == null ||
            !viewport.width.isFinite ||
            !viewport.height.isFinite
        ? 'Bilinmiyor'
        : '${viewport.width.round()} × ${viewport.height.round()} dp';
    final sourceAspect = size == null || size.isEmpty
        ? 'Bilinmiyor'
        : (size.width / size.height).toStringAsFixed(3);
    final display = MediaQuery.sizeOf(context);
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final displayPixels =
        '${(display.width * pixelRatio).round()} × ${(display.height * pixelRatio).round()} px';
    final overlayRenderObject =
        _controlsOverlayKey.currentContext?.findRenderObject();
    final overlaySize =
        overlayRenderObject is RenderBox ? overlayRenderObject.size : null;
    final overlaySizeText = overlaySize == null || overlaySize.isEmpty
        ? 'Bilinmiyor'
        : '${overlaySize.width.round()} × ${overlaySize.height.round()} dp';
    final subtitleCueActive = _media3NativeSubtitleCues.isNotEmpty ||
        _media3SubtitleCues.any(
          (cue) => _position >= cue.start && _position < cue.end,
        );
    final subtitleOverlay = !_media3SubtitlesEnabled
        ? 'Kapalı'
        : _usingMedia3
            ? (subtitleCueActive ? 'Metin olayı etkin' : 'Etkin; metin olayı yok')
            : 'libmpv; görünürlük bilgisi sunulmuyor';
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
            if (_usingMedia3) const Text('Görüntü yüzeyi: Flutter texture (SurfaceProducer)'),
            Text('Çözünürlük: $resolution'),
            Text('Kaynak oranı: $sourceAspect'),
            Text('Ölçekleme: ${aspect.label}'),
            Text('Ekran: ${display.width.round()} × ${display.height.round()} dp ($displayPixels; DPR ${pixelRatio.toStringAsFixed(2)})'),
            if (_usingMedia3) Text('Görüntü alanı: $viewportSize'),
            Text('Kontrol katmanı: ${controls ? 'Görünür' : 'Gizli'} • $overlaySizeText'),
            Text('Altyazı katmanı: $subtitleOverlay'),
            if (_usingMedia3 && nativeVideo != null)
              for (final line in nativeVideo.lines()) Text(line)
            else
              const Text('Codec bilgisi: Bilinmiyor (bu motor sunmuyor)'),
            const SizedBox(height: 8),
            const Text(
              'TCL karşılaştırma listesi (kök neden kanıtı değildir):\n'
              '• Aynı DRM\'siz yerel klibi başka cihazda ve TCL\'de deneyin.\n'
              '• Kontrol katmanı açık/kapalı; sığdır/yakınlaştır ile karşılaştırın.\n'
              '• Codec/çözücü satırlarını kaydedin; URL veya kimlik bilgisi kaydetmeyin.\n'
              '• Ekran görüntüsü ayrı/korumalı yüzeyleri içermeyebilir; fotoğrafla doğrulayın.',
            ),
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
    _modalActive = false;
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
        onOpened: () {
          _modalActive = true;
          _hide.cancel();
        },
        onCanceled: () {
          _modalActive = false;
          _poke();
        },
        onSelected: (v) async {
          _hide.cancel();
          try {
            await onSel(v);
          } finally {
            _modalActive = false;
            if (mounted) _poke();
          }
        },
      );

  Widget _overlay() {
    final title = entry.epTitle != null ? '${entry.title} — ${entry.epTitle}' : entry.title;
    final tracks = ps.player.state.tracks;
    final media3SubtitleTrackNames =
        media3SubtitleTrackDisplayNames(_media3SubtitleTracks);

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
              SeekActionButton(
                tooltip: '10 saniye geri',
                icon: Icons.replay_10,
                duration: _seekDuration,
                controller: _usingMedia3 ? _media3 : null,
                canSeek: _usingMedia3 ? _media3SeekableDuration != null : null,
                onPressed: () => _seekBy(const Duration(seconds: -10)),
              ),
            if (!entry.live)
              IconButton(
                tooltip: _scrub.isActive
                    ? 'Zaman hedefini iptal et'
                    : 'Zaman çizelgesini ayarla',
                icon: Icon(
                  _scrub.isActive ? Icons.close : Icons.linear_scale,
                  color: Colors.white,
                ),
                onPressed: _toggleScrub,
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
              SeekActionButton(
                tooltip: '10 saniye ileri',
                icon: Icons.forward_10,
                duration: _seekDuration,
                controller: _usingMedia3 ? _media3 : null,
                canSeek: _usingMedia3 ? _media3SeekableDuration != null : null,
                onPressed: () => _seekBy(const Duration(seconds: 10)),
              ),
            if (entry.live &&
                FeatureRegistry.availability(TamgaFeature.streamRecording) ==
                    FeatureAvailability.notImplemented)
              const IconButton(
                tooltip: 'Kayıt bu sürümde desteklenmiyor',
                onPressed: null,
                icon: Icon(Icons.fiber_manual_record),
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
              IconButton(
                tooltip: 'Altyazı Stüdyosu',
                icon: const Icon(Icons.subtitles_outlined, color: Colors.white),
                onPressed: _showSubtitleStudio,
              ),
            if (false)
              _menu<String>(
                Icons.subtitles_outlined,
                'Altyazı',
                [
                for (final track in _media3SubtitleTracks)
                  PopupMenuItem(
                    value: 'track:${track.id}',
                    child: Row(
                      children: [
                        Expanded(child: Text(media3SubtitleTrackNames[track.id]!)),
                        if (_selectedMedia3SubtitleTrackId == track.id)
                          const Icon(Icons.check, size: 18),
                      ],
                    ),
                  ),
                if (_media3SubtitleTracks.isEmpty)
                  PopupMenuItem<String>(
                    enabled: false,
                    child: Text(
                      _media3SubtitleBridgeError ??
                          'Bu akışta seçilebilir yazı altyazısı bulunamadı.',
                    ),
                  ),
                const PopupMenuItem<String>(
                  value: 'disableNative',
                  child: Text('Gömülü/HLS altyazıyı kapat'),
                ),
                const PopupMenuItem<String>(
                  value: 'refreshTracks',
                  child: Text('Altyazı parçalarını yenile'),
                ),
                const PopupMenuItem<String>(
                    value: 'file', child: Text('Harici SRT/VTT yükle…')),
                if (_media3SubtitleName != null ||
                    _selectedMedia3SubtitleTrackId != null)
                  PopupMenuItem<String>(
                    value: 'toggle',
                    child: Text(
                      _media3SubtitlesEnabled
                          ? 'Altyazıyı gizle'
                          : 'Altyazıyı göster',
                    ),
                  ),
                if (_media3SubtitleName != null)
                  const PopupMenuItem<String>(
                      value: 'clear', child: Text('Harici altyazıyı kaldır')),
                const PopupMenuDivider(),
                const PopupMenuItem<String>(
                    value: 'style', child: Text('Altyazı görünümü…')),
                ],
                _onMedia3SubMenu,
              )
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

    return Material(
      key: _controlsOverlayKey,
      color: Colors.black.withValues(alpha: .9),
      borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 140),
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
                if (!entry.live && _scrub.isActive)
                  const Text(
                    'Hedef ayarlanıyor: ◀ ▶ değiştir • OK uygula • Geri iptal',
                    style: TextStyle(color: Colors.amberAccent, fontSize: 12),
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
    Widget build(Duration livePos, Duration dur) {
      final pos = _scrub.target ?? livePos;
      final maxMs = dur.inMilliseconds <= 0 ? 1 : dur.inMilliseconds;
      return Row(children: [
        const SizedBox(width: 12),
        Text(dur > Duration.zero ? fmtDuration(pos) : 'Bilinmiyor',
            style: TextStyle(
                color: _scrub.isActive ? Colors.amberAccent : Colors.white,
                fontWeight: _scrub.isActive ? FontWeight.bold : null)),
        Expanded(
          child: Slider(
            value: pos.inMilliseconds.clamp(0, maxMs).toDouble(),
            max: maxMs.toDouble(),
            onChanged: dur > Duration.zero
                ? (v) {
                    _poke();
                    _seek(Duration(milliseconds: v.round()));
                  }
                : null,
            onChangeStart: (_) {
              _adjustingSlider = true;
              _poke();
            },
            onChangeEnd: (_) {
              _adjustingSlider = false;
              _poke();
            },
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
        builder: (context, value, _) =>
            build(value.position, _media3SeekableDuration ?? Duration.zero),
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
    await showDialog<void>(
      context: context,
      builder: (_) => SubtitleStyleDialog(
        initialStyle: sub,
        onChanged: (style) {
          if (!mounted) return;
          setState(() => sub = style);
          ref.read(settingsProvider).subStyle = style;
        },
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hide.cancel();
    _stopSeekableDurationPolling();
    _clearPendingSeek();
    _saveProgress(force: true);
    _cancelDeferredResume();
    for (final s in _subs) {
      s.cancel();
    }
    _focus.dispose();
    _controlsFocus.dispose();
    _firstControlFocus.dispose();
    unawaited(_disposeMedia3());
    ps.dispose();
    WakelockPlus.disable();
    if (_mobile) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }
}
