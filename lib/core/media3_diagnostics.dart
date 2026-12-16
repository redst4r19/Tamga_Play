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
      'Çözücü çıkışı/kırpma: Bilinmiyor (köprü sunmuyor)',
    ];
  }
}
