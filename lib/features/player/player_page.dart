// ignore_for_file: deprecated_member_use, invalid_use_of_visible_for_testing_member
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/models.dart';
import '../../core/device_profile.dart';
import '../../core/feature_registry.dart';
import '../../core/media3_diagnostics.dart';
import '../../core/media3_playback.dart';
import '../../core/playback_engine.dart';
import '../../core/providers.dart';
import '../../core/screen_keep_alive.dart';
import '../../core/tamga_themes.dart';
import '../../core/tamga_ui_tokens.dart';
import '../../core/util/back_key_latch.dart';
import '../../core/util/controls_hide_timer.dart';
import '../../core/util/deferred_resume.dart';
import '../../core/util/playback_seek.dart';
import '../../core/media3_subtitles.dart';
import '../../core/util/subtitle_captions.dart';
import '../../core/util/text.dart';
import '../../data/net.dart';
import '../common/widgets.dart';
import '../dvr/dvr_dialogs.dart';
import 'control_key_activity.dart';
import 'play_queue.dart';
import 'player_service.dart';
import 'remote_timeline.dart';
import 'subtitle_studio_dialog.dart';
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
  const PlayerPage({
    super.key,
    required this.queue,
    required this.index,
    this.start,
    @visibleForTesting this.debugEngine,
    @visibleForTesting this.debugAndroidTv,
    @visibleForTesting this.debugTvProbe,
  });
  final PlayQueue queue;
  final PlaybackEngine? debugEngine;
  final bool? debugAndroidTv;
  final Future<bool> Function()? debugTvProbe;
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
  // False until _boot() has picked an engine; nothing may touch libmpv before.
  bool _engineChosen = false;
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
  bool _media3SubtitlesEnabled = true,
      _modalActive = false,
      _media3TracksRefreshedAfterPlay = false,
      _popping = false;
  bool _mpvInitialized = false, _fallbackInProgress = false;
  String? errorMessage;
  late int index = widget.index;
  late PlayEntry entry = widget.queue.entryAt(widget.index);
  late SubStyle sub = ref.read(settingsProvider).subStyle;

  AspectMode aspect = AspectMode.fit;
  bool controls = true, buffering = false, showNext = false, _showInfoDrawer = false;
  bool _completionHandled = false;
  bool _quickChannelBanner = false;
  Timer? _quickBannerTimer;
  String? _activeDvrRecordingId;
  String? _focusedControlLabel;
  final _backKeyLatch = BackKeyLatch();
  final _deferredResume = DeferredResume();
  final _resumeGuard = ResumeProgressGuard();
  final _scrub = TimelineScrub();
  int _scrubRepeats = 0;
  final _seekQueue = SerialSeekQueue();
  final _seekabilityProbes =
      SeekableDurationProbeRegistry<media3.VideoPlayerController>();
  Timer? _seekableDurationTimer;
  Timer? _infoTimer;
  Media3VideoDiagnostics? _liveInfo;
  DateTime? _lastSeekabilityProbeAt;
  late final _hide = ControlsHideTimer(
    () {
      if (mounted) _dismissControls();
    },
    timeoutProvider: () =>
        Duration(seconds: ref.read(settingsProvider).controlsHideSeconds),
  );
  bool _adjustingSlider = false;
  final _controlPointers = <int>{};
  Duration? _pendingSeekTarget;
  Timer? _pendingSeekResetTimer;
  final _subs = <StreamSubscription<dynamic>>[];
  final _focus = FocusNode();
  final _controlsFocus = FocusNode(debugLabel: 'player-controls');
  final _firstControlFocus = FocusNode(debugLabel: 'player-controls-first');
  final _timelineFocus = FocusNode(debugLabel: 'player-timeline');
  final _topBackFocus = FocusNode(debugLabel: 'player-top-back');
  final _controlsOverlayKey = GlobalKey();
  bool _androidTv = false;
  bool _media3OverlayReady = false;
  Size? _media3Viewport;
  int _surfaceClearToken = 0;
  int _pendingSurfaceClears = 0;
  int _overlayClearToken = 0;
  int _pendingOverlayClears = 0;
  int _lastSave = 0;

  bool get _canShowControlsOverlay =>
      _engineChosen &&
      (!(_usingMedia3 && _androidTv) ||
          _media3OverlayReady ||
          errorMessage != null);
  bool get _overlayVisible => controls && _canShowControlsOverlay;
  double _preMute = 100;
  DateTime? _lastBackActionAt;

  bool get _hasNext => index + 1 < widget.queue.length;
  bool get _mobile => Platform.isAndroid || Platform.isIOS;
  bool get _usingMedia3 => _engine == PlaybackEngine.media3;
  String get _engineScope => playbackPreferenceScope(
        platform: Platform.operatingSystem,
        isTv: _androidTv,
        section: entry.item?.section ?? (entry.live ? Section.live : Section.movie),
      );
  Duration get _position =>
      !_engineChosen
          ? Duration.zero
          : _usingMedia3
              ? (_media3?.value.position ?? Duration.zero)
              : ps.player.state.position;
  Duration get _duration =>
      !_engineChosen
          ? Duration.zero
          : _usingMedia3
              ? (_media3?.value.duration ?? Duration.zero)
              : ps.player.state.duration;
  Duration get _seekDuration =>
      _usingMedia3 ? (_media3SeekableDuration ?? Duration.zero) : _duration;
  double get _volume =>
      !_engineChosen
          ? 100
          : _usingMedia3
              ? ((_media3?.value.volume ?? 1) * 100)
              : ps.player.state.volume;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_mobile) SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _setWakelock(true);
    final settings = ref.read(settingsProvider);
    aspect = settings.aspectMode;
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
    _androidTv = widget.debugAndroidTv ??
        await (widget.debugTvProbe ?? isAndroidTvDevice)();
    if (!mounted) return;
    _enginePreference = ref.read(settingsProvider).playbackEngineFor(_engineScope);
    _engine = widget.debugEngine ??
        choosePlaybackEngine(
          preference: _enginePreference,
          isAndroid: Platform.isAndroid,
          isAndroidTv: _androidTv,
        );
    if (!mounted) return;
    setState(() => _engineChosen = true);
    if (entry.item != null) repo.addHistory(entry.item!, epTitle: entry.epTitle);
    _infoTimer = Timer.periodic(const Duration(seconds: 2), (_) => _refreshInfo());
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
    _rebindMpvStreams();
  }

  void _rebindMpvStreams() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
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
    _scrub.cancel();
    _scrubRepeats = 0;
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
    _media3TracksRefreshedAfterPlay = false;
    _media3SubtitleName = null;
    _media3SubtitlesEnabled = true;
    _media3TracksRefreshedAfterPlay = false;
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
    if (_media3OverlayReady && mounted) {
      setState(() => _media3OverlayReady = false);
    } else {
      _media3OverlayReady = false;
    }
    await _disposeMedia3();
    // Android TV (özellikle TCL donanım çözücüsü) TextureView/SurfaceProducer üzerinde
    // 1080p alt yeşil şerit üretebildiğinden TV'de doğrudan SurfaceView (platformView) kullanılır.
    final viewType = _androidTv
        ? media3.VideoViewType.platformView
        : media3.VideoViewType.textureView;
    final media3.VideoPlayerController controller;
    if (e.url.startsWith('content://')) {
      controller = media3.VideoPlayerController.contentUri(
        Uri.parse(e.url),
        viewType: viewType,
      );
    } else if (e.url.startsWith('/') || e.url.startsWith('file://')) {
      final filePath =
          e.url.startsWith('file://') ? Uri.parse(e.url).toFilePath() : e.url;
      controller = media3.VideoPlayerController.file(
        File(filePath),
        viewType: viewType,
      );
    } else {
      controller = media3.VideoPlayerController.networkUrl(
        Uri.parse(e.url),
        httpHeaders: {
          ...e.httpHeaders,
          if (!e.httpHeaders.keys.any((key) => key.toLowerCase() == 'user-agent'))
            'User-Agent': kUserAgent,
        },
        viewType: viewType,
      );
    }
    _media3 = controller;
    await controller.initialize();
    if (!mounted || !identical(_media3, controller)) return;
    unawaited(
      _media3PlaybackBridge.setDisplayAspectMode(
        controller.playerId,
        aspect.name,
      ),
    );
    setState(() {});
    _scheduleSurfaceClear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_media3, controller)) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(_media3, controller)) return;
        setState(() => _media3OverlayReady = true);
        if (controls) _firstControlFocus.requestFocus();
      });
    });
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
    if (!entry.live && _media3SeekableDuration == null && value.duration > Duration.zero) {
      setState(() {});
      unawaited(_refreshSeekableDuration(controller));
    }
    if (Platform.isAndroid && value.isPlaying && !_media3TracksRefreshedAfterPlay) {
      _media3TracksRefreshedAfterPlay = true;
      Future<void>.delayed(const Duration(milliseconds: 1500), () {
        if (!mounted || !identical(_media3, controller)) return;
        unawaited(_refreshMedia3SubtitleTracks(controller));
        if (controller.isAudioTrackSupportAvailable()) {
          unawaited(controller.getAudioTracks().then((tracks) {
            if (mounted && identical(_media3, controller)) {
              setState(() => _media3AudioTracks = tracks);
            }
          }).catchError((Object _) {}));
        }
      });
    }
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
    _media3OverlayReady = false;
    _liveInfo = null;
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
    _media3TracksRefreshedAfterPlay = false;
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
      final requestEpoch = _openEpoch.value;
      final tracks = await _media3SubtitleBridge.tracks(controller.playerId);
      if (!mounted ||
          !ownsMedia3Response(
              current: _media3,
              requested: controller,
              epoch: _openEpoch,
              requestedEpoch: requestEpoch)) return;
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
        try {
          await _seekNow(position, epoch: epoch);
        } catch (e) {
          _reportSeekFailure(e, epoch);
        }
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
    final previousPending = _pendingSeekTarget;
    _setPendingSeekTarget(target);
    if (_usingMedia3) {
      if (controller == null) return;
      try {
        await controller.seekTo(target);
      } catch (_) {
        if (_openEpoch.isCurrent(openEpoch)) {
          _revertPendingSeekTarget(previousPending);
        }
        rethrow;
      }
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
          Duration? target;
          try {
            target = await seekMedia3Relative(
              controller: controller,
              pendingTarget: () => _pendingSeekTarget,
              delta: delta,
              isCurrent: isCurrent,
              onTarget: _setPendingSeekTarget,
              onFailed: _revertPendingSeekTarget,
              refreshDuration: () => _refreshSeekableDuration(controller),
            );
          } catch (e) {
            // Pending target was already reverted by onFailed.
            _reportSeekFailure(e, requestedEpoch);
            return;
          }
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
        try {
          await _seekNow(target,
              refreshSeekability: false, epoch: requestedEpoch);
        } catch (e) {
          _reportSeekFailure(e, requestedEpoch);
        }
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

  void _revertPendingSeekTarget(Duration? previous) {
    if (previous == null) {
      _clearPendingSeek();
    } else {
      _setPendingSeekTarget(previous);
    }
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

  void _reportSeekFailure(Object error, int epoch) {
    debugPrint('Seek failed: ${error.runtimeType}');
    if (!mounted || !_openEpoch.isCurrent(epoch)) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Konuma gidilemedi. Lütfen tekrar deneyin.'),
    ));
  }

  bool _infoQueryInFlight = false;

  Future<void> _refreshInfo() async {
    final controller = _media3;
    if (!mounted || !controls || !_usingMedia3 || controller == null) return;
    if (_infoQueryInFlight) return;
    _infoQueryInFlight = true;
    Media3VideoDiagnostics? info;
    try {
      info = await _media3PlaybackBridge.videoDiagnostics(controller.playerId);
    } catch (e) {
      debugPrint('Playback info unavailable: ${e.runtimeType}');
    } finally {
      _infoQueryInFlight = false;
    }
    // A reply for a replaced controller must never be shown for the new media.
    if (!mounted || !identical(_media3, controller)) return;
    setState(() => _liveInfo = info);
  }

  String get _formatLine {
    final info = _liveInfo;
    if (_usingMedia3) {
      final size = _media3?.value.size;
      final fallback = size == null || size.isEmpty ? null : size;
      return formatSummary(
        width: info?.videoWidth ?? info?.formatWidth ?? fallback?.width.round(),
        height: info?.videoHeight ?? info?.formatHeight ?? fallback?.height.round(),
        codec: shortCodecName(info?.sampleMimeType),
        fps: info?.frameRate,
      );
    }
    return formatSummary(
      width: ps.player.state.width,
      height: ps.player.state.height,
    );
  }

  String get _infoLine =>
      '$_formatLine • Akış hızı: ${formatStreamRate(_usingMedia3 ? _liveInfo?.measuredBytesPerSecond : null)}';

  void _setWakelock(bool on) {
    if (on) {
      TamgaScreenKeepAlive.instance.acquire('player', isPlayback: true);
    } else {
      TamgaScreenKeepAlive.instance.release('player');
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

  void _go(int i, {bool quickBanner = false}) {
    if (i < 0 || i >= widget.queue.length) return;
    _saveProgress(force: true);
    _start(i, null);
    if (quickBanner && !controls && entry.live) {
      _quickBannerTimer?.cancel();
      if (mounted) setState(() => _quickChannelBanner = true);
      _quickBannerTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _quickChannelBanner = false);
      });
    } else {
      _poke();
    }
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
      _markEpisodeWatched();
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
    _quickBannerTimer?.cancel();
    if ((!controls || _quickChannelBanner) && mounted) {
      setState(() {
        controls = true;
        _quickChannelBanner = false;
      });
    }
    _scheduleHide();
  }

  void _scheduleHide() {
    _hide.reset(
      suspended: controlsHideSuspended(
        modalActive: _modalActive || _showInfoDrawer,
        adjustingSlider: _adjustingSlider,
        scrubbing: _scrub.isActive,
        pointersDown: _controlPointers.isNotEmpty,
      ),
    );
  }

  void _scheduleSurfaceClear([int frames = 4]) {
    if (!mounted || frames <= 0) return;
    final wasIdle = _pendingSurfaceClears == 0;
    if (frames > _pendingSurfaceClears) {
      _pendingSurfaceClears = frames;
    }
    if (wasIdle) _pumpSurfaceClearFrame();
  }

  void _pumpSurfaceClearFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pendingSurfaceClears <= 0) {
        _pendingSurfaceClears = 0;
        return;
      }
      _pendingSurfaceClears--;
      setState(() => _surfaceClearToken++);
      if (_pendingSurfaceClears > 0) _pumpSurfaceClearFrame();
    });
  }

  void _scheduleOverlayClear([int frames = 3]) {
    if (!mounted || frames <= 0) return;
    final wasIdle = _pendingOverlayClears == 0;
    if (frames > _pendingOverlayClears) {
      _pendingOverlayClears = frames;
    }
    if (wasIdle) _pumpOverlayClearFrame();
  }

  void _pumpOverlayClearFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pendingOverlayClears <= 0) {
        _pendingOverlayClears = 0;
        return;
      }
      _pendingOverlayClears--;
      setState(() => _overlayClearToken++);
      if (_pendingOverlayClears > 0) _pumpOverlayClearFrame();
    });
  }

  void _dismissControls() {
    _hide.cancel();
    _backKeyLatch.release();
    _adjustingSlider = false;
    _showInfoDrawer = false;
    _focusedControlLabel = null;
    _scrub.cancel();
    _scrubRepeats = 0;
    _controlPointers.clear();
    if (!mounted) return;
    setState(() => controls = false);
    _scheduleSurfaceClear();
    _scheduleOverlayClear();
    _focus.requestFocus();
  }

  void _popPlayer() {
    if (_popping || !mounted) return;
    _popping = true;
    Navigator.of(context).pop();
  }

  bool _allowAndroidBackAction() {
    if (!Platform.isAndroid) return true;
    final now = DateTime.now();
    final last = _lastBackActionAt;
    if (last != null && now.difference(last) < const Duration(milliseconds: 260)) {
      return false;
    }
    _lastBackActionAt = now;
    return true;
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
      if (!_allowAndroidBackAction()) return KeyEventResult.handled;
      if (_showInfoDrawer) {
        setState(() => _showInfoDrawer = false);
        _poke();
        return KeyEventResult.handled;
      }
      if (_scrub.isActive) {
        setState(_scrub.cancel);
        _poke();
        return KeyEventResult.handled;
      }
      if (_overlayVisible) {
        _dismissControls();
      } else {
        _popPlayer();
      }
      return KeyEventResult.handled;
    }
    if (!_engineChosen) return KeyEventResult.handled;

    // Kanal +/- ve medya ileri/geri parça tuşları alt bar açık veya kapalı olsa da
    // odak durumundan bağımsız olarak her zaman çalışır (TCL + Mi Box uyumu).
    if (e is KeyDownEvent) {
      if (k == LogicalKeyboardKey.channelUp ||
          k == LogicalKeyboardKey.pageUp ||
          k == LogicalKeyboardKey.mediaTrackNext) {
        _go(index + 1, quickBanner: !controls && live);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.channelDown ||
          k == LogicalKeyboardKey.pageDown ||
          k == LogicalKeyboardKey.mediaTrackPrevious) {
        _go(index - 1, quickBanner: !controls && live);
        return KeyEventResult.handled;
      }
    }

    if (_scrub.isActive) return _onScrubKey(e, k);

    // Alt kontrol barı açıkken Yukarı/Aşağı geçişlerini tüm satırlar arasında
    // (Üst Geri ↔ Zaman Çizgisi ↔ Alt Buton Satırı) kilitlenmeden yönet.
    if (controls && e is KeyDownEvent && !_focus.hasPrimaryFocus) {
      if (k == LogicalKeyboardKey.arrowUp) {
        if (_timelineFocus.hasFocus) {
          _topBackFocus.requestFocus();
          _poke();
          return KeyEventResult.handled;
        }
        if (_controlsFocus.hasFocus) {
          if (!live) {
            _timelineFocus.requestFocus();
          } else {
            _topBackFocus.requestFocus();
          }
          _poke();
          return KeyEventResult.handled;
        }
      } else if (k == LogicalKeyboardKey.arrowDown) {
        if (_topBackFocus.hasFocus) {
          if (!live) {
            _timelineFocus.requestFocus();
          } else {
            _firstControlFocus.requestFocus();
          }
          _poke();
          return KeyEventResult.handled;
        }
        if (_timelineFocus.hasFocus) {
          _firstControlFocus.requestFocus();
          _poke();
          return KeyEventResult.handled;
        }
      }
    }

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
      if (live) {
        _go(index + 1, quickBanner: !controls);
        return KeyEventResult.handled;
      }
      volume(5);
    } else if (k == LogicalKeyboardKey.arrowDown) {
      if (live) {
        _go(index - 1, quickBanner: !controls);
        return KeyEventResult.handled;
      }
      volume(-5);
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
    if (!_engineChosen) return const SizedBox.expand();
    final media3Controller = _media3;
    if (_usingMedia3 && media3Controller == null) return const SizedBox.expand();
    if (_usingMedia3) {
      final controller = media3Controller!;
      if (_androidTv) {
        if (!controller.value.isInitialized) return const SizedBox.expand();
        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  _media3Viewport = Size(constraints.maxWidth, constraints.maxHeight);
                  return SizedBox.expand(child: media3.VideoPlayer(controller));
                },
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
      final nativeRatio = controller.value.aspectRatio > 0
          ? controller.value.aspectRatio
          : 16 / 9;
      final ratio = switch (aspect) {
        AspectMode.r16x9 => 16 / 9,
        AspectMode.r4x3 => 4 / 3,
        _ => nativeRatio,
      };
      final fit = switch (aspect) {
        AspectMode.fill => BoxFit.fill,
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
        shadows: subtitleShadows(sub),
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
        canPop: !_overlayVisible && !_showInfoDrawer && !_scrub.isActive,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) {
            if (_showInfoDrawer) {
              setState(() => _showInfoDrawer = false);
              _poke();
            } else if (_scrub.isActive) {
              setState(_scrub.cancel);
              _poke();
            } else if (_overlayVisible) {
              _dismissControls();
            }
          }
        },
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_overlayVisible) {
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
                Positioned.fill(
                  child: CustomPaint(
                    key: const Key('player-black-backdrop'),
                    painter: _BlackBackdropPainter(_surfaceClearToken),
                  ),
                ),
                Positioned.fill(child: _video()),
                if (entry.live) _liveThemeTopLogo(),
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
                if (!controls && _quickChannelBanner && entry.live && _engineChosen)
                  Positioned(
                    left: 16,
                    bottom: 20,
                    right: 16,
                    child: Align(
                      alignment: Alignment.bottomLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: Container(
                          key: const Key('live-quick-channel-banner'),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                          decoration: TamgaUiTokens.glassPanel(
                            context: context,
                            surfaceColor:
                                TamgaUiTokens.glassSurfaceFor(context, strong: true),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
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
                                  '${index + 1}',
                                  style: const TextStyle(
                                    color: TamgaUiTokens.focusAmber,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                              if (entry.item?.logo != null &&
                                  entry.item!.logo!.isNotEmpty) ...[
                                PosterImage(entry.item!.logo,
                                    size: 34, fit: BoxFit.contain),
                                const SizedBox(width: 10),
                              ],
                              Expanded(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      entry.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: TamgaUiTokens.textPrimary,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 15,
                                      ),
                                    ),
                                    if (entry.item != null) ...[
                                      const SizedBox(height: 2),
                                      NowNextBar(repo: repo, item: entry.item!),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_overlayVisible)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    child: _topHeaderOverlay(),
                  ),
                if (_overlayVisible && _showInfoDrawer)
                  Positioned(
                    top: 68,
                    right: 12,
                    bottom: 196,
                    child: _infoDrawerOverlay(),
                  ),
                if (_overlayVisible)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        _poke();
                        if (!_controlsFocus.hasFocus) {
                          _firstControlFocus.requestFocus();
                        }
                      },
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
                            child: _overlay(),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (!_overlayVisible && _pendingOverlayClears > 0)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        key: const Key('player-overlay-clear'),
                        painter: _OverlayClearPainter(_overlayClearToken),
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
    final requestEpoch = _openEpoch.value;
    bool owns() =>
        mounted &&
        controller != null &&
        ownsMedia3Response(
          current: _media3,
          requested: controller,
          epoch: _openEpoch,
          requestedEpoch: requestEpoch,
        );
    if (controller == null) {
      if (value == 'off') {
        setState(() {
          _media3SubtitleCues = const [];
          _media3SubtitleName = null;
          _media3SubtitlesEnabled = true;
        });
      }
      return;
    }
    if (value == 'refreshTracks') {
      await _refreshMedia3SubtitleTracks(controller);
      return;
    }
    if (value == 'off') {
      try {
        await _media3SubtitleBridge.disableTracks(controller.playerId);
        if (owns()) {
          setState(() {
            _media3SubtitleCues = const [];
            _media3SubtitleName = null;
            _media3SubtitlesEnabled = true;
            _selectedMedia3SubtitleTrackId = null;
            _media3NativeSubtitleCues = const [];
            _media3SubtitleTracks = [
              for (final track in _media3SubtitleTracks)
                track.copyWith(selected: false),
            ];
          });
        }
      } on PlatformException {
        _showMedia3SubtitleError('Altyazı kapatılamadı.');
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
        if (owns()) {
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
    if (path == null || !owns()) return;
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
    if (!owns()) return;
    final cues = parseSubtitleCues(contents);
    if (cues.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Altyazı dosyasında okunabilir zamanlı metin bulunamadı.')),
        );
      }
      return;
    }
    if (owns()) {
      try {
        await _media3SubtitleBridge.disableTracks(controller.playerId);
        if (!owns()) return;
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
    final controller = _media3;
    if (Platform.isAndroid && controller != null) {
      await _refreshMedia3SubtitleTracks(controller);
      if (!mounted) return;
    }
    final names = media3SubtitleTrackDisplayNames(_media3SubtitleTracks);
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SubtitleStudioDialog(
        tracks: _media3SubtitleTracks,
        displayNames: names,
        selectedTrackId: _selectedMedia3SubtitleTrackId,
        bridgeError: _media3SubtitleBridgeError,
        hasExternal: _media3SubtitleName != null,
        subtitlesEnabled: _media3SubtitlesEnabled,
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
      _FocusablePlayerMenu<T>(
        icon: icon,
        tooltip: tip,
        items: items,
        onFocused: (focused) {
          if (focused && mounted) {
            setState(() => _focusedControlLabel = tip);
          }
        },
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

  Widget _liveThemeTopLogo() {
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
                  width: 40,
                  height: 40,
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

  String _clockNow() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  Widget _topHeaderOverlay() {
    final title = entry.epTitle != null ? '${entry.title} — ${entry.epTitle}' : entry.title;
    final rating = entry.item?.rating ?? 0;
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 12, 20),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xCC0B0F17), Color(0x660B0F17), Colors.transparent],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            IconButton(
              key: const Key('player-top-back'),
              focusNode: _topBackFocus,
              visualDensity: VisualDensity.compact,
              tooltip: 'Geri',
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              onPressed: _popPlayer,
            ),
            if (_activeDvrRecordingId != null)
              Container(
                margin: const EdgeInsets.only(right: 8),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .72),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: TamgaUiTokens.liveRed, width: 1.3),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.fiber_manual_record,
                        color: TamgaUiTokens.liveRed, size: 11),
                    SizedBox(width: 4),
                    Text(
                      'KAYIT',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.asset(
                'assets/tamga_brand.jpg',
                width: 24,
                height: 24,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const Icon(
                  Icons.play_circle_fill,
                  size: 22,
                  color: TamgaUiTokens.tealBright,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: TamgaUiTokens.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (rating > 0)
                    Text(
                      '★ ${rating.toStringAsFixed(1)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: TamgaUiTokens.focusAmber,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: TamgaUiTokens.glassSurfaceFor(context),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: Theme.of(context).colorScheme.primary.withValues(alpha: .45),
                ),
              ),
              child: Text(
                _usingMedia3 ? 'Media3' : 'libmpv',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              _clockNow(),
              style: const TextStyle(
                color: TamgaUiTokens.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoDrawerOverlay() {
    final width = (MediaQuery.sizeOf(context).width - 24).clamp(220.0, 320.0);
    final info = _liveInfo;
    final size = _usingMedia3
        ? _media3?.value.size
        : Size(
            (ps.player.state.width ?? 0).toDouble(),
            (ps.player.state.height ?? 0).toDouble(),
          );
    final resolution = size == null || size.isEmpty
        ? 'Bilinmiyor'
        : '${size.width.round()} × ${size.height.round()}';
    return Material(
      color: Colors.transparent,
      child: Container(
        key: const Key('player-tech-drawer'),
        width: width,
        padding: const EdgeInsets.all(14),
        decoration: TamgaUiTokens.glassPanel(
          context: context,
          surfaceColor: TamgaUiTokens.glassSurfaceFor(context, strong: true),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.analytics_outlined,
                    size: 18, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Teknik Bilgiler',
                    style: TextStyle(
                      color: TamgaUiTokens.textPrimary,
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Kapat',
                  icon: const Icon(Icons.close, color: Colors.white70, size: 18),
                  onPressed: () {
                    setState(() => _showInfoDrawer = false);
                    _poke();
                  },
                ),
              ],
            ),
            const Divider(color: Colors.white12, height: 14),
            Expanded(
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  _drawerFact('Motor', _usingMedia3 ? 'Media3' : 'libmpv'),
                  _drawerFact('Çözünürlük', resolution),
                  _drawerFact('Ölçekleme', aspect.label),
                  _drawerFact(
                    'Akış hızı',
                    formatStreamRate(_usingMedia3 ? info?.measuredBytesPerSecond : null),
                  ),
                  if (_usingMedia3 && info != null)
                    for (final line in info.lines())
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          line,
                          style: const TextStyle(
                            color: TamgaUiTokens.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      )
                  else
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        'Kodek / ayrıntılı tanılama: Bilinmiyor',
                        style: TextStyle(
                          color: TamgaUiTokens.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                onPressed: () {
                  setState(() => _showInfoDrawer = false);
                  unawaited(_showDiagnostics());
                },
                icon: const Icon(Icons.description_outlined, size: 16),
                label: const Text('Detaylı rapor'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _drawerFact(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  color: TamgaUiTokens.textSecondary,
                  fontSize: 12,
                ),
              ),
            ),
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: TamgaUiTokens.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      );

  Future<void> _handleLiveRecordButton() async {
    _hide.cancel();
    _modalActive = true;
    try {
      final activeId = _activeDvrRecordingId;
      if (activeId != null) {
        await ref.read(dvrProvider).stopRecording(activeId);
        if (mounted) {
          setState(() => _activeDvrRecordingId = null);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Kayıt durduruldu ve Kayıtlar listesine eklendi.')),
          );
        }
        return;
      }
      final rec = await showDvrRecordDialog(
        context,
        ref,
        channelName: entry.title,
        streamUrl: entry.url,
        headers: entry.httpHeaders,
      );
      if (mounted && rec != null) {
        setState(() => _activeDvrRecordingId = rec.id);
      }
    } finally {
      _modalActive = false;
      if (mounted) _poke();
    }
  }

  Future<void> _showEpisodesDialog() async {
    _hide.cancel();
    _modalActive = true;
    final count = widget.queue.length;
    final selected = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Bölümler'),
        content: SizedBox(
          width: 440,
          height: 360,
          child: ListView.builder(
            itemCount: count,
            itemBuilder: (context, i) {
              final item = widget.queue.entryAt(i);
              final label = item.epTitle != null && item.epTitle!.isNotEmpty
                  ? '${item.title} — ${item.epTitle}'
                  : item.title;
              return TamgaFocusableTile(
                autofocus: i == index,
                selected: i == index,
                leading: Text('${i + 1}'),
                title: label,
                trailing: i == index ? const Icon(Icons.play_arrow) : null,
                onTap: () => Navigator.pop(dialogContext, i),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Kapat'),
          ),
        ],
      ),
    );
    _modalActive = false;
    if (selected != null && selected != index && mounted) {
      _go(selected);
    } else if (mounted) {
      _poke();
    }
  }

  Widget _overlay() {
    final title = entry.epTitle != null ? '${entry.title} — ${entry.epTitle}' : entry.title;
    final wide = MediaQuery.sizeOf(context).width >= 600;
    Tracks tracksNow() => ps.player.state.tracks;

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
                canSeek: _usingMedia3 ? _seekDuration > Duration.zero : null,
                onPressed: () => _seekBy(const Duration(seconds: -10)),
              ),
            if (!entry.live)
              IconButton(
                tooltip: _scrub.isActive
                    ? 'Zaman hedefini iptal et'
                    : 'Zaman çizelgesini ayarla',
                icon: Icon(
                  _scrub.isActive ? Icons.close : Icons.linear_scale,
                  color: _scrub.isActive ? TamgaUiTokens.focusAmber : Colors.white,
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
            else if (!_usingMedia3)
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
                canSeek: _usingMedia3 ? _seekDuration > Duration.zero : null,
                onPressed: () => _seekBy(const Duration(seconds: 10)),
              ),
            if (entry.live &&
                FeatureRegistry.availability(TamgaFeature.streamRecording) ==
                    FeatureAvailability.available)
              IconButton(
                tooltip: _activeDvrRecordingId != null
                    ? 'Kaydı durdur'
                    : 'Kaydet (DVR)',
                onPressed: _handleLiveRecordButton,
                icon: Icon(
                  _activeDvrRecordingId != null
                      ? Icons.stop_circle
                      : Icons.fiber_manual_record,
                  color: TamgaUiTokens.liveRed,
                ),
              ),
            if (_usingMedia3)
              _menu<String>(Icons.audiotrack, 'Ses İzi', [
                if (_media3AudioTracks.isEmpty)
                  const PopupMenuItem(enabled: false, child: Text('Parça bilgisi yok')),
                for (final track in _media3AudioTracks)
                  PopupMenuItem(value: track.id, child: Text(_media3TrackName(track))),
              ], _selectMedia3AudioTrack)
            else
              _menu<AudioTrack>(Icons.audiotrack, 'Ses İzi', [
                if (tracksNow().audio.isEmpty)
                  const PopupMenuItem(enabled: false, child: Text('Parça bilgisi yok')),
                for (final track in tracksNow().audio)
                  PopupMenuItem(value: track, child: Text(_trackName(track))),
              ], ps.player.setAudioTrack),
            if (_usingMedia3)
              IconButton(
                tooltip: 'Altyazı Stüdyosu',
                icon: const Icon(Icons.subtitles_outlined, color: Colors.white),
                onPressed: _showSubtitleStudio,
              )
            else
              _menu<Object>(Icons.subtitles_outlined, 'Altyazı', [
                for (final track in tracksNow().subtitle)
                  PopupMenuItem<Object>(value: track, child: Text(_trackName(track))),
                const PopupMenuDivider(),
                const PopupMenuItem<Object>(value: 'file', child: Text('Harici altyazı yükle…')),
                const PopupMenuItem<Object>(value: 'minus', child: Text('Gecikme −0,5 sn')),
                const PopupMenuItem<Object>(value: 'plus', child: Text('Gecikme +0,5 sn')),
                const PopupMenuItem<Object>(value: 'style', child: Text('Renk ve boyut…')),
              ], _onSubMenu),
            _menu<AspectMode>(Icons.aspect_ratio, 'Görüntü Oranı', [
              for (final mode in AspectMode.values)
                CheckedPopupMenuItem(
                  value: mode,
                  checked: mode == aspect,
                  child: Text(mode.label),
                ),
            ], (mode) {
              ref.read(settingsProvider).aspectMode = mode;
              setState(() => aspect = mode);
              if (_usingMedia3 && _media3 != null) {
                unawaited(
                  _media3PlaybackBridge.setDisplayAspectMode(
                    _media3!.playerId,
                    mode.name,
                  ),
                );
              }
              _scheduleSurfaceClear();
            }),
            if (!entry.live && widget.queue.length > 1)
              IconButton(
                tooltip: 'Bölümler',
                icon: const Icon(Icons.playlist_play, color: Colors.white),
                onPressed: _showEpisodesDialog,
              ),
            if (!_usingMedia3)
              _menu<VideoDecoderMode>(Icons.memory, 'Çözümleyici', [
                for (final mode in VideoDecoderMode.values)
                  CheckedPopupMenuItem(
                    value: mode,
                    checked: mode == ps.videoDecoder,
                    child: Text(mode.label),
                  ),
              ], (mode) async {
                ref.read(settingsProvider).write('video_decoder_mode', mode.name);
                await ps.reconfigureVideoDecoder(mode);
                _rebindMpvStreams();
                if (mounted) setState(() {});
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
            IconButton(
              tooltip: 'Bilgi',
              icon: Icon(
                Icons.info_outline,
                color: _showInfoDrawer ? TamgaUiTokens.tealBright : Colors.white,
              ),
              onPressed: () {
                setState(() => _showInfoDrawer = !_showInfoDrawer);
                _poke();
              },
            ),
          ]),
        );

    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: wide ? const EdgeInsets.fromLTRB(14, 0, 14, 12) : EdgeInsets.zero,
      child: Material(
        key: _controlsOverlayKey,
        color: TamgaUiTokens.glassSurfaceFor(context, strong: true),
        shape: RoundedRectangleBorder(
          borderRadius: wide
              ? BorderRadius.circular(TamgaUiTokens.panelRadius)
              : const BorderRadius.vertical(top: Radius.circular(TamgaUiTokens.panelRadius)),
          side: BorderSide(color: accent.withValues(alpha: .36), width: 1.2),
        ),
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 224),
            child: Theme(
              data: Theme.of(context).copyWith(
                iconButtonTheme: IconButtonThemeData(
                  style: ButtonStyle(
                    foregroundColor: WidgetStateProperty.resolveWith((states) =>
                        states.contains(WidgetState.focused)
                            ? TamgaUiTokens.focusAmber
                            : TamgaUiTokens.textPrimary),
                    backgroundColor: WidgetStateProperty.resolveWith((states) =>
                        states.contains(WidgetState.focused)
                            ? TamgaUiTokens.focusAmber.withValues(alpha: .26)
                            : Colors.transparent),
                    side: WidgetStateProperty.resolveWith((states) =>
                        states.contains(WidgetState.focused)
                            ? const BorderSide(
                                color: TamgaUiTokens.focusAmber,
                                width: 2.4,
                              )
                            : BorderSide.none),
                    shape: WidgetStateProperty.all(
                      RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  SizedBox(
                    height: 30,
                    child: Row(children: [
                      if (entry.live)
                        Container(
                          margin: const EdgeInsets.only(right: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: TamgaUiTokens.focusAmber.withValues(alpha: .20),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: TamgaUiTokens.focusAmber),
                          ),
                          child: Text(
                            '${index + 1}',
                            style: const TextStyle(
                              color: TamgaUiTokens.focusAmber,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: TamgaUiTokens.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                    ]),
                  ),
                  if (entry.live && entry.item != null) ...[
                    const SizedBox(height: 2),
                    NowNextBar(repo: repo, item: entry.item!),
                  ],
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                          decoration: BoxDecoration(
                            color: TamgaUiTokens.obsidianBg.withValues(alpha: .6),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                                color: accent.withValues(alpha: .60)),
                          ),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.speed, size: 14, color: accent),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                _infoLine,
                                key: const Key('playback-info-line'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: TamgaUiTokens.textPrimary, fontSize: 12),
                              ),
                            ),
                          ]),
                        ),
                      ),
                      if (_focusedControlLabel != null && wide) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                          decoration: BoxDecoration(
                            color: TamgaUiTokens.focusAmber.withValues(alpha: .18),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: TamgaUiTokens.focusAmber.withValues(alpha: .7),
                            ),
                          ),
                          child: Text(
                            _focusedControlLabel!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: TamgaUiTokens.focusAmber,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (!entry.live && _scrub.isActive)
                    const Text(
                      'Hedef ayarlanıyor: ◀ ▶ değiştir • OK uygula • Geri iptal',
                      style: TextStyle(color: TamgaUiTokens.focusAmber, fontSize: 12),
                    ),
                  if (!entry.live) SizedBox(height: 44, child: _seekBar()),
                  if (entry.live) const SizedBox(height: 4),
                  SizedBox(height: 46, child: actionRow()),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _seekBar() {
    Widget build(Duration pos, Duration dur) => RemoteTimeline(
          focusNode: _timelineFocus,
          position: pos,
          duration: dur,
          scrub: _scrub,
          formatTime: fmtDuration,
          onFocusChanged: (focused) {
            if (!mounted) return;
            setState(() {
              _focusedControlLabel =
                  focused ? 'Zaman Çizgisi • ◀ ▶ Sar • OK Git • ▼ Butonlar' : null;
            });
          },
          onScrubChanged: () => setState(() {}),
          onSeek: (target) => unawaited(_seek(target)),
          onInteraction: _poke,
          onDragStart: () {
            _adjustingSlider = true;
            _poke();
          },
          onDragEnd: () {
            _adjustingSlider = false;
            _poke();
          },
        );

    final controller = _media3;
    if (_usingMedia3 && controller != null) {
      return ValueListenableBuilder<media3.VideoPlayerValue>(
        valueListenable: controller,
        builder: (context, value, _) => build(value.position, _seekDuration),
      );
    }
    if (_usingMedia3) return build(Duration.zero, Duration.zero);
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
    _pendingSurfaceClears = 0;
    _pendingOverlayClears = 0;
    _quickBannerTimer?.cancel();
    _stopSeekableDurationPolling();
    _clearPendingSeek();
    _saveProgress(force: true);
    _infoTimer?.cancel();
    _cancelDeferredResume();
    for (final s in _subs) {
      s.cancel();
    }
    _focus.dispose();
    _controlsFocus.dispose();
    _firstControlFocus.dispose();
    _timelineFocus.dispose();
    _topBackFocus.dispose();
    unawaited(_disposeMedia3());
    ps.dispose();
    _setWakelock(false);
    if (_mobile) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }
}

/// TV kumandasında PopupMenuButton düğmelerinin de IconButton ile birebir aynı
/// kehribar odak çerçevesini ve etiket bildirimini göstermesini sağlar.
class _FocusablePlayerMenu<T> extends StatefulWidget {
  const _FocusablePlayerMenu({
    required this.icon,
    required this.tooltip,
    required this.items,
    required this.onSelected,
    required this.onOpened,
    required this.onCanceled,
    required this.onFocused,
  });

  final IconData icon;
  final String tooltip;
  final List<PopupMenuEntry<T>> items;
  final FutureOr<void> Function(T) onSelected;
  final VoidCallback onOpened;
  final VoidCallback onCanceled;
  final ValueChanged<bool> onFocused;

  @override
  State<_FocusablePlayerMenu<T>> createState() => _FocusablePlayerMenuState<T>();
}

class _FocusablePlayerMenuState<T> extends State<_FocusablePlayerMenu<T>> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onFocusChange: (f) {
        if (mounted) setState(() => _focused = f);
        widget.onFocused(f);
      },
      child: PopupMenuButton<T>(
        tooltip: widget.tooltip,
        itemBuilder: (_) => widget.items,
        onOpened: widget.onOpened,
        onCanceled: widget.onCanceled,
        onSelected: (v) => widget.onSelected(v),
        child: AnimatedContainer(
          duration: TamgaUiTokens.focusAnimation,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: _focused
                ? TamgaUiTokens.focusAmber.withValues(alpha: .26)
                : Colors.transparent,
            border: Border.all(
              color: _focused ? TamgaUiTokens.focusAmber : Colors.transparent,
              width: 2.4,
            ),
          ),
          child: Icon(
            widget.icon,
            color: _focused ? TamgaUiTokens.focusAmber : Colors.white,
            size: 22,
          ),
        ),
      ),
    );
  }
}

class _BlackBackdropPainter extends CustomPainter {
  const _BlackBackdropPainter(this.token);

  final int token;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF000000),
    );
  }

  @override
  bool shouldRepaint(_BlackBackdropPainter oldDelegate) =>
      oldDelegate.token != token;
}

class _OverlayClearPainter extends CustomPainter {
  const _OverlayClearPainter(this.token);

  final int token;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 1, 1),
      Paint()..color = const Color(0x01000000),
    );
  }

  @override
  bool shouldRepaint(_OverlayClearPainter oldDelegate) =>
      oldDelegate.token != token;
}
