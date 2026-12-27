import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

enum Section {
  live,
  movie,
  series,
  local;

  String get label => switch (this) {
        Section.live => 'Canlı TV',
        Section.movie => 'Film',
        Section.series => 'Dizi',
        Section.local => 'Yerel Medya',
      };

  static Section parse(String s) => Section.values.byName(s);
}

enum ProfileRole {
  primary,
  kids,
  guest;

  String get label => switch (this) {
        ProfileRole.primary => 'Ana Profil',
        ProfileRole.kids => 'Çocuk Profili',
        ProfileRole.guest => 'Misafir',
      };

  static ProfileRole parse(String? raw) => ProfileRole.values.firstWhere(
        (e) => e.name == raw,
        orElse: () => ProfileRole.primary,
      );
}

class UserProfile {
  const UserProfile({
    required this.id,
    required this.name,
    required this.role,
    this.themeIndex = 0,
    this.kidsRestricted = false,
    this.createdTs = 0,
  });

  final int id;
  final String name;
  final ProfileRole role;
  final int themeIndex;
  final bool kidsRestricted;
  final int createdTs;

  bool get isPrimary => id == 1 || role == ProfileRole.primary;

  factory UserProfile.fromRow(Row r) => UserProfile(
        id: r['id'] as int,
        name: r['name'] as String,
        role: ProfileRole.parse(r['role'] as String?),
        themeIndex: (r['theme_index'] as int?) ?? 0,
        kidsRestricted: (r['kids_restricted'] as int?) == 1,
        createdTs: (r['created_ts'] as int?) ?? 0,
      );

  UserProfile copyWith({
    int? id,
    String? name,
    ProfileRole? role,
    int? themeIndex,
    bool? kidsRestricted,
    int? createdTs,
  }) =>
      UserProfile(
        id: id ?? this.id,
        name: name ?? this.name,
        role: role ?? this.role,
        themeIndex: themeIndex ?? this.themeIndex,
        kidsRestricted: kidsRestricted ?? this.kidsRestricted,
        createdTs: createdTs ?? this.createdTs,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'role': role.name,
        'themeIndex': themeIndex,
        'kidsRestricted': kidsRestricted,
        'createdTs': createdTs,
      };
}

enum SourceType { m3uFile, m3uUrl, xtream }

enum QualityProfile {
  raw,
  balanced,
  high;

  String get label => switch (this) {
        QualityProfile.raw => 'Ham (en hafif)',
        QualityProfile.balanced => 'Dengeli',
        QualityProfile.high => 'Yüksek kalite',
      };
}

enum AspectMode {
  fit,
  fill,
  zoom,
  r16x9,
  r4x3,
  original;

  String get label => switch (this) {
        AspectMode.fit => 'Sığdır',
        AspectMode.fill => 'Doldur',
        AspectMode.zoom => 'Yakınlaştır',
        AspectMode.r16x9 => '16:9',
        AspectMode.r4x3 => '4:3',
        AspectMode.original => 'Orijinal',
      };
}

/// Bir içerik listesinin türü: gerçek kategori ya da sanal listeler.
enum ListKind {
  category,
  categoryRecent,
  categoryTrends,
  trends,
  recent,
  favorites,
  history,
  continueWatching,
}

class Server {
  const Server({
    required this.id,
    required this.name,
    required this.type,
    this.url,
    this.username,
    this.password,
    this.filePath,
    this.epgUrl,
  });

  final int id; // 0 = henüz kaydedilmedi / yerel medya sanal sunucusu
  final String name;
  final SourceType type;
  final String? url, username, password, filePath, epgUrl;

  /// Yerel medya için sanal sunucu (id = 0).
  static const local =
      Server(id: 0, name: 'Yerel Medya', type: SourceType.m3uFile);

  factory Server.fromRow(Row r) => Server(
        id: r['id'] as int,
        name: r['name'] as String,
        type: SourceType.values.byName(r['type'] as String),
        url: r['url'] as String?,
        username: r['username'] as String?,
        password: r['password'] as String?,
        filePath: r['file_path'] as String?,
        epgUrl: r['epg_url'] as String?,
      );

  Server copyWith({int? id}) => Server(
        id: id ?? this.id,
        name: name,
        type: type,
        url: url,
        username: username,
        password: password,
        filePath: filePath,
        epgUrl: epgUrl,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'type': type.name,
        'url': url,
        'username': username,
        'password': password,
        'epgUrl': epgUrl,
      };

  String get subtitle => switch (type) {
        SourceType.m3uFile => 'M3U dosyası',
        SourceType.m3uUrl => url ?? 'M3U adresi',
        SourceType.xtream => '${url ?? ''}  (${username ?? ''})',
      };
}

class Category {
  const Category({
    required this.id,
    required this.serverId,
    required this.section,
    required this.extId,
    required this.name,
    this.iconUrl,
    this.isTr = false,
    this.sortOrder,
    this.hidden = false,
    this.locked = false,
  });

