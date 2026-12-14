import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import '../util/series.dart';

/// Yerel önbellek + kullanıcı verisi (tek SQLite dosyası).
///
/// Ana isolate arayüz sorgularını (indeksli, LIMIT'li → ms düzeyinde) çalıştırır;
/// 50.000+ satırlık içe aktarma ise ayrı bir isolate'ta AYNI dosyayı WAL kipinde
/// açarak yapılır, böylece arayüz donmaz.
class AppDb {
  AppDb._(this.db, this.path);
  final Database db;
  final String path;

  static Future<AppDb> open() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    final path = p.join(dir.path, 'iptv.db');
    return AppDb._(openAt(path), path);
  }

  /// Isolate'lar da kullanabilsin diye statik.
  static Database openAt(String path) {
    final db = sqlite3.open(path);
    db.execute('PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; '
        'PRAGMA busy_timeout=5000; PRAGMA temp_store=MEMORY;');
    _migrate(db);
    return db;
  }

  static void _migrate(Database db) {
    final v = db.select('PRAGMA user_version').first.columnAt(0) as int;
    if (v < 1) {
      db.execute('BEGIN');
      db.execute(_schemaV1);
      db.execute('PRAGMA user_version=1');
      db.execute('COMMIT');
    }
    if (v < 2) {
      db.execute('ALTER TABLE items ADD COLUMN series_key TEXT');
      db.execute('ALTER TABLE items ADD COLUMN season_no INTEGER');
      db.execute('ALTER TABLE items ADD COLUMN episode_no INTEGER');
      db.execute('CREATE INDEX ix_series_group ON items(server_id,section,category_id,series_key)');
      db.execute('PRAGMA user_version=2');
    }
    if (v < 3) {
      db.execute('BEGIN');
      try {
        db.execute('ALTER TABLE items ADD COLUMN headers_json TEXT');
        db.execute('PRAGMA user_version=3');
        db.execute('COMMIT');
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
    }
    if (v < 4) {
      db.execute('BEGIN');
      try {
        db.execute('''
          CREATE TABLE watched_episodes(
            server_id INTEGER NOT NULL,
            series_key TEXT NOT NULL,
            episode_id TEXT NOT NULL,
            watched_ts INTEGER NOT NULL,
            PRIMARY KEY(server_id,series_key,episode_id)
          )
        ''');
        db.execute('PRAGMA user_version=4');
        db.execute('COMMIT');
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
    }
    final rows = db.select("SELECT id,name FROM items WHERE section='series' AND series_key IS NULL AND stream_url IS NOT NULL");
    final stmt = db.prepare('UPDATE items SET series_key=?,season_no=?,episode_no=? WHERE id=?');
    try {
      for (final row in rows) {
        final info = parseSeriesIdentity(row['name'] as String);
        if (info != null) stmt.execute([info.key, info.season, info.episode, row['id']]);
      }
    } finally { stmt.dispose(); }
  }
}

// Kullanıcı tercihleri (sıralama/gizleme/kilit) `category_prefs` tablosunda,
// içerik tablolarından AYRI tutulur: sunucu yenilense/silinse bile kaybolmaz,
// yedekten geri yüklenebilir.
const _schemaV1 = '''
CREATE TABLE servers(
  id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL,
  url TEXT, username TEXT, password TEXT, file_path TEXT, epg_url TEXT,
  last_sync INTEGER NOT NULL DEFAULT 0);

CREATE TABLE categories(
  id INTEGER PRIMARY KEY AUTOINCREMENT, server_id INTEGER NOT NULL, section TEXT NOT NULL,
  ext_id TEXT NOT NULL, name TEXT NOT NULL, icon_url TEXT,
  is_tr INTEGER NOT NULL DEFAULT 0, src_index INTEGER NOT NULL DEFAULT 0,
  UNIQUE(server_id, section, ext_id));

CREATE TABLE category_prefs(
  server_id INTEGER NOT NULL, section TEXT NOT NULL, ext_id TEXT NOT NULL,
  sort_order INTEGER, hidden INTEGER NOT NULL DEFAULT 0, locked INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(server_id, section, ext_id));

CREATE VIEW v_categories AS
  SELECT c.id, c.server_id, c.section, c.ext_id, c.name, c.icon_url, c.is_tr, c.src_index,
         p.sort_order AS sort_order, COALESCE(p.hidden,0) AS hidden, COALESCE(p.locked,0) AS locked
  FROM categories c LEFT JOIN category_prefs p
    ON p.server_id=c.server_id AND p.section=c.section AND p.ext_id=c.ext_id;

CREATE TABLE items(
  id INTEGER PRIMARY KEY AUTOINCREMENT, server_id INTEGER NOT NULL, section TEXT NOT NULL,
  ext_id TEXT NOT NULL, category_id INTEGER NOT NULL, name TEXT NOT NULL, name_norm TEXT NOT NULL,
  logo TEXT, stream_url TEXT, epg_id TEXT, ext TEXT,
  added_ts INTEGER NOT NULL DEFAULT 0, rating REAL NOT NULL DEFAULT 0,
  play_count INTEGER NOT NULL DEFAULT 0, last_seen INTEGER NOT NULL DEFAULT 0,
  UNIQUE(server_id, section, ext_id));
CREATE INDEX ix_items_cat ON items(category_id, id);
CREATE INDEX ix_items_added ON items(server_id, section, added_ts DESC);
CREATE INDEX ix_items_epg ON items(server_id, epg_id);

-- Favori / geçmiş, item_id yerine (sunucu, bölüm, ext_id) ile anahtarlanır:
-- liste yeniden eşitlenip satırlar silinse bile kullanıcı verisi korunur.
CREATE TABLE favorites(
  server_id INTEGER NOT NULL, section TEXT NOT NULL, ext_id TEXT NOT NULL,
  added_ts INTEGER NOT NULL, PRIMARY KEY(server_id, section, ext_id));
CREATE TABLE history(
  server_id INTEGER NOT NULL, section TEXT NOT NULL, ext_id TEXT NOT NULL,
  watched_ts INTEGER NOT NULL, ep_title TEXT, PRIMARY KEY(server_id, section, ext_id));
CREATE TABLE progress(
  key TEXT PRIMARY KEY, position_ms INTEGER NOT NULL, duration_ms INTEGER NOT NULL,
  updated INTEGER NOT NULL);

CREATE TABLE epg(
  server_id INTEGER NOT NULL, channel TEXT NOT NULL, start_ts INTEGER NOT NULL,
  end_ts INTEGER NOT NULL, title TEXT NOT NULL, title_norm TEXT NOT NULL, descr TEXT);
CREATE INDEX ix_epg ON epg(server_id, channel, start_ts);

CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT);
''';
