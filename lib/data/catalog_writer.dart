import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../core/models.dart';
import '../core/util/text.dart';
import '../core/util/series.dart';

/// Kategori/içerik yazıcısı. M3U, Xtream, yerel medya ve yerleşik sağlayıcı
/// aynı yazıcıyı kullanır. 5.000 satırlık işlemlerle (transaction) toplu yazar.
///
/// Upsert kullanıldığı için favoriler, geçmiş, play_count ve kategori tercihleri
/// (sıra/gizleme/kilit) yeniden eşitlemede KORUNUR.
class CatalogWriter {
  CatalogWriter(this.db, this.serverId)
      : stamp = DateTime.now().millisecondsSinceEpoch {
    _cat = db.prepare(
        'INSERT INTO categories(server_id,section,ext_id,name,icon_url,is_tr,src_index) '
        'VALUES(?,?,?,?,?,?,?) '
        'ON CONFLICT(server_id,section,ext_id) DO UPDATE SET '
        'name=excluded.name, icon_url=COALESCE(excluded.icon_url,icon_url), '
        'is_tr=excluded.is_tr, src_index=excluded.src_index RETURNING id');
    _item = db.prepare(
        'INSERT INTO items(server_id,section,ext_id,category_id,name,name_norm,logo,'
        'stream_url,epg_id,ext,added_ts,rating,last_seen,series_key,season_no,episode_no,headers_json) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) '
        'ON CONFLICT(server_id,section,ext_id) DO UPDATE SET '
        'category_id=excluded.category_id, name=excluded.name, name_norm=excluded.name_norm, '
        'logo=excluded.logo, stream_url=excluded.stream_url, epg_id=excluded.epg_id, '
        'ext=excluded.ext, rating=excluded.rating, last_seen=excluded.last_seen, '
          'series_key=excluded.series_key,season_no=excluded.season_no,episode_no=excluded.episode_no, '
        'headers_json=excluded.headers_json, '
        // "Son eklenenler" için ilk görülme/eklenme zamanı korunur.
        'added_ts=CASE WHEN items.added_ts=0 THEN excluded.added_ts ELSE items.added_ts END');
  }

  final Database db;
  final int serverId;
  final int stamp; // bu eşitlemenin ms damgası (eskimiş satırları ayıklamak için)
  late final PreparedStatement _cat, _item;
  final _catIds = <String, int>{};
  final counts = <Section, int>{};
  int _pending = 0;

  int category(Section s, String extId, String name, {String? icon, int? index}) {
    final key = '${s.name}|$extId';
    return _catIds[key] ??= _cat.select([
      serverId,
      s.name,
      extId,
      name,
      icon,
      looksTurkish(name) ? 1 : 0, // TR kategorisi otomatik algılanır
      index ?? _catIds.length,
    ]).first['id'] as int;
  }

  void item(
    Section s,
    int categoryId,
    String extId,
    String name, {
    String? logo,
    String? url,
    String? epgId,
    String? ext,
    int added = 0,
    double rating = 0,
    Map<String, String> httpHeaders = const {},
  }) {
    if (_pending == 0) db.execute('BEGIN');

    final series = s == Section.series && url != null ? parseSeriesIdentity(name) : null;

    _item.execute([
      serverId,
      s.name,
      extId,
      categoryId,
      name,
      fold(name),
      logo,
      url,
      epgId?.toLowerCase(),
      ext,
      added,
      rating,
      stamp,
      series?.key,
      series?.season,
      series?.episode,
        httpHeaders.isEmpty ? null : jsonEncode(httpHeaders),
    ]);
    counts[s] = (counts[s] ?? 0) + 1;
    if (++_pending >= 5000) commit();
  }

  void commit() {
    if (_pending > 0) {
      db.execute('COMMIT');
      _pending = 0;
    }
  }

  /// Sunucudan kalkmış içerik ve boş kalmış kategorileri siler.
  /// YALNIZCA bölüm başarıyla eşitlendiyse çağrılır.
  void purgeStale(Iterable<Section> sections) {
    commit();
    for (final s in sections) {
      db.execute('DELETE FROM items WHERE server_id=? AND section=? AND last_seen<>?',
          [serverId, s.name, stamp]);
      db.execute(
          'DELETE FROM categories WHERE server_id=? AND section=? AND id NOT IN '
          '(SELECT category_id FROM items WHERE server_id=? AND section=?)',
          [serverId, s.name, serverId, s.name]);
    }
  }

  void dispose() {
    commit();
    _cat.dispose();
    _item.dispose();
  }
}
