/// Video facts reported by the live Media3 player. Null means unavailable.
class Media3VideoDiagnostics {
  const Media3VideoDiagnostics({
    this.sampleMimeType,
    this.codecs,
    this.formatWidth,
    this.formatHeight,
    this.formatPixelRatio,
    this.formatRotation,
    this.frameRate,
    this.videoWidth,
    this.videoHeight,
    this.videoPixelRatio,
    this.unappliedRotation,
    this.decoderName,
    this.surfaceHandlesCropAndRotation,
    this.measuredBytesPerSecond,
  });

  final String? sampleMimeType;
  final String? codecs;
  final int? formatWidth;
  final int? formatHeight;
  final double? formatPixelRatio;
  final int? formatRotation;
  final double? frameRate;
  final int? videoWidth;
  final int? videoHeight;
  final double? videoPixelRatio;
  final int? unappliedRotation;
  final String? decoderName;
  final bool? surfaceHandlesCropAndRotation;

  /// Real media bytes/s loaded by this player; null when not yet measurable.
  final double? measuredBytesPerSecond;

  static String? _text(Object? v) {
    if (v is! String) return null;
    final t = v.trim();
    return t.isEmpty ? null : t;
  }

  static int? _int(Object? v) => v is num ? v.toInt() : null;

  static double? _double(Object? v) =>
      v is num && v.isFinite && v > 0 ? v.toDouble() : null;

  factory Media3VideoDiagnostics.fromMap(Map<Object?, Object?> m) =>
      Media3VideoDiagnostics(
        sampleMimeType: _text(m['sampleMimeType']),
        codecs: _text(m['codecs']),
        formatWidth: _int(m['formatWidth']),
        formatHeight: _int(m['formatHeight']),
        formatPixelRatio: _double(m['formatPixelRatio']),
        formatRotation: _int(m['formatRotation']),
        frameRate: _double(m['frameRate']),
        videoWidth: _int(m['videoWidth']),
        videoHeight: _int(m['videoHeight']),
        videoPixelRatio: _double(m['videoPixelRatio']),
        unappliedRotation: _int(m['unappliedRotation']),
        decoderName: _text(m['decoderName']),
        surfaceHandlesCropAndRotation:
            m['surfaceHandlesCropAndRotation'] is bool
                ? m['surfaceHandlesCropAndRotation'] as bool
                : null,
        measuredBytesPerSecond: _double(m['measuredBytesPerSecond']),
      );

  /// Human-readable lines; unavailable values are shown as "Bilinmiyor".
  List<String> lines() {
    String v(Object? x) => x == null ? 'Bilinmiyor' : '$x';
    String size(int? w, int? h) => w == null || h == null ? 'Bilinmiyor' : '$w × $h';
    return [
      'Codec (biçim): ${v(sampleMimeType)}${codecs == null ? '' : ' / $codecs'}',
      'Çözücü: ${v(decoderName)}',
      'Biçim boyutu: ${size(formatWidth, formatHeight)} • PAR ${v(formatPixelRatio?.toStringAsFixed(3))}',
      'Video boyutu: ${size(videoWidth, videoHeight)} • PAR ${v(videoPixelRatio?.toStringAsFixed(3))}',
      'Döndürme: biçim ${v(formatRotation)}° • uygulanmamış ${v(unappliedRotation)}°',
      'Kare hızı: ${v(frameRate?.toStringAsFixed(2))}',
      'Yüzey üreticisi kırpma/döndürme: ${surfaceHandlesCropAndRotation == null ? 'Bilinmiyor' : (surfaceHandlesCropAndRotation! ? 'Yüzey üreticisi işliyor' : 'Yüzey üreticisi işlemiyor')}',
      'Ölçülen akış hızı: ${formatStreamRate(measuredBytesPerSecond)}',
      'Çözücü çıkışı/kırpma: Bilinmiyor (köprü sunmuyor)',
    ];
  }
}

/// Formats a measured stream rate; null means it was not measured.
String formatStreamRate(double? bytesPerSecond) {
  if (bytesPerSecond == null || !bytesPerSecond.isFinite || bytesPerSecond <= 0) {
    return 'Bilinmiyor';
  }
  final mbps = bytesPerSecond * 8 / 1000000;
  final text = mbps >= 10 ? mbps.toStringAsFixed(0) : mbps.toStringAsFixed(1);
  return '${text.replaceAll('.', ',')} Mb/sn';
}

/// Short codec name from a sample MIME type, or null when unknown.
String? shortCodecName(String? mime) {
  if (mime == null) return null;
  final m = mime.toLowerCase();
  if (m.contains('avc')) return 'H.264';
  if (m.contains('hevc')) return 'H.265';
  if (m.contains('av01')) return 'AV1';
  if (m.contains('vp9')) return 'VP9';
  if (m.contains('vp8')) return 'VP8';
  if (m.contains('mpeg2')) return 'MPEG-2';
  return null;
}

/// One-line format summary such as "1920×1080 • H.264 • 25 fps"; unknown parts become "Bilinmiyor".
String formatSummary({int? width, int? height, String? codec, double? fps}) {
  final size = width == null || height == null || width <= 0 || height <= 0
      ? 'Bilinmiyor'
      : '$width×$height';
  final parts = [size, codec ?? 'Bilinmiyor'];
  if (fps != null) parts.add('${fps.round()} fps');
  return parts.join(' • ');
}
