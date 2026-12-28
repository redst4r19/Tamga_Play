import 'dart:async';
import 'dart:math' as math;

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/models.dart';
import '../../data/net.dart';
import 'play_queue.dart';

/// media_kit (libmpv) sarmalayıcısı: donanım çözme, uyarlanabilir önbellek,
/// otomatik yeniden bağlanma ve zayıf cihazda kaliteyi kendiliğinden düşürme.
enum VideoDecoderMode {
  automatic('Otomatik', 'auto-safe'),
  androidCompatibility('Android TV uyumluluk', 'mediacodec-copy'),
  software('Yazılım çözümleme', 'no');

  const VideoDecoderMode(this.label, this.mpvValue);
  final String label;
  final String mpvValue;
}

class PlayerService {
  PlayerService({
    required this.live,
    required this.quality,
    this.videoDecoder = VideoDecoderMode.automatic,
  });

  final bool live;
  VideoDecoderMode videoDecoder;
  QualityProfile quality;

  /// Android TV uyumluluk (`mediacodec-copy`) ve Yazılım (`no`) modlarında
  /// `enableHardwareAcceleration: false` kullanarak TCL siyah ekran sorununu giderir.
  bool get useHardwareAcceleration => videoDecoder == VideoDecoderMode.automatic;

  // Created on first use so Media3-only sessions never load libmpv.
  Player? _player;
  VideoController? _controller;
  Player get player => _player ??= Player(
        configuration: PlayerConfiguration(bufferSize: 32 * 1024 * 1024),
      );
  VideoController get controller => _controller ??= VideoController(
        player,
        configuration: VideoControllerConfiguration(
          enableHardwareAcceleration: useHardwareAcceleration,
        ),
      );

  /// Arayüze kısa bildirimler (yeniden bağlanıyor, kalite düşürüldü…).
  void Function(String message)? onNotice;

  final _subs = <StreamSubscription<dynamic>>[];
  Timer? _guard;
  PlayEntry? _current;
  bool _disposed = false, _reconnecting = false;
  int _retry = 0, _stalls = 0, _lastDrops = 0, _badTicks = 0;
  int _readahead = 5; // sn — takılmalar arttıkça yükselir (uyarlanabilir önbellek)

  // mpv özelliklerini yazma/okuma. media_kit belgelerindeki `dynamic` yöntemi:
  // web gibi native olmayan platformlarda derlemeyi bozmaz.
  Future<void> _set(String k, String v) async {
    try {
      await (player.platform as dynamic).setProperty(k, v);
    } catch (_) {}
  }

