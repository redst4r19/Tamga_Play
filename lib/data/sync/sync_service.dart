import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

import '../../core/db/app_database.dart';
import '../../core/models.dart';
import '../../core/util/text.dart';
import '../api/xtream_client.dart';
import '../catalog_writer.dart';
import '../net.dart';
import '../parsers/m3u_parser.dart';

class SyncResult {
  const SyncResult(this.counts, this.errors);
  final Map<Section, int> counts;
  final List<String> errors;
  bool get ok => errors.isEmpty;
}

class _Args {
  const _Args(this.dbPath, this.server, this.lowMemory);
  final String dbPath;
  final Server server;
  final bool lowMemory;
}

/// Ağır işler (indirme + ayrıştırma + SQLite yazımı) ayrı isolate'ta yapılır;
/// arayüz iş parçacığı hiç bloklanmaz.
class SyncService {
  static Future<SyncResult> syncServer(Server s, String dbPath, {bool lowMemory = false}) =>
      Isolate.run(() => _syncWorker(_Args(dbPath, s, lowMemory)));

  /// XMLTV yayın rehberini indirir; yalnız bu sunucudaki kanallar ve
  /// [-2 saat, +36 saat] aralığı saklanır (depolama sınırlı kalır).
  static Future<int> syncEpg(Server s, String dbPath) =>
      Isolate.run(() => _epgWorker(_Args(dbPath, s, false)));
}

Future<SyncResult> _syncWorker(_Args a) async {
  final db = AppDb.openAt(a.dbPath);
  final w = CatalogWriter(db, a.server.id);
  final errors = <String>[];
  final okSections = <Section>[];
  try {
    if (a.server.type == SourceType.xtream) {
      final x = XtreamClient.of(a.server);
      for (final sec in [Section.live, Section.movie, Section.series]) {
        try {
          await _xtreamSection(x, w, sec, a.lowMemory);
          okSections.add(sec);
        } catch (e) {
          errors.add('${sec.label}: $e');
        }
      }
    } else {
      try {
        final epg = await _m3u(a.server, w);
        okSections.addAll([Section.live, Section.movie, Section.series]);
        if (epg != null) {
          db.execute("UPDATE servers SET epg_url=COALESCE(NULLIF(epg_url,''),?) WHERE id=?",
              [epg, a.server.id]);
        }
      } catch (e) {
        errors.add('$e');
      }
    }
    w.purgeStale(okSections); // hata veren bölümde eski veri korunur
    db.execute('UPDATE servers SET last_sync=? WHERE id=?', [w.stamp ~/ 1000, a.server.id]);
    return SyncResult(Map.of(w.counts), errors);
  } finally {
    w.dispose();
    db.dispose();
  }
}

Future<String?> _m3u(Server s, CatalogWriter w) async {
  final parser = M3uParser();
  final added = w.stamp ~/ 1000;
  final catByNorm = <String, int>{};
  await for (final e in parser.parse(utf8Lines(openM3uBytes(s)))) {
    final sec = M3uParser.classify(e);
    final trimmed = e.group.trim();
    final group = trimmed.isEmpty ? 'Diğer' : trimmed;
    final normKey = '${sec.name}|${fold(group)}';
    final cat = catByNorm[normKey] ??=
        w.category(sec, group, group, icon: e.groupLogo);
    w.item(sec, cat, fnv1a(e.url), e.name,
        logo: e.logo, url: e.url, epgId: e.tvgId, added: added,
        httpHeaders: e.httpHeaders);
  }
  return parser.epgUrl;
}

