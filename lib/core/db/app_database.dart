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
          CREATE TABLE IF NOT EXISTS watched_episodes(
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
    if (v < 5) {
      db.execute('BEGIN');
      try {
        _migrateToV5(db);
        db.execute('PRAGMA user_version=5');
        db.execute('COMMIT');
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
    }
    if (v < 6) {
      db.execute('BEGIN');
      try {
        if (_tableExists(db, 'items') &&
            _hasColumn(db, 'items', 'server_id') &&
            _hasColumn(db, 'items', 'play_count')) {
          db.execute(
            'CREATE INDEX IF NOT EXISTS ix_items_discover '
            'ON items(server_id, section, play_count DESC, rating DESC, added_ts DESC)',
          );
        }
        if (_tableExists(db, 'items') &&
            _hasColumn(db, 'items', 'server_id') &&
            _hasColumn(db, 'items', 'series_key')) {
          db.execute(
            'CREATE INDEX IF NOT EXISTS ix_items_series_key '
            'ON items(server_id, section, series_key, id)',
          );
        }
        db.execute('PRAGMA user_version=6');
        db.execute('COMMIT');
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
    }
    if (v < 7) {
      db.execute('BEGIN');
      try {
        db.execute('''
          CREATE TABLE IF NOT EXISTS dvr_recordings(
            id TEXT PRIMARY KEY,
            channel_name TEXT NOT NULL,
            stream_url TEXT NOT NULL,
            file_uri TEXT NOT NULL,
            started_ts INTEGER NOT NULL,
            ended_ts INTEGER NOT NULL DEFAULT 0,
            planned_minutes INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'recording',
            bytes_written INTEGER NOT NULL DEFAULT 0
          )
        ''');
        db.execute('''
          CREATE TABLE IF NOT EXISTS dvr_schedules(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            channel_name TEXT NOT NULL,
            stream_url TEXT NOT NULL,
            headers_json TEXT,
            start_ts INTEGER NOT NULL,
            duration_minutes INTEGER NOT NULL,
            wake_screen INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'scheduled'
          )
        ''');
        db.execute('PRAGMA user_version=7');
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

  static bool _tableExists(Database db, String table) => db
      .select("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", [table])
      .isNotEmpty;

  static bool _hasColumn(Database db, String table, String column) => db
      .select('PRAGMA table_info($table)')
      .any((row) => row['name'] == column);

  static void _migrateToV5(Database db) {
    db.execute('CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT)');
    final themeRows = db.select("SELECT value FROM settings WHERE key='theme_index'");
    final primaryTheme = themeRows.isEmpty
        ? 0
        : (int.tryParse(themeRows.first['value'] as String? ?? '0') ?? 0);

    db.execute('''
      CREATE TABLE IF NOT EXISTS profiles(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        role TEXT NOT NULL DEFAULT 'primary',
        theme_index INTEGER NOT NULL DEFAULT 0,
        kids_restricted INTEGER NOT NULL DEFAULT 0,
        created_ts INTEGER NOT NULL DEFAULT 0
      )
    ''');
    final profileCount = db.select('SELECT COUNT(*) FROM profiles').first.columnAt(0) as int;
    if (profileCount == 0) {
      final now = DateTime.now().millisecondsSinceEpoch;
      db.execute(
        "INSERT INTO profiles(id,name,role,theme_index,kids_restricted,created_ts) VALUES(1,'Ana Profil','primary',?,0,?)",
        [primaryTheme, now],
      );
      db.execute(
        "INSERT INTO profiles(id,name,role,theme_index,kids_restricted,created_ts) VALUES(2,'Çocuk Profili','kids',2,1,?)",
        [now],
      );
      db.execute(
        "INSERT INTO profiles(id,name,role,theme_index,kids_restricted,created_ts) VALUES(3,'Misafir','guest',0,0,?)",
        [now],
      );
    }

    if (_tableExists(db, 'favorites')) {
      if (!_hasColumn(db, 'favorites', 'profile_id')) {
        db.execute('''
          CREATE TABLE favorites_v5(
            profile_id INTEGER NOT NULL DEFAULT 1,
            server_id INTEGER NOT NULL,
            section TEXT NOT NULL,
            ext_id TEXT NOT NULL,
            added_ts INTEGER NOT NULL,
            PRIMARY KEY(profile_id, server_id, section, ext_id)
          )
        ''');
        db.execute(
          'INSERT OR IGNORE INTO favorites_v5(profile_id,server_id,section,ext_id,added_ts) '
          'SELECT 1, server_id, section, ext_id, added_ts FROM favorites',
        );
        db.execute('DROP TABLE favorites');
        db.execute('ALTER TABLE favorites_v5 RENAME TO favorites');
      }
    } else {
      db.execute('''
        CREATE TABLE favorites(
          profile_id INTEGER NOT NULL DEFAULT 1,
          server_id INTEGER NOT NULL,
          section TEXT NOT NULL,
          ext_id TEXT NOT NULL,
          added_ts INTEGER NOT NULL,
          PRIMARY KEY(profile_id, server_id, section, ext_id)
        )
      ''');
    }

    if (_tableExists(db, 'history')) {
      if (!_hasColumn(db, 'history', 'profile_id')) {
        db.execute('''
          CREATE TABLE history_v5(
            profile_id INTEGER NOT NULL DEFAULT 1,
            server_id INTEGER NOT NULL,
            section TEXT NOT NULL,
            ext_id TEXT NOT NULL,
            watched_ts INTEGER NOT NULL,
            ep_title TEXT,
            PRIMARY KEY(profile_id, server_id, section, ext_id)
          )
        ''');
        db.execute(
          'INSERT OR IGNORE INTO history_v5(profile_id,server_id,section,ext_id,watched_ts,ep_title) '
          'SELECT 1, server_id, section, ext_id, watched_ts, ep_title FROM history',
        );
        db.execute('DROP TABLE history');
        db.execute('ALTER TABLE history_v5 RENAME TO history');
      }
    } else {
      db.execute('''
        CREATE TABLE history(
          profile_id INTEGER NOT NULL DEFAULT 1,
          server_id INTEGER NOT NULL,
          section TEXT NOT NULL,
          ext_id TEXT NOT NULL,
          watched_ts INTEGER NOT NULL,
          ep_title TEXT,
          PRIMARY KEY(profile_id, server_id, section, ext_id)
        )
      ''');
    }

    if (_tableExists(db, 'progress')) {
      if (!_hasColumn(db, 'progress', 'profile_id')) {
        db.execute('''
          CREATE TABLE progress_v5(
            profile_id INTEGER NOT NULL DEFAULT 1,
            key TEXT NOT NULL,
            position_ms INTEGER NOT NULL,
            duration_ms INTEGER NOT NULL,
            updated INTEGER NOT NULL,
            PRIMARY KEY(profile_id, key)
          )
        ''');
        db.execute(
          'INSERT OR IGNORE INTO progress_v5(profile_id,key,position_ms,duration_ms,updated) '
          'SELECT 1, key, position_ms, duration_ms, updated FROM progress',
        );
        db.execute('DROP TABLE progress');
        db.execute('ALTER TABLE progress_v5 RENAME TO progress');
      }
    } else {
      db.execute('''
        CREATE TABLE progress(
          profile_id INTEGER NOT NULL DEFAULT 1,
          key TEXT NOT NULL,
          position_ms INTEGER NOT NULL,
          duration_ms INTEGER NOT NULL,
          updated INTEGER NOT NULL,
          PRIMARY KEY(profile_id, key)
        )
      ''');
    }

    if (_tableExists(db, 'watched_episodes')) {
      if (!_hasColumn(db, 'watched_episodes', 'profile_id')) {
        db.execute('''
          CREATE TABLE watched_episodes_v5(
            profile_id INTEGER NOT NULL DEFAULT 1,
            server_id INTEGER NOT NULL,
            series_key TEXT NOT NULL,
            episode_id TEXT NOT NULL,
            watched_ts INTEGER NOT NULL,
            PRIMARY KEY(profile_id, server_id, series_key, episode_id)
          )
        ''');
        db.execute(
          'INSERT OR IGNORE INTO watched_episodes_v5(profile_id,server_id,series_key,episode_id,watched_ts) '
          'SELECT 1, server_id, series_key, episode_id, watched_ts FROM watched_episodes',
        );
        db.execute('DROP TABLE watched_episodes');
        db.execute('ALTER TABLE watched_episodes_v5 RENAME TO watched_episodes');
      }
    } else {
      db.execute('''
        CREATE TABLE watched_episodes(
          profile_id INTEGER NOT NULL DEFAULT 1,
          server_id INTEGER NOT NULL,
          series_key TEXT NOT NULL,
          episode_id TEXT NOT NULL,
          watched_ts INTEGER NOT NULL,
          PRIMARY KEY(profile_id, server_id, series_key, episode_id)
        )
      ''');
    }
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
