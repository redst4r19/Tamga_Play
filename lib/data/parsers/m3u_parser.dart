import '../../core/models.dart';
import '../../core/util/text.dart';

class M3uEntry {
  const M3uEntry({
    required this.name,
    required this.url,
    this.tvgId,
    this.logo,
    this.group = '',
    this.groupLogo,
    this.httpHeaders = const {},
  });
  final String name, url, group;
  final String? tvgId, logo, groupLogo;
  final Map<String, String> httpHeaders;
}

/// Akış (streaming) M3U/M3U8 ayrıştırıcı: dosyayı satır satır okur, tamamını
/// belleğe almaz. Bu sayede 50.000+ girişli listelerde bellek sabit kalır.
class M3uParser {
  /// `#EXTM3U url-tvg="..."` başlığındaki EPG adresi (akış bittikten sonra okunabilir).
  String? epgUrl;

  static final _attr = RegExp(r'([\w-]+)="([^"]*)"');

  Stream<M3uEntry> parse(Stream<String> lines) async* {
    var attrs = <String, String>{};
    String? title;
    String? extGroup;
    var httpHeaders = <String, String>{};

    await for (var line in lines) {
      line = line.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#EXTM3U')) {
        final a = _attrs(line);
        epgUrl = a['url-tvg'] ?? a['x-tvg-url'];
        continue;
      }
      if (line.startsWith('#EXTINF')) {
        attrs = _attrs(line);
        title = _title(line);
        extGroup = null;
        httpHeaders = {};
        continue;
      }
      if (line.startsWith('#EXTVLCOPT:')) {
        final option = line.substring('#EXTVLCOPT:'.length);
        final split = option.indexOf('=');
        if (split > 0) {
          final key = option.substring(0, split).trim().toLowerCase();
          final value = _safeHeaderValue(option.substring(split + 1));
          final header = switch (key) {
            'http-user-agent' => 'User-Agent',
            'http-referrer' || 'http-referer' => 'Referer',
            'http-origin' => 'Origin',
            'http-authorization' => 'Authorization',
            'http-cookie' => 'Cookie',
            _ => null,
          };
          if (header != null && value != null) httpHeaders[header] = value;
        }
        continue;
      }
      if (line.startsWith('#EXTGRP:')) {
        extGroup = line.substring(8).trim();
        continue;
      }
      if (line.startsWith('#')) continue; // #EXTVLCOPT vb. yok sayılır
      if (title == null) continue; // EXTINF'siz çıplak URL'leri atla

      yield M3uEntry(
        name: title.isEmpty ? (attrs['tvg-name'] ?? line) : title,
        url: line,
        tvgId: _nz(attrs['tvg-id']),
        logo: _nz(attrs['tvg-logo']),
        group: attrs['group-title'] ?? extGroup ?? '',
        groupLogo: _nz(attrs['group-logo']),
        httpHeaders: Map.unmodifiable(httpHeaders),
      );
      title = null;
      attrs = {};
      httpHeaders = {};
    }
  }

  static String? _nz(String? s) => (s == null || s.trim().isEmpty) ? null : s.trim();

  static String? _safeHeaderValue(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.contains('\r') || trimmed.contains('\n')) return null;
    return trimmed;
  }

  static Map<String, String> _attrs(String line) =>
      {for (final m in _attr.allMatches(line)) m[1]!.toLowerCase(): m[2]!};

  /// Başlık, tırnak DIŞINDAKİ ilk virgülden sonra başlar
  /// (öznitelik değerlerinde virgül olabilir).
  static String _title(String line) {
    var inQuote = false;
    for (var i = 0; i < line.length; i++) {
      final c = line.codeUnitAt(i);
      if (c == 0x22) {
        inQuote = !inQuote;
      } else if (c == 0x2C && !inQuote) {
        return line.substring(i + 1).trim();
      }
    }
    return '';
  }

  /// M3U'da canlı/film/dizi ayrımı: URL kalıbı → grup adı → dosya uzantısı.
  static Section classify(M3uEntry e) {
    final u = e.url.toLowerCase();
    if (u.contains('/series/')) return Section.series;
    if (u.contains('/movie/')) return Section.movie;
    final g = fold(e.group);
    if (g.contains('dizi') || g.contains('series')) return Section.series;
    if (g.contains('film') || g.contains('movie') || g.contains('vod') || g.contains('sinema')) {
      return Section.movie;
    }
    final path = u.split('?').first;
    if (path.endsWith('.mkv') || path.endsWith('.mp4') || path.endsWith('.avi')) {
      return Section.movie;
    }
    return Section.live;
  }
}
