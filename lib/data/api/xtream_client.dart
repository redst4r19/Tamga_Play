import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/models.dart';
import '../../core/util/text.dart';
import '../net.dart';

class XtreamException implements Exception {
  XtreamException(this.message);
  final String message;
  @override
  String toString() => message;
}

class XtreamCategory {
  const XtreamCategory(this.id, this.name);
  final String id, name;
}

class XtreamAccountStatus {
  const XtreamAccountStatus({this.expirationDate});

  final DateTime? expirationDate;

  int? remainingDays(DateTime now) {
    final expiry = expirationDate?.toLocal();
    if (expiry == null) return null;
    final today = DateTime(now.year, now.month, now.day);
    final expiryDay = DateTime(expiry.year, expiry.month, expiry.day);
    return expiryDay.difference(today).inDays;
  }

  String summary(DateTime now) {
    final expiry = expirationDate?.toLocal();
    if (expiry == null) return 'Abonelik bitişi: Bilinmiyor';
    final date = '${expiry.year.toString().padLeft(4, '0')}-'
        '${expiry.month.toString().padLeft(2, '0')}-'
        '${expiry.day.toString().padLeft(2, '0')}';
    final days = remainingDays(now)!;
    if (days < 0) return 'Bitiş tarihi: $date (süresi dolmuş)';
    return 'Bitiş tarihi: $date • $days gün kaldı';
  }

  static XtreamAccountStatus fromUserInfo(Map<dynamic, dynamic> info) {
    final raw = info['exp_date'];
    DateTime? expirationDate;
    if (raw is num) {
      if (raw > 0) expirationDate = DateTime.fromMillisecondsSinceEpoch(raw.toInt() * 1000);
    } else if (raw != null) {
      final value = '$raw'.trim();
      final epoch = int.tryParse(value);
      if (epoch != null && epoch > 0) {
        expirationDate = DateTime.fromMillisecondsSinceEpoch(epoch * 1000);
      } else {
        expirationDate = DateTime.tryParse(value);
      }
    }
    return XtreamAccountStatus(expirationDate: expirationDate);
  }
}

/// Xtream Codes `player_api.php` istemcisi.
class XtreamClient {
  XtreamClient(String baseUrl, this.user, this.pass, {http.Client? client})
      : base = _normalize(baseUrl),
        _client = client;
  factory XtreamClient.of(Server s) =>
      XtreamClient(s.url ?? '', s.username ?? '', s.password ?? '');

  final String base, user, pass;
  final http.Client? _client;

  static String _normalize(String u) {
    var s = u.trim();
    if (!s.startsWith('http')) s = 'http://$s';
    s = s.replaceFirst(RegExp(r'/(player_api|get|xmltv)\.php.*$'), '');
    return s.replaceFirst(RegExp(r'/+$'), '');
  }

  Future<dynamic> _get(
    Map<String, String> q, {
    Duration timeout = const Duration(seconds: 90),
  }) async {
    final uri = Uri.parse('$base/player_api.php')
        .replace(queryParameters: {'username': user, 'password': pass, ...q});
    final http.Response r;
    try {
      r = await (_client?.get(uri, headers: {'User-Agent': kUserAgent}) ??
              http.get(uri, headers: {'User-Agent': kUserAgent}))
          .timeout(timeout);
    } on TimeoutException {
      throw XtreamException('Sunucu yanıtı zaman aşımına uğradı.');
    } on SocketException {
      throw XtreamException('Sunucuya ulaşılamadı. Ağ bağlantısını ve adresi kontrol edin.');
    } on http.ClientException {
      throw XtreamException('Sunucuya ulaşılamadı. Ağ bağlantısını ve adresi kontrol edin.');
    }
    if (r.statusCode != 200) throw XtreamException('Sunucu HTTP ${r.statusCode} döndürdü.');
    return jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
  }

  /// Kullanıcı adı/şifre doğrulaması.
  Future<XtreamAccountStatus> authenticate({
    Duration timeout = const Duration(seconds: 90),
  }) async {
    final j = await _get({}, timeout: timeout);
    final ui = j is Map ? j['user_info'] : null;
    if (ui is! Map || '${ui['auth']}' != '1') {
      throw XtreamException('Giriş başarısız: kullanıcı adı veya şifre hatalı.');
    }
    if ('${ui['status']}'.toLowerCase() == 'expired') {
      throw XtreamException('Abonelik süresi dolmuş.');
    }
    return XtreamAccountStatus.fromUserInfo(ui);
  }

  static const _actions = {
    Section.live: ('get_live_categories', 'get_live_streams'),
    Section.movie: ('get_vod_categories', 'get_vod_streams'),
    Section.series: ('get_series_categories', 'get_series'),
  };

  Future<List<XtreamCategory>> categories(Section s) async {
    final j = await _get({'action': _actions[s]!.$1});
    if (j is! List) return const [];
    return [
      for (final m in j)
        if (m is Map) XtreamCategory('${m['category_id']}', '${m['category_name']}')
    ];
  }

  /// `categoryId` verilirse yalnız o kategori çekilir (düşük bellek modu).
  Future<List<dynamic>> streams(Section s, {String? categoryId}) async {
    final j = await _get({
      'action': _actions[s]!.$2,
      if (categoryId != null) 'category_id': categoryId,
    });
    return j is List ? j : const [];
  }