Future<void> _xtreamSection(XtreamClient x, CatalogWriter w, Section sec, bool low) async {
  final cats = await x.categories(sec);
  final ids = <String, int>{};
  final byNormName = <String, int>{};
  for (var i = 0; i < cats.length; i++) {
    final trimmed = cats[i].name.trim();
    final name = trimmed.isEmpty ? 'Diğer' : trimmed;
    final norm = fold(name);
    final existing = byNormName[norm];
    if (existing != null) {
      ids[cats[i].id] = existing;
    } else {
      final dbId = w.category(sec, cats[i].id, name, index: i);
      byNormName[norm] = dbId;
      ids[cats[i].id] = dbId;
    }
  }
  final regular = ids.keys.toList();

  void ingest(List<dynamic> list) {
    for (final m in list) {
      if (m is! Map) continue;
      final cat = ids['${m['category_id']}'] ??
          (ids['__other'] ??= w.category(sec, '__other', 'Diğer', index: 9999));
      final name = str(m['name']) ?? '?';
      switch (sec) {
        case Section.live:
          w.item(sec, cat, '${m['stream_id']}', name,
              logo: str(m['stream_icon']),
              epgId: str(m['epg_channel_id']),
              added: toInt(m['added']));
        case Section.movie:
          w.item(sec, cat, '${m['stream_id']}', name,
              logo: str(m['stream_icon']),
              ext: str(m['container_extension']),
              added: toInt(m['added']),
              rating: toDouble(m['rating']));
        case Section.series:
          w.item(sec, cat, '${m['series_id']}', name,
              logo: str(m['cover']),
              added: toInt(m['last_modified']),
              rating: toDouble(m['rating']));
        case Section.local:
          break;
      }
    }
  }

  if (low) {
    for (final id in regular) {
      ingest(await x.streams(sec, categoryId: id));
    }
  } else {
    ingest(await x.streams(sec));
  }
}

// ─────────────────────────── EPG (XMLTV) ───────────────────────────

Future<int> _epgWorker(_Args a) async {
  final s = a.server;
  final db = AppDb.openAt(a.dbPath);
  try {
    var url = s.epgUrl;
    if ((url == null || url.isEmpty) && s.type == SourceType.xtream) {
      url = XtreamClient.of(s).xmltvUrl;
    }
    if (url == null || url.isEmpty) {
      throw Exception('Bu kaynak için EPG adresi yok. M3U başlığında url-tvg olmalı '
          'ya da sunucu ayarlarına EPG adresi eklenmeli.');
    }

    final wanted = <String>{
      for (final r in db.select(
          "SELECT DISTINCT epg_id FROM items WHERE server_id=? AND section='live' "
          "AND epg_id IS NOT NULL AND epg_id<>''",
          [s.id]))
        r['epg_id'] as String
    };
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final from = nowSec - 2 * 3600, to = nowSec + 36 * 3600;

    var bytes = openUrlBytes(url);
    if (url.toLowerCase().contains('.gz')) bytes = bytes.transform(gzip.decoder);

    final ins = db.prepare('INSERT INTO epg(server_id,channel,start_ts,end_ts,title,title_norm,descr) '
        'VALUES(?,?,?,?,?,?,?)');
    var n = 0;
    db.execute('BEGIN');
    try {
      db.execute('DELETE FROM epg WHERE server_id=?', [s.id]);
      final nodes = utf8Text(bytes)
          .toXmlEvents()
          .normalizeEvents()
          .selectSubtreeEvents((e) => e.name == 'programme')
          .toXmlNodes()
          .flatten();
      await for (final node in nodes) {
        if (node is! XmlElement) continue;
        final ch = node.getAttribute('channel')?.toLowerCase();
        if (ch == null || !wanted.contains(ch)) continue;
        final start = _xmltvTs(node.getAttribute('start'));
        final end = _xmltvTs(node.getAttribute('stop'));
        if (start == null || end == null || end < from || start > to) continue;
        final title = node.getElement('title')?.innerText.trim() ?? '';
        if (title.isEmpty) continue;
        ins.execute([s.id, ch, start, end, title, fold(title), node.getElement('desc')?.innerText.trim()]);
        n++;
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    } finally {
      ins.dispose();
    }
    return n;
  } finally {
    db.dispose();
  }
}

/// "20241208190000 +0300" → epoch saniye (UTC)
int? _xmltvTs(String? s) {
  if (s == null || s.length < 14) return null;
  try {
    var t = DateTime.utc(
      int.parse(s.substring(0, 4)), int.parse(s.substring(4, 6)), int.parse(s.substring(6, 8)),
      int.parse(s.substring(8, 10)), int.parse(s.substring(10, 12)), int.parse(s.substring(12, 14)),
    ).millisecondsSinceEpoch ~/ 1000;
    final m = RegExp(r'([+-])(\d{2})(\d{2})').firstMatch(s.substring(14));
    if (m != null) {
      final off = (int.parse(m[2]!) * 60 + int.parse(m[3]!)) * 60;
      t -= m[1] == '-' ? -off : off;
    }
    return t;
  } catch (_) {
    return null;
  }
}