  Future<int> _int(String k) async {
    try {
      return int.tryParse(await (player.platform as dynamic).getProperty(k) as String) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> init() async {
    // ignore: unnecessary_statements
    controller; // dokular önceden oluşsun
    // auto-safe: güvenli donanım çözücüyü dener, yoksa kendiliğinden yazılıma düşer.
    await _set('hwdec', videoDecoder.mpvValue);
    await _set('network-timeout', '15');
    // FFmpeg düzeyinde yeniden bağlanma (kısa kopmalarda oynatma kesilmez).
    await _set('stream-lavf-o',
        'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=5');
    await _set('cache', 'yes');
    await _set('demuxer-max-bytes', live ? '16MiB' : '48MiB');
    await _set('demuxer-max-back-bytes', live ? '4MiB' : '16MiB');
    await _set('demuxer-readahead-secs', '$_readahead');
    await applyQuality(quality);

    _subs.addAll([
      player.stream.buffering.listen(_onBuffering),
      player.stream.completed.listen((done) {
        if (done && live) _reconnect(); // canlı yayın "bitmez": bittiyse koptu demektir
      }),
      player.stream.error.listen((_) {
        if (live) _reconnect();
      }),
      player.stream.position.listen((pos) {
        if (pos > Duration.zero) _retry = 0; // akış sağlıklı → geri çekilme sayacı sıfırlanır
      }),
    ]);
    _guard = Timer.periodic(const Duration(seconds: 4), (_) => _qualityTick());
  }

  Future<void> open(PlayEntry e, {Duration? start}) async {
    _current = e;
    _retry = 0;
    _lastDrops = 0;
    _badTicks = 0;
    await player.open(
      Media(e.url, start: start, httpHeaders: _headers(e)),
      play: true,
    );
  }

  Future<void> stop() async {
    _current = null;
    await player.stop();
  }

  /// Çözücü modu değiştiğinde eski libmpv örneğini sızıntısız kapatıp yeni
  /// `VideoControllerConfiguration(enableHardwareAcceleration: ...)` ile yeniler.
  Future<void> reconfigureVideoDecoder(VideoDecoderMode nextMode) async {
    if (videoDecoder == nextMode) return;
    final resumeEntry = _current;
    final resumePos = _player != null && !live ? _player!.state.position : null;
    videoDecoder = nextMode;

    _guard?.cancel();
    _guard = null;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();

    final oldPlayer = _player;
    _player = null;
    _controller = null;
    if (oldPlayer != null) {
      await oldPlayer.dispose();
    }

    if (_disposed) return;
    await init();
    if (resumeEntry != null && !_disposed) {
      await open(
        resumeEntry,
        start: (resumePos != null && resumePos > Duration.zero) ? resumePos : null,
      );
    }
  }

  Map<String, String> _headers(PlayEntry entry) => {
        ...entry.httpHeaders,
        if (!entry.httpHeaders.keys.any((key) => key.toLowerCase() == 'user-agent'))
          'User-Agent': kUserAgent,
      };

  // ───── Adaptif önbellek: sık takılmada ileri okuma süresini artır ─────
  void _onBuffering(bool b) {
    if (!b || !player.state.playing) return;
    _stalls++;
    final cap = live ? 20 : 40;
    if (_stalls % 2 == 0 && _readahead < cap) {
      _readahead = math.min(cap, _readahead + 4);
      _set('demuxer-readahead-secs', '$_readahead');
    }
  }

  // ───── Otomatik yeniden bağlanma (üstel geri çekilme: 1,2,4,8,10,10 sn) ─────
  Future<void> _reconnect() async {
    final e = _current;
    if (_disposed || _reconnecting || e == null) return;
    if (_retry >= 8) {
      onNotice?.call('Bağlantı kurulamadı. Kanalı değiştirmeyi deneyin.');
      return;
    }
    _reconnecting = true;
    final wait = Duration(seconds: math.min(1 << _retry, 10));
    _retry++;
    onNotice?.call('Bağlantı koptu, yeniden deneniyor…');
    await Future<void>.delayed(wait);
    if (!_disposed && identical(_current, e)) {
      await player.open(
        Media(e.url, httpHeaders: _headers(e)),
        play: true,
      );
    }
    _reconnecting = false;
  }

  // ───── Görüntü kalitesi profilleri ─────
  // Hepsi GPU tarafında çalışır; CPU'yu yormaz. mpv'nin deinterlace seçeneği yalnız
  // "interlaced" işaretli karelere uygulanır, progresif içerikte maliyet yoktur.
  static const _profiles = <QualityProfile, Map<String, String>>{
    QualityProfile.raw: {
      'deinterlace': 'no', 'deband': 'no', 'scale': 'bilinear', 'cscale': 'bilinear',
      'dscale': 'bilinear', 'correct-downscaling': 'no', 'saturation': '0', 'contrast': '0',
    },
    QualityProfile.balanced: {
      'deinterlace': 'yes', 'deband': 'no', 'scale': 'spline36', 'cscale': 'bilinear',
      'dscale': 'bilinear', 'correct-downscaling': 'no', 'saturation': '0', 'contrast': '0',
    },
    QualityProfile.high: {
      'deinterlace': 'yes', 'deband': 'yes', 'scale': 'spline36', 'cscale': 'spline36',
      'dscale': 'mitchell', 'correct-downscaling': 'yes', 'saturation': '4', 'contrast': '3',
    },
  };

  Future<void> applyQuality(QualityProfile q) async {
    quality = q;
    for (final e in _profiles[q]!.entries) {
      await _set(e.key, e.value);
    }
  }

  /// Her 4 sn'de düşen kare sayısına bakar; art arda 2 kötü ölçümde bir alt profile iner
  /// (yüksek → dengeli → ham). Böylece zayıf cihaz otomatik olarak "ham" oynatmaya düşer.
  Future<void> _qualityTick() async {
    if (_disposed || quality == QualityProfile.raw || !player.state.playing) return;
    final drops = await _int('frame-drop-count') + await _int('decoder-frame-drop-count');
    final delta = drops - _lastDrops;
    _lastDrops = drops;
    _badTicks = delta > 12 ? _badTicks + 1 : 0;
    if (_badTicks >= 2) {
      _badTicks = 0;
      final next = quality == QualityProfile.high ? QualityProfile.balanced : QualityProfile.raw;
      await applyQuality(next);
      onNotice?.call('Cihaz zorlandı: kalite "${next.label}" seviyesine düşürüldü.');
    }
  }

  // ───── Altyazı / ses ─────
  Future<void> setSubDelay(double seconds) => _set('sub-delay', seconds.toStringAsFixed(2));

  Future<void> dispose() async {
    _disposed = true;
    _guard?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    await _player?.dispose();
  }
}