  // ───── Oynatma adresleri (veritabanında saklanmaz; oynatırken üretilir) ─────
  String get _cred => '${Uri.encodeComponent(user)}/${Uri.encodeComponent(pass)}';
  String liveUrl(String id, {String fmt = 'ts'}) => '$base/live/$_cred/$id.$fmt';
  String movieUrl(String id, String ext) => '$base/movie/$_cred/$id.$ext';
  String episodeUrl(String id, String ext) => '$base/series/$_cred/$id.$ext';
  String get xmltvUrl =>
      '$base/xmltv.php?username=${Uri.encodeQueryComponent(user)}&password=${Uri.encodeQueryComponent(pass)}';

  /// Tek bir canlı kanal için hafif Xtream kısa yayın akışını (`get_short_epg`) çeker.
  /// Büyük `xmltv.php` dosyası kapalı olan panellerde bile canlı ön izleme EPG'sini sağlar.
  Future<List<EpgProgram>> shortEpg(
    String streamId, {
    int limit = 8,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    if (streamId.trim().isEmpty) return const [];
    final j = await _get(
      {
        'action': 'get_short_epg',
        'stream_id': streamId.trim(),
        'limit': '$limit',
      },
      timeout: timeout,
    );
    final listings = (j is Map && j['epg_listings'] is List)
        ? j['epg_listings'] as List
        : const [];
    final out = <EpgProgram>[];
    for (final raw in listings) {
      if (raw is! Map) continue;
      final start = _epgEpoch(raw['start_timestamp'], raw['start']);
      final end = _epgEpoch(raw['stop_timestamp'], raw['end']);
      final title = _decodeMaybeBase64(str(raw['title']) ?? '').trim();
      if (start == null || end == null || end <= start || title.isEmpty) continue;
      final descr = _decodeMaybeBase64(str(raw['description']) ?? '').trim();
      out.add(EpgProgram(
        start: start,
        end: end,
        title: title,
        descr: descr.isEmpty ? null : descr,
      ));
    }
    out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }

  static int? _epgEpoch(dynamic tsRaw, dynamic dtRaw) {
    final ts = toInt(tsRaw);
    if (ts > 1000000000) return ts;
    final text = str(dtRaw);
    if (text == null || text.isEmpty) return null;
    final parsed = DateTime.tryParse(text.replaceFirst(' ', 'T'));
    return parsed == null ? null : parsed.millisecondsSinceEpoch ~/ 1000;
  }

  static String _decodeMaybeBase64(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return '';
    // Xtream panelleri genellikle base64 döner; geçerli UTF-8 ise çöz, değilse ham metni koru.
    if (trimmed.length >= 4 &&
        trimmed.length % 4 == 0 &&
        RegExp(r'^[A-Za-z0-9+/]+={0,2}$').hasMatch(trimmed)) {
      try {
        final decoded = utf8.decode(base64Decode(trimmed), allowMalformed: false);
        if (decoded.trim().isNotEmpty) return decoded;
      } catch (_) {}
    }
    return trimmed;
  }

  // ───── Detay ─────
  Future<ContentDetail> movieInfo(String id) async {
    final j = await _get({'action': 'get_vod_info', 'vod_id': id});
    final info = (j is Map && j['info'] is Map) ? j['info'] as Map : const {};
    return _detail(info);
  }

  Future<(ContentDetail, List<Episode>)> seriesInfo(String id) async {
    final j = await _get({'action': 'get_series_info', 'series_id': id});
    final map = j is Map ? j : const {};
    final info = map['info'] is Map ? map['info'] as Map : const {};
    final eps = <Episode>[];

    void add(int season, dynamic list) {
      if (list is! List) return;
      for (final e in list) {
        if (e is! Map) continue;
        final inf = e['info'] is Map ? e['info'] as Map : const {};
        eps.add(Episode(
          extId: '${e['id']}',
          season: int.tryParse('${e['season'] ?? season}') ?? season,
          number: int.tryParse('${e['episode_num']}') ?? eps.length + 1,
          title: str(e['title']) ?? 'Bölüm',
          ext: str(e['container_extension']) ?? 'mp4',
          durationSecs: toInt(inf['duration_secs']),
          plot: str(inf['plot']),
          image: str(inf['movie_image']),
        ));
      }
    }

    // `episodes` bazı panellerde {"1":[...]} bazılarında [[...]] gelir.
    final raw = map['episodes'];
    if (raw is Map) {
      raw.forEach((k, v) => add(int.tryParse('$k') ?? 1, v));
    } else if (raw is List) {
      for (var i = 0; i < raw.length; i++) {
        add(i + 1, raw[i]);
      }
    }
    eps.sort((a, b) => a.season != b.season ? a.season - b.season : a.number - b.number);
    return (_detail(info), eps);
  }

  static ContentDetail _detail(Map i) {
    final bd = i['backdrop_path'];
    final date = str(i['releasedate']) ?? str(i['releaseDate']) ?? str(i['year']);
    return ContentDetail(
      plot: str(i['plot']) ?? str(i['description']),
      rating: str(i['rating']),
      year: date == null ? null : RegExp(r'(19|20)\d{2}').firstMatch(date)?.group(0),
      genre: str(i['genre']),
      duration: str(i['duration']),
      age: str(i['mpaa_rating']) ?? str(i['age']),
      poster: str(i['movie_image']) ?? str(i['cover_big']) ?? str(i['cover']),
      backdrop: bd is List && bd.isNotEmpty ? str(bd.first) : str(bd),
    );
  }
}
