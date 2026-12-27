import '../../core/models.dart';
import '../../data/content_repository.dart';

/// Sunucu profilleri + favoriler + kategori sıralama/gizleme/kilit → tek JSON.
/// UYARI: Sunucu şifreleri dosyada düz metin olarak bulunur; dosyayı paylaşmayın.
class BackupService {
  static Map<String, Object?> export(ContentRepo r) => {
        'version': 2,
        'activeProfileId': r.activeProfileId,
        'profiles': [for (final p in r.profiles()) p.toJson()],
        'servers': [for (final s in r.servers().where((s) => s.id > 0)) s.toJson()],
        'favorites': r.allFavorites(),
        'categoryPrefs': r.allPrefs(),
        'watchedEpisodes': r.allWatchedEpisodes(),
      };

  /// Geri yükleme. Eski sunucu id'leri yeni id'lere eşlenir; aynı sunucu varsa tekrar eklenmez.
  /// Döndürür: eklenen sunucu sayısı. (İçerik listesi yeniden eşitlenince tercihler uygulanır.)
  static int import(ContentRepo r, Map<String, dynamic> j) {
    final idMap = <int, int>{0: 0};
    final profileMap = <int, int>{1: 1};
    var added = 0;
    final existing = r.servers().where((s) => s.id > 0).toList();
    final existingProfiles = r.profiles();

    for (final raw in (j['profiles'] as List? ?? const [])) {
      final m = raw as Map<String, dynamic>;
      final oldId = (m['id'] as int?) ?? 1;
      final name = (m['name'] as String?)?.trim() ?? '';
      if (name.isEmpty) continue;
      final role = ProfileRole.parse(m['role'] as String?);
      if (oldId == 1 || role == ProfileRole.primary) {
        profileMap[oldId] = 1;
        continue;
      }
      final match = existingProfiles.where(
        (p) => p.name.toLowerCase() == name.toLowerCase() && p.role == role,
      );
      if (match.isNotEmpty) {
        profileMap[oldId] = match.first.id;
        continue;
      }
      if (existingProfiles.length >= ContentRepo.maxProfiles) continue;
      final created = r.saveProfile(UserProfile(
        id: 0,
        name: name,
        role: role,
        themeIndex: (m['themeIndex'] as int?) ?? 0,
        kidsRestricted: (m['kidsRestricted'] as bool?) ?? (role == ProfileRole.kids),
      ));
      existingProfiles.add(created);
      profileMap[oldId] = created.id;
    }

    for (final raw in (j['servers'] as List? ?? const [])) {
      final m = raw as Map<String, dynamic>;
      final type = SourceType.values.byName(m['type'] as String);
      final dup = existing.where((e) =>
          e.type == type && e.url == m['url'] && e.username == m['username']);
      if (dup.isNotEmpty) {
        idMap[m['id'] as int] = dup.first.id;
        continue;
      }
      if (existing.length >= ContentRepo.maxServers) continue;
      // M3U dosya kaynakları yedekte yoktur (yerel yol); URL/Xtream kaynakları taşınır.
      if (type == SourceType.m3uFile) continue;
      final saved = r.saveServer(Server(
        id: 0,
        name: m['name'] as String,
        type: type,
        url: m['url'] as String?,
        username: m['username'] as String?,
        password: m['password'] as String?,
        epgUrl: m['epgUrl'] as String?,
      ));
      existing.add(saved);
      idMap[m['id'] as int] = saved.id;
      added++;
    }

    r.db.execute('BEGIN');
    try {
      for (final raw in (j['favorites'] as List? ?? const [])) {
        final f = raw as Map<String, dynamic>;
        final sid = idMap[f['server_id'] as int];
        if (sid == null) continue;
        final pid = profileMap[(f['profile_id'] as int?) ?? 1] ?? 1;
        r.db.execute(
            'INSERT OR IGNORE INTO favorites(profile_id,server_id,section,ext_id,added_ts) VALUES(?,?,?,?,?)',
            [pid, sid, f['section'], f['ext_id'], f['added_ts']]);
      }
      for (final raw in (j['categoryPrefs'] as List? ?? const [])) {
        final p = raw as Map<String, dynamic>;
        final sid = idMap[p['server_id'] as int];
        if (sid == null) continue;
        r.db.execute(
            'INSERT OR REPLACE INTO category_prefs(server_id,section,ext_id,sort_order,hidden,locked) '
            'VALUES(?,?,?,?,?,?)',
            [sid, p['section'], p['ext_id'], p['sort_order'], p['hidden'], p['locked']]);
      }
      for (final raw in (j['watchedEpisodes'] as List? ?? const [])) {
        final watched = raw as Map<String, dynamic>;
        final sid = idMap[watched['server_id'] as int];
        if (sid == null) continue;
        final pid = profileMap[(watched['profile_id'] as int?) ?? 1] ?? 1;
        r.db.execute(
          'INSERT OR REPLACE INTO watched_episodes(profile_id,server_id,series_key,episode_id,watched_ts) '
          'VALUES(?,?,?,?,?)',
          [pid, sid, watched['series_key'], watched['episode_id'], watched['watched_ts']],
        );
      }
      r.db.execute('COMMIT');
    } catch (_) {
      r.db.execute('ROLLBACK');
      rethrow;
    }
    return added;
  }
}