  final int id, serverId;
  final Section section;
  final String extId, name;
  final String? iconUrl;
  final bool isTr, hidden, locked;
  final int? sortOrder;

  factory Category.fromRow(Row r) => Category(
        id: r['id'] as int,
        serverId: r['server_id'] as int,
        section: Section.parse(r['section'] as String),
        extId: r['ext_id'] as String,
        name: r['name'] as String,
        iconUrl: r['icon_url'] as String?,
        isTr: r['is_tr'] == 1,
        sortOrder: r['sort_order'] as int?,
        hidden: r['hidden'] == 1,
        locked: r['locked'] == 1,
      );
}

/// Kanal / film / dizi / yerel dosya — hepsi tek tabloda, tek modelle.
class MediaItem {
  const MediaItem({
    required this.id,
    required this.serverId,
    required this.section,
    required this.extId,
    required this.categoryId,
    required this.name,
    this.logo,
    this.streamUrl,
    this.epgId,
    this.ext,
    this.addedTs = 0,
    this.rating = 0,
    this.playCount = 0,
    this.httpHeaders = const {},
  });

  final int id, serverId, categoryId, addedTs, playCount;
  final Section section;
  final String extId, name;
  final String? logo, streamUrl, epgId, ext;
  final double rating;
  final Map<String, String> httpHeaders;

  factory MediaItem.fromRow(Row r) => MediaItem(
        id: r['id'] as int,
        serverId: r['server_id'] as int,
        section: Section.parse(r['section'] as String),
        extId: r['ext_id'] as String,
        categoryId: r['category_id'] as int,
        name: r['name'] as String,
        logo: r['logo'] as String?,
        streamUrl: r['stream_url'] as String?,
        epgId: r['epg_id'] as String?,
        ext: r['ext'] as String?,
        addedTs: r['added_ts'] as int,
        rating: (r['rating'] as num).toDouble(),
        playCount: r['play_count'] as int,
        httpHeaders: _decodeHeaders(r['headers_json'] as String?),
      );

  static Map<String, String> _decodeHeaders(String? json) {
    if (json == null || json.isEmpty) return const {};
    try {
      final decoded = jsonDecode(json);
      if (decoded is Map<String, dynamic>) {
        return Map.unmodifiable({
          for (final entry in decoded.entries)
            if (entry.value is String) entry.key: entry.value as String,
        });
      }
    } on FormatException {
      return const {};
    }
    return const {};
  }
}

/// İzleme ilerlemesi anahtarı: sunucu|bölüm|içerik[|bölüm-id]
String progressKeyFor(MediaItem i, [String? episodeId]) =>
    '${i.serverId}|${i.section.name}|${i.extId}${episodeId == null ? '' : '|$episodeId'}';

class Episode {
  const Episode({
    required this.extId,
    required this.season,
    required this.number,
    required this.title,
    required this.ext,
    this.durationSecs = 0,
    this.plot,
    this.image,
  });
  final String extId, title, ext;
  final int season, number, durationSecs;
  final String? plot, image;
}

/// Detay ekranı bilgileri (Xtream `get_vod_info` / `get_series_info`).
class ContentDetail {
  const ContentDetail({
    this.plot,
    this.rating,
    this.year,
    this.genre,
    this.duration,
    this.age,
    this.poster,
    this.backdrop,
  });
  final String? plot, rating, year, genre, duration, age, poster, backdrop;
}

class EpgProgram {
  const EpgProgram({
    required this.start,
    required this.end,
    required this.title,
    this.descr,
  });
  final int start, end; // epoch saniye
  final String title;
  final String? descr;

  factory EpgProgram.fromRow(Row r) => EpgProgram(
        start: r['start_ts'] as int,
        end: r['end_ts'] as int,
        title: r['title'] as String,
        descr: r['descr'] as String?,
      );

  double progress(int nowSec) => end <= start
      ? 0
      : ((nowSec - start) / (end - start)).clamp(0.0, 1.0).toDouble();
}

class SubStyle {
  const SubStyle({
    this.color = 0xFFFFFFFF,
    this.size = 32,
    this.box = false,
    this.backgroundOpacity = .72,
    this.outline = true,
    this.shadow = true,
    this.position = 0,
  });
  final int color; // 0xAARRGGBB
  final double size;
  final bool box; // yarı saydam arka plan kutusu
  final double backgroundOpacity;
  final bool outline; // metin kenarlığı
  final bool shadow; // metin gölgesi
  final int position; // 0 = düşük, 1 = orta, 2 = yüksek
  SubStyle copyWith({
    int? color,
    double? size,
    bool? box,
    double? backgroundOpacity,
    bool? outline,
    bool? shadow,
    int? position,
  }) =>
      SubStyle(
        color: color ?? this.color,
        size: size ?? this.size,
        box: box ?? this.box,
        backgroundOpacity: backgroundOpacity ?? this.backgroundOpacity,
        outline: outline ?? this.outline,
        shadow: shadow ?? this.shadow,
        position: position ?? this.position,
      );
}
