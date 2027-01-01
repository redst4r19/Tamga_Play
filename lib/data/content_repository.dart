import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/models.dart';
import '../core/util/text.dart';
import 'builtin/builtin_channels.dart';
import 'catalog_writer.dart';

/// Bir içerik listesinin tanımı (kategori ya da sanal liste).
class ListSpec {
  const ListSpec(this.serverId, this.section, this.kind, [this.categoryId]);
  final int serverId;
  final Section section;
  final ListKind kind;
  final int? categoryId;

  @override
  bool operator ==(Object o) =>
      o is ListSpec &&
      o.serverId == serverId &&
      o.section == section &&
      o.kind == kind &&
      o.categoryId == categoryId;
  @override
  int get hashCode => Object.hash(serverId, section, kind, categoryId);
}

/// Tüm SQLite okuma/yazma işlemleri burada. Sorgular indeksli ve LIMIT'lidir.
class ContentRepo {
  ContentRepo(this.db);
  final Database db;

  static const maxServers = 5;
  static const maxProfiles = 8;
  static const historyLimit = 20;
  static int get _now => DateTime.now().millisecondsSinceEpoch;

  static const _kidsBlockedTokens = <String>[
    '18+',
    '+18',
    'adult',
    'xxx',
    'erotic',
    'erotik',
    'porn',
    'yetiskin',
  ];

  static bool isRestrictedForKids(String categoryName) {
    final normalized = fold(categoryName);
    for (final token in _kidsBlockedTokens) {
      if (normalized.contains(token)) return true;
    }
    return false;
  }

  // ───────────────────────── Profiller (Tamga Family) ─────────────────────────

  int get activeProfileId {
    final rows = db.select("SELECT value FROM settings WHERE key='active_profile_id'");
    final raw = rows.isEmpty ? null : int.tryParse(rows.first['value'] as String? ?? '');
    if (raw == null || raw <= 0) return 1;
    final exists = db.select('SELECT 1 FROM profiles WHERE id=?', [raw]);
    return exists.isEmpty ? 1 : raw;
  }

  UserProfile activeProfile() {
    final id = activeProfileId;
    final rows = db.select('SELECT * FROM profiles WHERE id=?', [id]);
    if (rows.isEmpty) {
      return const UserProfile(id: 1, name: 'Ana Profil', role: ProfileRole.primary);
    }
    return UserProfile.fromRow(rows.first);
  }

  bool get isKidsRestricted => activeProfile().kidsRestricted;

  List<UserProfile> profiles() => db
      .select('SELECT * FROM profiles ORDER BY id')
      .map(UserProfile.fromRow)
      .toList();

