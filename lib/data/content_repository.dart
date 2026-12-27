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
  static const historyLimit = 20;
  static int get _now => DateTime.now().millisecondsSinceEpoch;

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
  List<Category> categories(int serverId, Section s, {bool hidden = false}) => db
      .select(
          'SELECT * FROM v_categories WHERE server_id=? AND section=? AND hidden=? '
          'ORDER BY (sort_order IS NULL), sort_order, is_tr DESC, src_index',
          [serverId, s.name, hidden ? 1 : 0])
      .map(Category.fromRow)
      .toList();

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
        'SELECT 1 FROM watched_episodes WHERE server_id=? AND series_key=? AND episode_id=?',
        [serverId, seriesKey, episodeId],
      ).isNotEmpty;

  void markEpisodeWatched(int serverId, String seriesKey, String episodeId) =>
      db.execute(
        'INSERT INTO watched_episodes(server_id,series_key,episode_id,watched_ts) VALUES(?,?,?,?) '
        'ON CONFLICT(server_id,series_key,episode_id) DO UPDATE SET watched_ts=excluded.watched_ts',
        [serverId, seriesKey, episodeId, _now],
      );

  List<Map<String, Object?>> allWatchedEpisodes() => [
        for (final row in db.select(
          'SELECT server_id,series_key,episode_id,watched_ts FROM watched_episodes',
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
    final anchor = db.select(
      'SELECT w.season_no AS s, w.episode_no AS e FROM items w '
      'JOIN watched_episodes we ON we.server_id=w.server_id AND we.series_key=w.series_key '
      'AND we.episode_id=w.ext_id '
      "WHERE w.server_id=? AND w.category_id=? AND w.series_key=? AND w.section='series' "
      'AND w.season_no IS NOT NULL AND w.episode_no IS NOT NULL '
      'ORDER BY w.season_no DESC, w.episode_no DESC LIMIT 1',
      [item.serverId, item.categoryId, key],
    );
    if (anchor.isEmpty) return null;
    final rows = db.select(
      'SELECT n.* FROM items n '
      "WHERE n.server_id=? AND n.category_id=? AND n.series_key=? AND n.section='series' "
      'AND n.season_no IS NOT NULL AND n.episode_no IS NOT NULL '
      'AND (n.season_no>? OR (n.season_no=? AND n.episode_no>?)) '
      'AND NOT EXISTS (SELECT 1 FROM watched_episodes nw WHERE nw.server_id=n.server_id '
      'AND nw.series_key=n.series_key AND nw.episode_id=n.ext_id) '
      'ORDER BY n.season_no, n.episode_no, n.id LIMIT 1',
      [item.serverId, item.categoryId, key, anchor.first['s'], anchor.first['s'], anchor.first['e']],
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
          from: 'FROM items i JOIN v_categories c ON c.id=i.category_id AND c.hidden=0 '
              'WHERE i.server_id=? AND i.section=?',
          order: 'i.added_ts DESC, i.id DESC',
          args: base,
          cap: 100,
        );
      case ListKind.trends:
        // En çok izlenen 5 kategori (yerel play_count; veri yoksa sunucu puanı) ve içindeki
        // en çok izlenen içerikler.
        return (
          from: 'FROM items i WHERE i.category_id IN ('
              'SELECT i2.category_id FROM items i2 JOIN v_categories c ON c.id=i2.category_id AND c.hidden=0 '
              'WHERE i2.server_id=? AND i2.section=? GROUP BY i2.category_id '
              'ORDER BY SUM(i2.play_count) DESC, AVG(i2.rating) DESC LIMIT 5)',
          order: 'i.play_count DESC, i.rating DESC, i.id DESC',
          args: base,
          cap: 60,
        );
      case ListKind.continueWatching:
        return (
          from: 'FROM items i JOIN v_categories c ON c.id=i.category_id AND c.hidden=0 '
              'WHERE i.server_id=? AND i.section=? AND (EXISTS ('
              'SELECT 1 FROM progress p WHERE '
              "(p.key = (CAST(i.server_id AS TEXT) || '|' || i.section || '|' || i.ext_id) "
              "OR (i.section='series' AND substr(p.key,1,length(CAST(i.server_id AS TEXT) || '|' || i.section || '|' || i.ext_id || '|')) = (CAST(i.server_id AS TEXT) || '|' || i.section || '|' || i.ext_id || '|')) "
              "OR (i.section='series' AND i.series_key IS NOT NULL AND EXISTS ("
              'SELECT 1 FROM items j WHERE j.server_id=i.server_id AND j.category_id=i.category_id '
              'AND j.series_key=i.series_key AND p.key=(CAST(j.server_id AS TEXT) || \'|\' || j.section || \'|\' || j.ext_id)))) '
              'AND p.position_ms>30000 AND p.duration_ms>0 '
              'AND p.position_ms < p.duration_ms*0.95) '
              // A finished episode keeps the series listed while a later episode is unwatched.
              "OR (i.section='series' AND i.series_key IS NOT NULL AND EXISTS ("
              'SELECT 1 FROM items w JOIN watched_episodes we ON we.server_id=w.server_id '
              'AND we.series_key=w.series_key AND we.episode_id=w.ext_id '
              'JOIN items n ON n.server_id=w.server_id AND n.category_id=w.category_id '
              'AND n.series_key=w.series_key AND n.section=\'series\' '
              'AND w.season_no IS NOT NULL AND w.episode_no IS NOT NULL AND n.season_no IS NOT NULL AND n.episode_no IS NOT NULL '
              'AND (n.season_no>w.season_no OR (n.season_no=w.season_no AND n.episode_no>w.episode_no)) '
              'WHERE w.server_id=i.server_id AND w.category_id=i.category_id AND w.series_key=i.series_key '
              'AND w.section=\'series\' AND NOT EXISTS ('
              'SELECT 1 FROM watched_episodes nw WHERE nw.server_id=n.server_id '
              'AND nw.series_key=n.series_key AND nw.episode_id=n.ext_id))))',
          order: 'i.id DESC',
          args: base,
          cap: 200,
        );
      case ListKind.favorites:
        return (
          from: 'FROM favorites f JOIN items i ON i.server_id=f.server_id AND i.section=f.section '
              'AND i.ext_id=f.ext_id WHERE f.server_id=? AND f.section=?',
          order: 'f.added_ts DESC',
          args: base,
          cap: 1 << 30,
        );
      case ListKind.history:
        return (
          from: 'FROM history h JOIN items i ON i.server_id=h.server_id AND i.section=h.section '
              'AND i.ext_id=h.ext_id WHERE h.server_id=? AND h.section=?',
          order: 'h.watched_ts DESC',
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
          'SELECT 1 FROM favorites WHERE server_id=? AND section=? AND ext_id=?',
          [i.serverId, i.section.name, i.extId]).isNotEmpty;

  /// Tek tıkla ekle/çıkar. Yeni durumu döndürür.
  bool toggleFav(MediaItem i) {
    final k = [i.serverId, i.section.name, i.extId];
    if (isFav(i)) {
      db.execute('DELETE FROM favorites WHERE server_id=? AND section=? AND ext_id=?', k);
      return false;
    }
    db.execute('INSERT INTO favorites(server_id,section,ext_id,added_ts) VALUES(?,?,?,?)', [...k, _now]);
    return true;
  }

  // ───────────────────────── Geçmiş (en fazla 20) ─────────────────────────

  void addHistory(MediaItem i, {String? epTitle}) {
    final k = [i.serverId, i.section.name, i.extId];
    db.execute(
        'INSERT INTO history(server_id,section,ext_id,watched_ts,ep_title) VALUES(?,?,?,?,?) '
        'ON CONFLICT(server_id,section,ext_id) DO UPDATE SET watched_ts=excluded.watched_ts, ep_title=excluded.ep_title',
        [...k, _now, epTitle]);
    // 20'yi aşınca en eski kayıt otomatik düşer.
    db.execute(
        'DELETE FROM history WHERE server_id=? AND section=? AND ext_id NOT IN '
        '(SELECT ext_id FROM history WHERE server_id=? AND section=? ORDER BY watched_ts DESC LIMIT ?)',
        [i.serverId, i.section.name, i.serverId, i.section.name, historyLimit]);
    db.execute('UPDATE items SET play_count=play_count+1 WHERE id=?', [i.id]); // Trendler için
  }

  /// Favoriler/Son izlenenler listesinden seçilenleri sil.
  void removeFromList(ListKind kind, Iterable<MediaItem> items) {
    final t = kind == ListKind.favorites ? 'favorites' : 'history';
    final st = db.prepare('DELETE FROM $t WHERE server_id=? AND section=? AND ext_id=?');
    db.execute('BEGIN');
    for (final i in items) {
      st.execute([i.serverId, i.section.name, i.extId]);
    }
    db.execute('COMMIT');
    st.dispose();
  }

  /// "Tümünü temizle".
  void clearList(ListSpec s) => db.execute(
      'DELETE FROM ${s.kind == ListKind.favorites ? 'favorites' : 'history'} WHERE server_id=? AND section=?',
      [s.serverId, s.section.name]);

  // ───────────────────────── Kaldığın yerden devam ─────────────────────────

  void saveProgress(String key, int posMs, int durMs) => db.execute(
      'INSERT OR REPLACE INTO progress(key,position_ms,duration_ms,updated) VALUES(?,?,?,?)',
      [key, posMs, durMs, _now]);

  void clearProgress(String key) => db.execute('DELETE FROM progress WHERE key=?', [key]);

  ({int pos, int dur})? progress(String key) {
    final r = db.select('SELECT position_ms,duration_ms FROM progress WHERE key=?', [key]);
    if (r.isEmpty) return null;
    return (pos: r.first['position_ms'] as int, dur: r.first['duration_ms'] as int);
  }

  // ───────────────────────── Arama ─────────────────────────

  static String _like(String q) =>
      '%${fold(q).replaceAll('\\', '\\\\').replaceAll('%', '\\%').replaceAll('_', '\\_')}%';

  /// Yazdıkça filtreleyen arama. (Çok büyük listelerde FTS5'e geçilebilir.)
  List<MediaItem> search(int serverId, String q, {Section? section, int limit = 40}) => db
      .select(
          'SELECT i.* FROM items i JOIN v_categories c ON c.id=i.category_id AND c.hidden=0 '
          "WHERE i.server_id=? AND i.name_norm LIKE ? ESCAPE '\\' "
          '${section == null ? '' : 'AND i.section=?'} LIMIT ?',
          [serverId, _like(q), if (section != null) section.name, limit])
      .map(MediaItem.fromRow)
      .toList();

  List<({EpgProgram program, MediaItem channel})> epgSearch(int serverId, String q, {int limit = 30}) =>
      db
          .select(
              'SELECT e.start_ts, e.end_ts, e.title, e.descr, i.* FROM epg e '
              'JOIN items i ON i.server_id=e.server_id AND i.epg_id=e.channel AND i.section=\'live\' '
              "WHERE e.server_id=? AND e.title_norm LIKE ? ESCAPE '\\' AND e.end_ts>? "
              'ORDER BY e.start_ts LIMIT ?',
              [serverId, _like(q), _now ~/ 1000, limit])
          .map((r) => (program: EpgProgram.fromRow(r), channel: MediaItem.fromRow(r)))
          .toList();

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

  // ───────────────────────── Yedekleme için ham erişim ─────────────────────────

  List<Map<String, Object?>> allFavorites() =>
      [for (final r in db.select('SELECT server_id,section,ext_id,added_ts FROM favorites')) Map.of(r)];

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