  UserProfile saveProfile(UserProfile profile) {
    final trimmed = profile.name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Profil adı boş olamaz.');
    }
    if (profile.id == 0) {
      final count = db.select('SELECT COUNT(*) FROM profiles').first.columnAt(0) as int;
      if (count >= maxProfiles) {
        throw StateError('En fazla $maxProfiles profil oluşturulabilir.');
      }
      final createdTs = profile.createdTs > 0 ? profile.createdTs : _now;
      db.execute(
        'INSERT INTO profiles(name,role,theme_index,kids_restricted,created_ts) VALUES(?,?,?,?,?)',
        [
          trimmed,
          profile.role.name,
          profile.themeIndex,
          profile.kidsRestricted ? 1 : 0,
          createdTs,
        ],
      );
      return profile.copyWith(
        id: db.lastInsertRowId,
        name: trimmed,
        createdTs: createdTs,
      );
    }
    db.execute(
      'UPDATE profiles SET name=?,role=?,theme_index=?,kids_restricted=? WHERE id=?',
      [
        trimmed,
        profile.id == 1 ? ProfileRole.primary.name : profile.role.name,
        profile.themeIndex,
        profile.id == 1 ? 0 : (profile.kidsRestricted ? 1 : 0),
        profile.id,
      ],
    );
    if (profile.id == activeProfileId) {
      db.execute(
        "INSERT OR REPLACE INTO settings(key,value) VALUES('theme_index',?)",
        ['${profile.themeIndex}'],
      );
    }
    return profile.copyWith(name: trimmed);
  }

  UserProfile switchProfile(int profileId) {
    final rows = db.select('SELECT * FROM profiles WHERE id=?', [profileId]);
    if (rows.isEmpty) {
      throw StateError('Profil bulunamadı: $profileId');
    }
    final target = UserProfile.fromRow(rows.first);
    db.execute(
      "INSERT OR REPLACE INTO settings(key,value) VALUES('active_profile_id',?)",
      ['${target.id}'],
    );
    db.execute(
      "INSERT OR REPLACE INTO settings(key,value) VALUES('theme_index',?)",
      ['${target.themeIndex}'],
    );
    return target;
  }

  void setActiveProfileTheme(int themeIndex) {
    final pid = activeProfileId;
    db.execute('UPDATE profiles SET theme_index=? WHERE id=?', [themeIndex, pid]);
    db.execute(
      "INSERT OR REPLACE INTO settings(key,value) VALUES('theme_index',?)",
      ['$themeIndex'],
    );
  }

  void deleteProfile(int profileId) {
    if (profileId == 1) {
      throw StateError('Ana profil silinemez.');
    }
    db.execute('BEGIN');
    try {
      for (final t in ['favorites', 'history', 'progress', 'watched_episodes']) {
        db.execute('DELETE FROM $t WHERE profile_id=?', [profileId]);
      }
      db.execute('DELETE FROM profiles WHERE id=?', [profileId]);
      if (activeProfileId == profileId) {
        db.execute("INSERT OR REPLACE INTO settings(key,value) VALUES('active_profile_id','1')");
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  String _nonAdultCategorySql(String alias) =>
      "LOWER($alias.name) NOT LIKE '%18+%' "
      "AND LOWER($alias.name) NOT LIKE '%+18%' "
      "AND LOWER($alias.name) NOT LIKE '%adult%' "
      "AND LOWER($alias.name) NOT LIKE '%xxx%' "
      "AND LOWER($alias.name) NOT LIKE '%erotic%' "
      "AND LOWER($alias.name) NOT LIKE '%erotik%' "
      "AND LOWER($alias.name) NOT LIKE '%porn%' "
      "AND LOWER($alias.name) NOT LIKE '%yetiskin%' "
      "AND LOWER($alias.name) NOT LIKE '%yetişkin%'";

  String _categoryVisibilitySql(String alias) {
    if (!isKidsRestricted) return '$alias.hidden=0';
    return '$alias.hidden=0 AND $alias.locked=0 AND ${_nonAdultCategorySql(alias)}';
  }

  // ───────────────────────── Sunucular ─────────────────────────

  List<Server> servers() => [
        ...db.select('SELECT * FROM servers ORDER BY id').map(Server.fromRow),
        ...BuiltinChannels.extra(), // bayrak kapalıyken boş
      ];

  /// Yeni sunucu için id=0 ver. 5 sınırı aşılırsa StateError fırlatır.
  Server saveServer(Server s) {
    if (s.id == 0) {
      final n = db.select('SELECT COUNT(*) FROM servers').first.columnAt(0) as int;
      if (n >= maxServers) throw StateError('En fazla $maxServers sunucu eklenebilir.');
      db.execute(
          'INSERT INTO servers(name,type,url,username,password,file_path,epg_url) VALUES(?,?,?,?,?,?,?)',
          [s.name, s.type.name, s.url, s.username, s.password, s.filePath, s.epgUrl]);
      return s.copyWith(id: db.lastInsertRowId);
    }
    db.execute(
        'UPDATE servers SET name=?,type=?,url=?,username=?,password=?,file_path=?,epg_url=? WHERE id=?',
        [s.name, s.type.name, s.url, s.username, s.password, s.filePath, s.epgUrl, s.id]);
    return s;
  }

  void deleteServer(int id) {
    db.execute('BEGIN');
    for (final t in [
      'items',
      'categories',
      'category_prefs',
      'favorites',
      'history',
      'epg',
      'watched_episodes',
    ]) {
      db.execute('DELETE FROM $t WHERE server_id=?', [id]);
    }
    db.execute('DELETE FROM progress WHERE key LIKE ?', ['$id|%']);
    db.execute('DELETE FROM servers WHERE id=?', [id]);
    db.execute('COMMIT');
  }

  // ───────────────────────── Kategoriler ─────────────────────────

  /// Sıralama: önce kullanıcının elle dizdikleri, sonra TR kategorileri, sonra sunucu sırası.
  List<Category> categories(int serverId, Section s, {bool hidden = false, bool respectProfile = true}) {
    final rows = db
        .select(
            'SELECT * FROM v_categories WHERE server_id=? AND section=? AND hidden=? '
            'ORDER BY (sort_order IS NULL), sort_order, is_tr DESC, src_index',
            [serverId, s.name, hidden ? 1 : 0])
        .map(Category.fromRow)
        .toList();
    if (!respectProfile || hidden || !isKidsRestricted) return rows;
    return [
      for (final c in rows)
        if (!c.locked && !isRestrictedForKids(c.name)) c,
    ];
  }

  void _pref(List<Category> cats, String col, Object? Function(int, Category) value) {
    final st = db.prepare(
        'INSERT INTO category_prefs(server_id,section,ext_id,$col) VALUES(?,?,?,?) '
        'ON CONFLICT(server_id,section,ext_id) DO UPDATE SET $col=excluded.$col');
    db.execute('BEGIN');
    try {
      for (var i = 0; i < cats.length; i++) {
        final c = cats[i];
        st.execute([c.serverId, c.section.name, c.extId, value(i, c)]);
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    } finally {
      st.dispose();
    }
  }

  /// Sürükle-bırak sonrası görünür kategorilerin sırasını kalıcılaştırır.
  void setCategoryOrder(List<Category> ordered) => _pref(ordered, 'sort_order', (i, _) => i);

  /// Silme = gizleme: kayıt `hidden=1` olarak kalır, sunucu yenilense de geri gelmez.
  void setHidden(List<Category> cats, bool hidden) =>
      _pref(cats, 'hidden', (_, __) => hidden ? 1 : 0);

  void setLocked(Category c, bool locked) =>
      _pref([c], 'locked', (_, __) => locked ? 1 : 0);

  int episodeSeason(int id) => (db.select('SELECT season_no FROM items WHERE id=?', [id]).first['season_no'] as int?) ?? 1;
  int episodeNumber(int id) => (db.select('SELECT episode_no FROM items WHERE id=?', [id]).first['episode_no'] as int?) ?? 1;
  String? seriesKey(int id) =>
      db.select('SELECT series_key FROM items WHERE id=?', [id]).first['series_key'] as String?;

  bool isEpisodeWatched(int serverId, String seriesKey, String episodeId) =>
      db.select(
        'SELECT 1 FROM watched_episodes WHERE profile_id=? AND server_id=? AND series_key=? AND episode_id=?',
        [activeProfileId, serverId, seriesKey, episodeId],
      ).isNotEmpty;

  void markEpisodeWatched(int serverId, String seriesKey, String episodeId) =>
      db.execute(
        'INSERT INTO watched_episodes(profile_id,server_id,series_key,episode_id,watched_ts) VALUES(?,?,?,?,?) '
        'ON CONFLICT(profile_id,server_id,series_key,episode_id) DO UPDATE SET watched_ts=excluded.watched_ts',
        [activeProfileId, serverId, seriesKey, episodeId, _now],
      );

  List<Map<String, Object?>> allWatchedEpisodes({int? profileId}) => [
        for (final row in profileId == null
            ? db.select(
                'SELECT profile_id,server_id,series_key,episode_id,watched_ts FROM watched_episodes',
              )
            : db.select(
                'SELECT profile_id,server_id,series_key,episode_id,watched_ts FROM watched_episodes WHERE profile_id=?',
                [profileId],
              ))
          Map.of(row),
      ];

  /// First existing unwatched episode after the furthest watched one. Only
  /// episodes with known season and episode numbers count as ordered, so
  /// series without a reliable order (e.g. ungrouped Xtream cards) return null.
  NextEpisode? nextEpisode(MediaItem item) {
    final info = db.select('SELECT series_key FROM items WHERE id=?', [item.id]);
    if (info.isEmpty || info.first['series_key'] == null) return null;
    final key = info.first['series_key'] as String;
    final pid = activeProfileId;
    final anchor = db.select(
      'SELECT w.season_no AS s, w.episode_no AS e FROM items w '
      'JOIN watched_episodes we ON we.profile_id=? AND we.server_id=w.server_id '
      'AND we.series_key IN (w.series_key, CAST(w.category_id AS TEXT) || \':\' || w.series_key) '
      'AND we.episode_id=w.ext_id '
      "WHERE w.server_id=? AND w.category_id=? AND w.series_key=? AND w.section='series' "
      'AND w.season_no IS NOT NULL AND w.episode_no IS NOT NULL '
      'ORDER BY w.season_no DESC, w.episode_no DESC LIMIT 1',
      [pid, item.serverId, item.categoryId, key],
    );
    if (anchor.isEmpty) return null;
    final rows = db.select(
      'SELECT n.* FROM items n '
      "WHERE n.server_id=? AND n.category_id=? AND n.series_key=? AND n.section='series' "
      'AND n.season_no IS NOT NULL AND n.episode_no IS NOT NULL '
      'AND (n.season_no>? OR (n.season_no=? AND n.episode_no>?)) '
      'AND NOT EXISTS (SELECT 1 FROM watched_episodes nw WHERE nw.profile_id=? AND nw.server_id=n.server_id '
      'AND nw.series_key IN (n.series_key, CAST(n.category_id AS TEXT) || \':\' || n.series_key) '
      'AND nw.episode_id=n.ext_id) '
      'ORDER BY n.season_no, n.episode_no, n.id LIMIT 1',
      [item.serverId, item.categoryId, key, anchor.first['s'], anchor.first['s'], anchor.first['e'], pid],
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    return NextEpisode(MediaItem.fromRow(r), r['season_no'] as int, r['episode_no'] as int);
  }

  List<MediaItem> seriesEpisodes(MediaItem item) {
    final info = db.select('SELECT series_key FROM items WHERE id=?', [item.id]);
    if (info.isEmpty || info.first['series_key'] == null) return [item];
    return db.select("SELECT * FROM items WHERE server_id=? AND section='series' AND category_id=? AND series_key=? ORDER BY season_no,episode_no,id",
      [item.serverId,item.categoryId,info.first['series_key']]).map(MediaItem.fromRow).toList();
  }

  // ───────────────────────── İçerik listeleri ─────────────────────────

  ({String from, String order, List<Object?> args, int cap}) _parts(ListSpec s) {
    final base = [s.serverId, s.section.name];
    final pid = activeProfileId;
    final vis = _categoryVisibilitySql('c');
    switch (s.kind) {
      case ListKind.category:
        return (from: 'FROM items i WHERE i.category_id=?', order: 'i.id', args: [s.categoryId], cap: 1 << 30);
      case ListKind.categoryRecent:
        return (
          from: 'FROM items i WHERE i.category_id=?',
          order: 'i.added_ts DESC, i.id DESC',
          args: [s.categoryId],
          cap: 200,
        );
      case ListKind.categoryTrends:
        return (
          from: 'FROM items i WHERE i.category_id=?',
          order: 'i.play_count DESC, i.rating DESC, i.id DESC',
          args: [s.categoryId],
          cap: 10,
        );
      case ListKind.recent:
        return (
          from: 'FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis '
              'WHERE i.server_id=? AND i.section=?',
          order: 'i.added_ts DESC, i.id DESC',
          args: base,
          cap: 100,
        );
      case ListKind.trends:
        // Yalnızca TR kodlu kategorilerden en çok izlenen 5 kategori ve içindeki
        // en çok izlenen/yüksek puanlı içerikler.
        return (
          from: 'FROM items i WHERE i.category_id IN ('
              'SELECT i2.category_id FROM items i2 JOIN v_categories c ON c.id=i2.category_id AND $vis AND c.is_tr=1 '
              'WHERE i2.server_id=? AND i2.section=? GROUP BY i2.category_id '
              'ORDER BY SUM(i2.play_count) DESC, AVG(i2.rating) DESC LIMIT 5)',
          order: 'i.play_count DESC, i.rating DESC, i.id DESC',
          args: base,
          cap: 60,
        );
      case ListKind.continueWatching:
        final matchProgressKey =
            "(p.key = (CAST(i.server_id AS TEXT) || '|' || i.section || '|' || i.ext_id) "
            "OR (i.section='series' AND substr(p.key,1,length(CAST(i.server_id AS TEXT) || '|' || i.section || '|' || i.ext_id || '|')) = (CAST(i.server_id AS TEXT) || '|' || i.section || '|' || i.ext_id || '|')) "
            "OR (i.section='series' AND i.series_key IS NOT NULL AND EXISTS ("
            'SELECT 1 FROM items j WHERE j.server_id=i.server_id AND j.category_id=i.category_id '
            "AND j.series_key=i.series_key AND p.key=(CAST(j.server_id AS TEXT) || '|' || j.section || '|' || j.ext_id))))";
        final matchProgress =
            'EXISTS (SELECT 1 FROM progress p WHERE p.profile_id=? AND $matchProgressKey '
            'AND p.position_ms>0 AND p.duration_ms>0 '
            'AND p.position_ms < p.duration_ms*0.95)';
        final matchHistoryCond =
            'h.profile_id=$pid AND h.server_id=i.server_id AND h.section=i.section '
            'AND (h.ext_id=i.ext_id '
            "OR (i.section='series' AND i.series_key IS NOT NULL AND EXISTS ("
            'SELECT 1 FROM items j WHERE j.server_id=i.server_id AND j.category_id=i.category_id '
            'AND j.series_key=i.series_key AND j.ext_id=h.ext_id)))';
        final matchWatchedNext =
            "(i.section='series' AND i.series_key IS NOT NULL AND EXISTS ("
            'SELECT 1 FROM items w JOIN watched_episodes we ON we.profile_id=? AND we.server_id=w.server_id '
            'AND we.series_key IN (w.series_key, CAST(w.category_id AS TEXT) || \':\' || w.series_key) '
            'AND we.episode_id=w.ext_id '
            'JOIN items n ON n.server_id=w.server_id AND n.category_id=w.category_id '
            "AND n.series_key=w.series_key AND n.section='series' "
            'AND w.season_no IS NOT NULL AND w.episode_no IS NOT NULL AND n.season_no IS NOT NULL AND n.episode_no IS NOT NULL '
            'AND (n.season_no>w.season_no OR (n.season_no=w.season_no AND n.episode_no>w.episode_no)) '
            'WHERE w.server_id=i.server_id AND w.category_id=i.category_id AND w.series_key=i.series_key '
            "AND w.section='series' AND NOT EXISTS ("
            'SELECT 1 FROM watched_episodes nw WHERE nw.profile_id=? AND nw.server_id=n.server_id '
            'AND nw.series_key IN (n.series_key, CAST(n.category_id AS TEXT) || \':\' || n.series_key) '
            'AND nw.episode_id=n.ext_id)))';
        return (
          from: 'FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis '
              'WHERE i.server_id=? AND i.section=? AND ('
              '$matchProgress '
              'OR EXISTS (SELECT 1 FROM history h WHERE $matchHistoryCond) '
              'OR $matchWatchedNext)',
          order:
              'MAX(COALESCE((SELECT MAX(h.watched_ts) FROM history h WHERE $matchHistoryCond), 0), '
              'COALESCE((SELECT MAX(p.updated) FROM progress p WHERE p.profile_id=$pid AND $matchProgressKey '
              'AND p.position_ms>0 AND p.duration_ms>0 AND p.position_ms < p.duration_ms*0.95), 0)) DESC, '
              'i.id DESC',
          args: [...base, pid, pid, pid],
          cap: 200,
        );
      case ListKind.favorites:
        return (
          from: 'FROM favorites f JOIN items i ON i.server_id=f.server_id AND i.section=f.section '
              'AND i.ext_id=f.ext_id JOIN v_categories c ON c.id=i.category_id AND $vis '
              'WHERE f.profile_id=? AND f.server_id=? AND f.section=?',
          order: 'f.added_ts DESC',
          args: [pid, ...base],
          cap: 1 << 30,
        );
      case ListKind.history:
        final matchHistory =
            'h.profile_id=$pid AND h.server_id=i.server_id AND h.section=i.section '
            'AND (h.ext_id=i.ext_id '
            "OR (i.section='series' AND i.series_key IS NOT NULL AND EXISTS ("
            'SELECT 1 FROM items j WHERE j.server_id=i.server_id AND j.category_id=i.category_id '
            'AND j.series_key=i.series_key AND j.ext_id=h.ext_id)))';
        return (
          from: 'FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis '
              'WHERE i.server_id=? AND i.section=? '
              'AND EXISTS (SELECT 1 FROM history h WHERE $matchHistory)',
          order: '(SELECT MAX(h.watched_ts) FROM history h WHERE $matchHistory) DESC',
          args: base,
          cap: historyLimit,
        );
    }
  }

  String _groupedFrom(ListSpec s, String from) {
    if (s.section != Section.series) return from;
    // Representative is the earliest row of a series within a category.
    // No grouping for Xtream series cards or unrecognized episode names.
    final predicate = "(i.series_key IS NULL OR i.id=(SELECT MIN(j.id) FROM items j WHERE j.server_id=i.server_id AND j.section='series' AND j.category_id=i.category_id AND j.series_key=i.series_key))";
    return '$from AND $predicate';
  }

  int count(ListSpec s) {
    final p = _parts(s);
    return db
        .select('SELECT COUNT(*) FROM (SELECT 1 ${_groupedFrom(s, p.from)} LIMIT ${p.cap})', p.args)
        .first
        .columnAt(0) as int;
  }

  List<MediaItem> page(ListSpec s, int offset, int limit) {
    final p = _parts(s);
    final lim = math.min(limit, p.cap - offset);
    if (lim <= 0) return const [];
    return db
        .select('SELECT i.* ${_groupedFrom(s, p.from)} ORDER BY ${p.order} LIMIT ? OFFSET ?',
            [...p.args, lim, offset])
        .map(MediaItem.fromRow)
        .toList();
  }

  // ───────────────────────── Favoriler ─────────────────────────

  bool isFav(MediaItem i) => db.select(
          'SELECT 1 FROM favorites WHERE profile_id=? AND server_id=? AND section=? AND ext_id=?',
          [activeProfileId, i.serverId, i.section.name, i.extId]).isNotEmpty;

  /// Tek tıkla ekle/çıkar. Yeni durumu döndürür.
  bool toggleFav(MediaItem i) {
    final k = [activeProfileId, i.serverId, i.section.name, i.extId];
    if (isFav(i)) {
      db.execute(
          'DELETE FROM favorites WHERE profile_id=? AND server_id=? AND section=? AND ext_id=?', k);
      return false;
    }
    db.execute(
        'INSERT INTO favorites(profile_id,server_id,section,ext_id,added_ts) VALUES(?,?,?,?,?)',
        [...k, _now]);
    return true;
  }

  // ───────────────────────── Geçmiş (en fazla 20) ─────────────────────────

  void addHistory(MediaItem i, {String? epTitle}) {
    final pid = activeProfileId;
    final k = [pid, i.serverId, i.section.name, i.extId];
    db.execute(
        'INSERT INTO history(profile_id,server_id,section,ext_id,watched_ts,ep_title) VALUES(?,?,?,?,?,?) '
        'ON CONFLICT(profile_id,server_id,section,ext_id) DO UPDATE SET watched_ts=excluded.watched_ts, ep_title=excluded.ep_title',
        [...k, _now, epTitle]);
    // 20'yi aşınca en eski kayıt otomatik düşer.
    db.execute(
        'DELETE FROM history WHERE profile_id=? AND server_id=? AND section=? AND ext_id NOT IN '
        '(SELECT ext_id FROM history WHERE profile_id=? AND server_id=? AND section=? ORDER BY watched_ts DESC LIMIT ?)',
        [pid, i.serverId, i.section.name, pid, i.serverId, i.section.name, historyLimit]);
    db.execute('UPDATE items SET play_count=play_count+1 WHERE id=?', [i.id]); // Trendler için
  }

  /// Favoriler/Son izlenenler/İzlemeye devam et listesinden seçilenleri sil.
  void removeFromList(ListKind kind, Iterable<MediaItem> items) {
    final pid = activeProfileId;
    if (kind == ListKind.favorites) {
      final st = db.prepare(
          'DELETE FROM favorites WHERE profile_id=? AND server_id=? AND section=? AND ext_id=?');
      db.execute('BEGIN');
      for (final i in items) {
        st.execute([pid, i.serverId, i.section.name, i.extId]);
      }
      db.execute('COMMIT');
      st.dispose();
      return;
    }
    final isContinue = kind == ListKind.continueWatching;
    final st = db.prepare(
        'DELETE FROM history WHERE profile_id=? AND server_id=? AND section=? AND ext_id=?');
    db.execute('BEGIN');
    for (final i in items) {
      st.execute([pid, i.serverId, i.section.name, i.extId]);
      final sKey = i.section == Section.series ? seriesKey(i.id) : null;
      if (i.section == Section.series && sKey != null) {
        db.execute(
          'DELETE FROM history WHERE profile_id=? AND server_id=? AND section=? '
          'AND ext_id IN (SELECT ext_id FROM items WHERE server_id=? AND category_id=? AND series_key=?)',
          [pid, i.serverId, i.section.name, i.serverId, i.categoryId, sKey],
        );
      }
      if (isContinue) {
        final directKey = progressKeyFor(i);
        db.execute(
          'DELETE FROM progress WHERE profile_id=? AND (key=? OR key LIKE ?)',
          [pid, directKey, '$directKey|%'],
        );
        if (i.section == Section.series) {
          if (sKey != null) {
            db.execute(
              'DELETE FROM progress WHERE profile_id=? AND key IN ('
              "SELECT CAST(server_id AS TEXT) || '|' || section || '|' || ext_id "
              'FROM items WHERE server_id=? AND category_id=? AND series_key=?)',
              [pid, i.serverId, i.categoryId, sKey],
            );
            db.execute(
              'DELETE FROM watched_episodes WHERE profile_id=? AND server_id=? '
              'AND series_key IN (?, ?)',
              [pid, i.serverId, sKey, '${i.categoryId}:$sKey'],
            );
          }
          db.execute(
            'DELETE FROM watched_episodes WHERE profile_id=? AND server_id=? AND series_key=?',
            [pid, i.serverId, i.extId],
          );
        }
      }
    }
    db.execute('COMMIT');
    st.dispose();
  }

  /// "Tümünü temizle".
  void clearList(ListSpec s) {
    final pid = activeProfileId;
    if (s.kind == ListKind.favorites) {
      db.execute(
          'DELETE FROM favorites WHERE profile_id=? AND server_id=? AND section=?',
          [pid, s.serverId, s.section.name]);
      return;
    }
    if (s.kind == ListKind.continueWatching) {
      db.execute('BEGIN');
      db.execute(
          'DELETE FROM history WHERE profile_id=? AND server_id=? AND section=?',
          [pid, s.serverId, s.section.name]);
      db.execute(
          'DELETE FROM progress WHERE profile_id=? AND key LIKE ?',
          [pid, '${s.serverId}|${s.section.name}|%']);
      if (s.section == Section.series) {
        db.execute(
            'DELETE FROM watched_episodes WHERE profile_id=? AND server_id=?',
            [pid, s.serverId]);
      }
      db.execute('COMMIT');
      return;
    }
    db.execute(
        'DELETE FROM history WHERE profile_id=? AND server_id=? AND section=?',
        [pid, s.serverId, s.section.name]);
  }

  // ───────────────────────── Kaldığın yerden devam ─────────────────────────

  void saveProgress(String key, int posMs, int durMs) => db.execute(
      'INSERT OR REPLACE INTO progress(profile_id,key,position_ms,duration_ms,updated) VALUES(?,?,?,?,?)',
      [activeProfileId, key, posMs, durMs, _now]);

  void clearProgress(String key) => db.execute(
      'DELETE FROM progress WHERE profile_id=? AND key=?', [activeProfileId, key]);

  ({int pos, int dur})? progress(String key) {
    final r = db.select(
        'SELECT position_ms,duration_ms FROM progress WHERE profile_id=? AND key=?',
        [activeProfileId, key]);
    if (r.isEmpty) return null;
    return (pos: r.first['position_ms'] as int, dur: r.first['duration_ms'] as int);
  }

  /// İçerik (film veya dizi) için geçerli en güncel aktif ilerlemeyi döndürür.
  /// Dizilerde hem Xtream bölüm anahtarlarını (`server|series|seriesExtId|epId`)
  /// hem de M3U kardeş bölümlerini tarar.
  ({int pos, int dur})? itemProgress(MediaItem item) {
    final direct = progress(progressKeyFor(item));
    if (direct != null &&
        direct.pos > 0 &&
        direct.dur > 0 &&
        direct.pos < direct.dur * 0.95) {
      return direct;
    }
    if (item.section != Section.series) return null;
    final pid = activeProfileId;
    final xtreamRows = db.select(
      'SELECT position_ms, duration_ms FROM progress '
      'WHERE profile_id=? AND key LIKE ? AND position_ms>0 AND duration_ms>0 '
      'AND position_ms<duration_ms*0.95 ORDER BY updated DESC LIMIT 1',
      [pid, '${item.serverId}|series|${item.extId}|%'],
    );
    if (xtreamRows.isNotEmpty) {
      return (
        pos: xtreamRows.first['position_ms'] as int,
        dur: xtreamRows.first['duration_ms'] as int,
      );
    }
    final sKey = seriesKey(item.id);
    if (sKey == null) return null;
    final m3uRows = db.select(
      'SELECT p.position_ms, p.duration_ms FROM progress p '
      'JOIN items j ON j.server_id=? AND j.category_id=? AND j.series_key=? '
      "AND p.key=(CAST(j.server_id AS TEXT) || '|' || j.section || '|' || j.ext_id) "
      'WHERE p.profile_id=? AND p.position_ms>0 AND p.duration_ms>0 '
      'AND p.position_ms<p.duration_ms*0.95 ORDER BY p.updated DESC LIMIT 1',
      [item.serverId, item.categoryId, sKey, pid],
    );
    if (m3uRows.isEmpty) return null;
    return (
      pos: m3uRows.first['position_ms'] as int,
      dur: m3uRows.first['duration_ms'] as int,
    );
  }

  // ───────────────────────── Tamga Discover koleksiyonları (indeksli, hızlı) ─────────────────────────

  List<MediaItem> _dedupeSeriesRows(Iterable<Row> rows, int limit) {
    final out = <MediaItem>[];
    final seenSeries = <String>{};
    final seenItems = <int>{};
    for (final r in rows) {
      final item = MediaItem.fromRow(r);
      if (!seenItems.add(item.id)) continue;
      if (item.section == Section.series) {
        final sKey = r['series_key'] as String?;
        if (sKey != null && sKey.isNotEmpty) {
          if (!seenSeries.add('${item.categoryId}|$sKey')) continue;
        }
      }
      out.add(item);
      if (out.length >= limit) break;
    }
    return out;
  }

  MediaItem? _representativeSeriesItem(int serverId, int categoryId, String seriesKey) {
    final rows = db.select(
      "SELECT * FROM items WHERE server_id=? AND section='series' "
      'AND category_id=? AND series_key=? ORDER BY id LIMIT 1',
      [serverId, categoryId, seriesKey],
    );
    return rows.isEmpty ? null : MediaItem.fromRow(rows.first);
  }

  List<MediaItem> discoverContinueWatching(int serverId, {int limit = 15}) {
    final pid = activeProfileId;
    final vis = _categoryVisibilitySql('c');
    final out = <MediaItem>[];
    final seenIds = <int>{};
    final seenSeries = <String>{};

    void addIfVisible(Row r) {
      final item = MediaItem.fromRow(r);
      if (item.section == Section.series) {
        final sKey = r['series_key'] as String?;
        if (sKey != null && sKey.isNotEmpty) {
          if (!seenSeries.add('${item.categoryId}|$sKey')) return;
          final rep = _representativeSeriesItem(item.serverId, item.categoryId, sKey);
          if (rep != null && seenIds.add(rep.id)) {
            out.add(rep);
            return;
          }
        }
      }
      if (seenIds.add(item.id)) out.add(item);
    }

    // 1. Progress tablosu küçük kullanıcı tablosudur: doğrudan indeksli arama yapar.
    final progRows = db.select(
      'SELECT key FROM progress WHERE profile_id=? AND key LIKE ? '
      'AND position_ms>0 AND duration_ms>0 AND position_ms<duration_ms*0.95 '
      'ORDER BY updated DESC LIMIT ?',
      [pid, '$serverId|%', limit * 3],
    );
    for (final pr in progRows) {
      final parts = (pr['key'] as String).split('|');
      if (parts.length < 3) continue;
      final sectionName = parts[1];
      if (sectionName != 'movie' && sectionName != 'series') continue;
      final extId = parts[2];
      final items = db.select(
        'SELECT i.* FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis '
        'WHERE i.server_id=? AND i.section=? AND i.ext_id=? LIMIT 1',
        [serverId, sectionName, extId],
      );
      if (items.isNotEmpty) addIfVisible(items.first);
      if (out.length >= limit) return out;
    }

    // 2. İzlenmiş bölümü olup sıradaki bölümü bekleyen diziler.
    for (final entry in discoverUnfinishedSeries(serverId, limit: limit)) {
      if (seenIds.add(entry.item.id)) out.add(entry.item);
      if (out.length >= limit) return out;
    }

    // 3. Yakın zamanda açılan film ve diziler (history ile birleşik tek akış).
    final histRows = db.select(
      'SELECT i.* FROM history h '
      'JOIN items i ON i.server_id=h.server_id AND i.section=h.section AND i.ext_id=h.ext_id '
      'JOIN v_categories c ON c.id=i.category_id AND $vis '
      "WHERE h.profile_id=? AND h.server_id=? AND h.section IN ('movie','series') "
      'ORDER BY h.watched_ts DESC LIMIT ?',
      [pid, serverId, limit * 3],
    );
    for (final hr in histRows) {
      addIfVisible(hr);
      if (out.length >= limit) break;
    }
    return out;
  }

  List<({MediaItem item, NextEpisode? next})> discoverUnfinishedSeries(
    int serverId, {
    int limit = 15,
  }) {
    final pid = activeProfileId;
    final vis = _categoryVisibilitySql('c');
    final out = <({MediaItem item, NextEpisode? next})>[];
    final seenSeries = <String>{};
    final seenIds = <int>{};

    // Önce izlenen bölüm kaydı bulunan dizilerden kontrol et (küçük tablo).
    final watchedKeys = db.select(
      'SELECT series_key, MAX(watched_ts) AS ts FROM watched_episodes '
      'WHERE profile_id=? AND server_id=? GROUP BY series_key ORDER BY ts DESC LIMIT ?',
      [pid, serverId, limit * 2],
    );
    for (final wk in watchedKeys) {
      final rawKey = wk['series_key'] as String;
      final normalizedKey = rawKey.contains(':')
          ? rawKey.substring(rawKey.indexOf(':') + 1)
          : rawKey;
      final rows = db.select(
        'SELECT i.* FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis '
        "WHERE i.server_id=? AND i.section='series' AND (i.series_key=? OR i.ext_id=?) "
        'ORDER BY i.id LIMIT 1',
        [serverId, normalizedKey, rawKey],
      );
      if (rows.isEmpty) continue;
      final item = MediaItem.fromRow(rows.first);
      final sKey = rows.first['series_key'] as String?;
      final next = nextEpisode(item);
      if (next != null &&
          (sKey == null || seenSeries.add('${item.categoryId}|$sKey')) &&
          seenIds.add(item.id)) {
        out.add((item: item, next: next));
        if (out.length >= limit) return out;
      }
    }

    // Yarıda kalmış dizi ilerlemelerini ekle.
    final progRows = db.select(
      'SELECT key FROM progress WHERE profile_id=? AND key LIKE ? '
      'AND position_ms>0 AND duration_ms>0 AND position_ms<duration_ms*0.95 '
      'ORDER BY updated DESC LIMIT ?',
      [pid, '$serverId|series|%', limit * 2],
    );
    for (final pr in progRows) {
      final parts = (pr['key'] as String).split('|');
      if (parts.length < 3) continue;
      final rows = db.select(
        'SELECT i.* FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis '
        "WHERE i.server_id=? AND i.section='series' AND i.ext_id=? LIMIT 1",
        [serverId, parts[2]],
      );
      if (rows.isEmpty) continue;
      final r = rows.first;
      final sKey = r['series_key'] as String?;
      var item = MediaItem.fromRow(r);
      if (sKey != null && sKey.isNotEmpty) {
        if (!seenSeries.add('${item.categoryId}|$sKey')) continue;
        item = _representativeSeriesItem(item.serverId, item.categoryId, sKey) ?? item;
      }
      if (seenIds.add(item.id)) {
        out.add((item: item, next: nextEpisode(item)));
        if (out.length >= limit) break;
      }
    }
    return out;
  }

  List<MediaItem> discoverNewEpisodes(int serverId, {int limit = 15}) {
    final pid = activeProfileId;
    final vis = _categoryVisibilitySql('c');
    final favExtIds = {
      for (final r in db.select(
        "SELECT ext_id FROM favorites WHERE profile_id=? AND server_id=? AND section='series'",
        [pid, serverId],
      ))
        r['ext_id'] as String,
    };
    final watchedKeys = {
      for (final r in db.select(
        'SELECT DISTINCT series_key FROM watched_episodes WHERE profile_id=? AND server_id=?',
        [pid, serverId],
      ))
        r['series_key'] as String,
    };
    final rows = db.select(
      'SELECT i.* FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis '
      "WHERE i.server_id=? AND i.section='series' "
      'ORDER BY i.added_ts DESC, i.id DESC LIMIT ?',
      [serverId, limit * 8],
    );
    final prioritized = <Row>[];
    final rest = <Row>[];
    for (final r in rows) {
      final extId = r['ext_id'] as String;
      final sKey = r['series_key'] as String?;
      if (favExtIds.contains(extId) || (sKey != null && watchedKeys.contains(sKey))) {
        prioritized.add(r);
      } else {
        rest.add(r);
      }
    }
    return _dedupeSeriesRows([...prioritized, ...rest], limit);
  }

  List<MediaItem> discoverRecentlyAdded(int serverId, {int limit = 20}) {
    final vis = _categoryVisibilitySql('c');
    final movies = db.select(
      'SELECT i.* FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis '
      "WHERE i.server_id=? AND i.section='movie' "
      'ORDER BY i.added_ts DESC, i.id DESC LIMIT ?',
      [serverId, limit * 2],
    );
    final series = db.select(
      'SELECT i.* FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis '
      "WHERE i.server_id=? AND i.section='series' "
      'ORDER BY i.added_ts DESC, i.id DESC LIMIT ?',
      [serverId, limit * 6],
    );
    final combined = <Row>[...movies, ...series]
      ..sort((a, b) {
        final cmp = (b['added_ts'] as int).compareTo(a['added_ts'] as int);
        return cmp != 0 ? cmp : (b['id'] as int).compareTo(a['id'] as int);
      });
    return _dedupeSeriesRows(combined, limit);
  }

  List<MediaItem> discoverTamgaTrends(int serverId, {int limit = 20}) {
    final vis = _categoryVisibilitySql('c');
    final movies = db.select(
      'SELECT i.* FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis AND c.is_tr=1 '
      "WHERE i.server_id=? AND i.section='movie' "
      'ORDER BY i.play_count DESC, i.rating DESC, i.added_ts DESC, i.id DESC LIMIT ?',
      [serverId, limit * 2],
    );
    final series = db.select(
      'SELECT i.* FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis AND c.is_tr=1 '
      "WHERE i.server_id=? AND i.section='series' "
      'ORDER BY i.play_count DESC, i.rating DESC, i.added_ts DESC, i.id DESC LIMIT ?',
      [serverId, limit * 6],
    );
    final combined = <Row>[...movies, ...series]
      ..sort((a, b) {
        final playCmp = (b['play_count'] as int).compareTo(a['play_count'] as int);
        if (playCmp != 0) return playCmp;
        final ratingCmp =
            (b['rating'] as num).toDouble().compareTo((a['rating'] as num).toDouble());
        if (ratingCmp != 0) return ratingCmp;
        return (b['id'] as int).compareTo(a['id'] as int);
      });
    return _dedupeSeriesRows(combined, limit);
  }

  /// Tamga Cinema Ekran Koruyucusu için yalnızca TR kodlu, kilitsiz, gizlenmemiş
  /// ve posterli film/dizi vitrini döndürür (dizi bölümleri tekilleştirilir,
  /// çocuk profili kısıtlamalarına uyar, indeksli ve milisaniyeler içinde çalışır).
  List<({MediaItem item, String categoryName})> screensaverShowcaseTr(
    int serverId, {
    int limit = 30,
  }) {
    final vis = _categoryVisibilitySql('c');
    final safeFilter = '$vis AND c.locked=0 AND c.is_tr=1 AND ${_nonAdultCategorySql('c')}';
    final movies = db.select(
      'SELECT i.*, c.name AS cat_name FROM items i '
      'JOIN v_categories c ON c.id=i.category_id AND $safeFilter '
      "WHERE i.server_id=? AND i.section='movie' AND i.logo IS NOT NULL AND i.logo<>'' "
      'ORDER BY i.rating DESC, i.added_ts DESC, i.id DESC LIMIT ?',
      [serverId, limit * 2],
    );
    final series = db.select(
      'SELECT i.*, c.name AS cat_name FROM items i '
      'JOIN v_categories c ON c.id=i.category_id AND $safeFilter '
      "WHERE i.server_id=? AND i.section='series' AND i.logo IS NOT NULL AND i.logo<>'' "
      "GROUP BY i.category_id, COALESCE(NULLIF(i.series_key,''), i.ext_id) "
      'ORDER BY MAX(i.rating) DESC, MAX(i.added_ts) DESC, i.id DESC LIMIT ?',
      [serverId, limit * 2],
    );

    final out = <({MediaItem item, String categoryName})>[];
    final seenIds = <int>{};
    final seenSeries = <String>{};

    bool tryAdd(Row r) {
      final item = MediaItem.fromRow(r);
      if (!seenIds.add(item.id)) return false;
      if (item.section == Section.series) {
        final sKey = r['series_key'] as String?;
        if (sKey != null && sKey.isNotEmpty) {
          if (!seenSeries.add('${item.categoryId}|$sKey')) return false;
        }
      }
      final catName = (r['cat_name'] as String?) ?? item.section.label;
      out.add((item: item, categoryName: catName));
      return true;
    }

    // Film ve dizileri dengeli biçimde sırayla harmanla (1 film, 1 dizi...).
    var mi = 0;
    var si = 0;
    while (out.length < limit && (mi < movies.length || si < series.length)) {
      while (mi < movies.length) {
        if (tryAdd(movies[mi++])) break;
      }
      if (out.length >= limit) break;
      while (si < series.length) {
        if (tryAdd(series[si++])) break;
      }
    }
    return out;
  }

  static const _trPlatformSpecs = <({String label, List<String> catTokens, List<String> itemTokens})>[
    (label: 'TR Netflix', catTokens: ['netflix', 'ntf'], itemTokens: ['netflix', 'tr-ntf', 'tr ntf']),
    (label: 'TR Amazon', catTokens: ['amazon', 'prime'], itemTokens: ['amazon', 'prime']),
    (label: 'TR Apple TV', catTokens: ['apple'], itemTokens: ['apple tv', 'appletv']),
    (label: 'TR Disney', catTokens: ['disney'], itemTokens: ['disney']),
    (label: 'TR HBO', catTokens: ['hbo', 'max'], itemTokens: ['hbo', 'tr-max', 'tr max']),
  ];

  static bool _matchesPlatformName(String foldedName, List<String> tokens) {
    for (final t in tokens) {
      if (t == 'max' || t == 'ntf') {
        if (RegExp('(^|[^a-z0-9])$t([^a-z0-9]|\$)').hasMatch(foldedName)) return true;
      } else if (foldedName.contains(t)) {
        return true;
      }
    }
    return false;
  }

  /// TR kodlu sağlayıcı kategorilerinden 5 platform için ilk 10 içeriği döndürür.
  List<({String platform, List<MediaItem> items})> discoverTrPlatformTop10(
    int serverId, {
    int limit = 10,
  }) {
    final vis = _categoryVisibilitySql('c');
    final trCategories = db.select(
      'SELECT c.id, c.name FROM v_categories c '
      "WHERE c.server_id=? AND c.section IN ('movie','series') AND $vis AND c.is_tr=1",
      [serverId],
    );
    final results = <({String platform, List<MediaItem> items})>[];

    for (final spec in _trPlatformSpecs) {
      final catIds = <int>[];
      for (final c in trCategories) {
        final folded = fold(c['name'] as String);
        if (_matchesPlatformName(folded, spec.catTokens)) {
          catIds.add(c['id'] as int);
        }
      }

      List<MediaItem> items = const [];
      if (catIds.isNotEmpty) {
        final placeholders = List.filled(catIds.length, '?').join(',');
        final rows = db.select(
          'SELECT i.* FROM items i '
          'WHERE i.category_id IN ($placeholders) '
          'ORDER BY i.play_count DESC, i.rating DESC, i.added_ts DESC, i.id DESC LIMIT ?',
          [...catIds, limit * 6],
        );
        items = _dedupeSeriesRows(rows, limit);
      } else {
        // Ayrı kategori yoksa TR kategorilerindeki öğe adlarında platform etiketi ara (örn. | TR-NTF |).
        final likeClauses = List.filled(spec.itemTokens.length, "i.name_norm LIKE ? ESCAPE '\\'").join(' OR ');
        final likeArgs = [for (final t in spec.itemTokens) _like(t)];
        final rows = db.select(
          'SELECT i.* FROM items i '
          'JOIN v_categories c ON c.id=i.category_id AND $vis AND c.is_tr=1 '
          "WHERE i.server_id=? AND i.section IN ('movie','series') AND ($likeClauses) "
          'ORDER BY i.play_count DESC, i.rating DESC, i.added_ts DESC, i.id DESC LIMIT ?',
          [serverId, ...likeArgs, limit * 6],
        );
        items = _dedupeSeriesRows(rows, limit);
      }

      results.add((platform: spec.label, items: items));
    }
    return results;
  }

  List<MediaItem> discoverFavorites(int serverId, {int limit = 20}) {
    final vis = _categoryVisibilitySql('c');
    final rows = db.select(
      'SELECT i.* FROM favorites f '
      'JOIN items i ON i.server_id=f.server_id AND i.section=f.section AND i.ext_id=f.ext_id '
      'JOIN v_categories c ON c.id=i.category_id AND $vis '
      "WHERE f.profile_id=? AND f.server_id=? AND f.section IN ('movie','series') "
      'ORDER BY f.added_ts DESC LIMIT ?',
      [activeProfileId, serverId, limit * 4],
    );
    return _dedupeSeriesRows(rows, limit);
  }

  List<MediaItem> discoverUnwatchedMovies(int serverId, {int limit = 20}) {
    final pid = activeProfileId;
    final vis = _categoryVisibilitySql('c');
    final watchedIds = {
      for (final r in db.select(
        "SELECT ext_id FROM history WHERE profile_id=? AND server_id=? AND section='movie'",
        [pid, serverId],
      ))
        r['ext_id'] as String,
    };
    for (final r in db.select(
      'SELECT key FROM progress WHERE profile_id=? AND key LIKE ? AND position_ms>30000',
      [pid, '$serverId|movie|%'],
    )) {
      final parts = (r['key'] as String).split('|');
      if (parts.length >= 3) watchedIds.add(parts[2]);
    }
    final rows = db.select(
      'SELECT i.* FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis '
      "WHERE i.server_id=? AND i.section='movie' "
      'ORDER BY i.rating DESC, i.added_ts DESC, i.id DESC LIMIT ?',
      [serverId, limit * 3],
    );
    final out = <MediaItem>[];
    for (final r in rows) {
      final item = MediaItem.fromRow(r);
      if (watchedIds.contains(item.extId)) continue;
      out.add(item);
      if (out.length >= limit) break;
    }
    return out;
  }

  // ───────────────────────── Arama ─────────────────────────

  static String _like(String q) =>
      '%${fold(q).replaceAll('\\', '\\\\').replaceAll('%', '\\%').replaceAll('_', '\\_')}%';

  /// Yazdıkça filtreleyen arama. (Çok büyük listelerde FTS5'e geçilebilir.)
  List<MediaItem> search(int serverId, String q, {Section? section, int limit = 40}) {
    final vis = _categoryVisibilitySql('c');
    return db
        .select(
            'SELECT i.* FROM items i JOIN v_categories c ON c.id=i.category_id AND $vis '
            "WHERE i.server_id=? AND i.name_norm LIKE ? ESCAPE '\\' "
            '${section == null ? '' : 'AND i.section=?'} LIMIT ?',
            [serverId, _like(q), if (section != null) section.name, limit])
        .map(MediaItem.fromRow)
        .toList();
  }

  List<({EpgProgram program, MediaItem channel})> epgSearch(int serverId, String q, {int limit = 30}) {
    final vis = _categoryVisibilitySql('c');
    return db
        .select(
            'SELECT e.start_ts, e.end_ts, e.title, e.descr, i.* FROM epg e '
            'JOIN items i ON i.server_id=e.server_id AND i.epg_id=e.channel AND i.section=\'live\' '
            'JOIN v_categories c ON c.id=i.category_id AND $vis '
            "WHERE e.server_id=? AND e.title_norm LIKE ? ESCAPE '\\' AND e.end_ts>? "
            'ORDER BY e.start_ts LIMIT ?',
            [serverId, _like(q), _now ~/ 1000, limit])
        .map((r) => (program: EpgProgram.fromRow(r), channel: MediaItem.fromRow(r)))
        .toList();
  }

  // ───────────────────────── EPG ─────────────────────────

  List<EpgProgram> nowNext(int serverId, String channel, {int count = 2}) => db
      .select(
          'SELECT * FROM epg WHERE server_id=? AND channel=? AND end_ts>? ORDER BY start_ts LIMIT ?',
          [serverId, channel, _now ~/ 1000, count])
      .map(EpgProgram.fromRow)
      .toList();

  List<EpgProgram> schedule(int serverId, String channel, {int hours = 24}) {
    final n = _now ~/ 1000;
    return db
        .select(
            'SELECT * FROM epg WHERE server_id=? AND channel=? AND end_ts>? AND start_ts<? ORDER BY start_ts',
            [serverId, channel, n, n + hours * 3600])
        .map(EpgProgram.fromRow)
        .toList();
  }

  // ───────────────────────── Yerel medya ─────────────────────────

  static const _mediaExt = {
    'mp4', 'mkv', 'avi', 'mov', 'ts', 'webm', 'flv', 'wmv', 'm4v', 'mpg', 'mpeg',
    'mp3', 'flac', 'aac', 'ogg', 'wav', 'm4a', 'opus',
  };

  /// Dosyaları, bulundukları klasör adıyla kategori yaparak ekler (server_id = 0).
  int addLocalFiles(Iterable<String> paths) {
    final w = CatalogWriter(db, 0);
    var n = 0;
    try {
      for (final path in paths) {
        final ext = p.extension(path).replaceFirst('.', '').toLowerCase();
        if (!_mediaExt.contains(ext)) continue;
        final dir = p.dirname(path);
        final cat = w.category(Section.local, dir, p.basename(dir));
        w.item(Section.local, cat, fnv1a(path), p.basenameWithoutExtension(path),
            url: path, ext: ext, added: _now ~/ 1000);
        n++;
      }
    } finally {
      w.dispose(); // purgeStale çağrılmaz: yerel ekleme eklemelidir, silme yapmaz
    }
    return n;
  }

  Future<int> addLocalFolder(String dir) async {
    final files = <String>[];
    await for (final e in Directory(dir).list(recursive: true, followLinks: false)) {
      if (e is File) files.add(e.path);
    }
    return addLocalFiles(files);
  }

  // ───────────────────────── Yedekleme / Bulut Eşitleme için ham erişim ─────────────────────────

  List<Map<String, Object?>> allFavorites({int? profileId}) => [
        for (final r in profileId == null
            ? db.select('SELECT profile_id,server_id,section,ext_id,added_ts FROM favorites')
            : db.select(
                'SELECT profile_id,server_id,section,ext_id,added_ts FROM favorites WHERE profile_id=?',
                [profileId],
              ))
          Map.of(r),
      ];

  List<Map<String, Object?>> allProgress({int? profileId}) => [
        for (final r in profileId == null
            ? db.select('SELECT profile_id,key,position_ms,duration_ms,updated FROM progress')
            : db.select(
                'SELECT profile_id,key,position_ms,duration_ms,updated FROM progress WHERE profile_id=?',
                [profileId],
              ))
          Map.of(r),
      ];

  List<Map<String, Object?>> allPrefs() => [
        for (final r in db.select('SELECT server_id,section,ext_id,sort_order,hidden,locked FROM category_prefs'))
          Map.of(r)
      ];
}

class NextEpisode {
  const NextEpisode(this.item, this.season, this.episode);
  final MediaItem item;
  final int season, episode;

  String get label =>
      'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}';
}
