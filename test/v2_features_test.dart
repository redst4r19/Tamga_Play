import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iptv_player/core/app_updater.dart';
import 'package:iptv_player/core/cloud_sync.dart';
import 'package:iptv_player/core/db/app_database.dart';
import 'package:iptv_player/core/dvr_service.dart';
import 'package:iptv_player/core/feature_registry.dart';
import 'package:iptv_player/core/models.dart';
import 'package:iptv_player/core/settings.dart';
import 'package:iptv_player/core/tamga_themes.dart';
import 'package:iptv_player/core/tamga_ui_tokens.dart';
import 'package:iptv_player/core/util/back_key_latch.dart';
import 'package:iptv_player/core/util/controls_hide_timer.dart';
import 'package:iptv_player/core/util/playback_seek.dart';
import 'package:iptv_player/data/api/xtream_client.dart';
import 'package:iptv_player/data/catalog_writer.dart';
import 'package:iptv_player/data/content_repository.dart';
import 'package:iptv_player/features/common/cinema.dart';
import 'package:iptv_player/features/common/widgets.dart';
import 'package:iptv_player/features/discover/discover_page.dart';
import 'package:iptv_player/features/browse/browse_page.dart';
import 'package:iptv_player/features/home/home_page.dart';
import 'package:iptv_player/features/player/player_service.dart';
import 'package:iptv_player/features/player/remote_timeline.dart';
import 'package:iptv_player/features/search/search_page.dart';
import 'package:iptv_player/features/settings/backup_service.dart';
import 'package:iptv_player/features/settings/theme_selector_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iptv_player/core/providers.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;

void main() {
  test('v4 to v5 migration preserves existing user data under Ana Profil', () {
    final dir = Directory.systemTemp.createTempSync('tamga-v4-migration-');
    final path = '${dir.path}/v4.db';
    final oldDb = sqlite3.open(path);
    oldDb.execute('''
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
        series_key TEXT, season_no INTEGER, episode_no INTEGER, headers_json TEXT,
        UNIQUE(server_id, section, ext_id));
      CREATE TABLE favorites(
        server_id INTEGER NOT NULL, section TEXT NOT NULL, ext_id TEXT NOT NULL,
        added_ts INTEGER NOT NULL, PRIMARY KEY(server_id, section, ext_id));
      CREATE TABLE history(
        server_id INTEGER NOT NULL, section TEXT NOT NULL, ext_id TEXT NOT NULL,
        watched_ts INTEGER NOT NULL, ep_title TEXT, PRIMARY KEY(server_id, section, ext_id));
      CREATE TABLE progress(
        key TEXT PRIMARY KEY, position_ms INTEGER NOT NULL, duration_ms INTEGER NOT NULL,
        updated INTEGER NOT NULL);
      CREATE TABLE watched_episodes(
        server_id INTEGER NOT NULL, series_key TEXT NOT NULL, episode_id TEXT NOT NULL,
        watched_ts INTEGER NOT NULL, PRIMARY KEY(server_id, series_key, episode_id));
      CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT);

      INSERT INTO settings(key,value) VALUES('theme_index','3');
      INSERT INTO servers(id,name,type,url) VALUES(1,'Test','m3uUrl','https://example.test/list.m3u');
      INSERT INTO favorites(server_id,section,ext_id,added_ts) VALUES(1,'movie','m1',1000);
      INSERT INTO history(server_id,section,ext_id,watched_ts) VALUES(1,'movie','m1',2000);
      INSERT INTO progress(key,position_ms,duration_ms,updated) VALUES('1|movie|m1',120000,3600000,3000);
      INSERT INTO watched_episodes(server_id,series_key,episode_id,watched_ts) VALUES(1,'dizi','e1',4000);
      PRAGMA user_version=4;
    ''');
    oldDb.dispose();

    final upgraded = AppDb.openAt(path);
    try {
      expect(upgraded.select('PRAGMA user_version').single.columnAt(0), 7);
      final repo = ContentRepo(upgraded);
      expect(repo.activeProfileId, 1);
      expect(repo.activeProfile().name, 'Ana Profil');
      expect(repo.activeProfile().themeIndex, 3);
      expect(repo.profiles().length, 3);
      expect(repo.progress('1|movie|m1')?.pos, 120000);
      expect(repo.isEpisodeWatched(1, 'dizi', 'e1'), isTrue);
      expect(repo.allFavorites(profileId: 1).length, 1);
    } finally {
      upgraded.dispose();
      dir.deleteSync(recursive: true);
    }
  });

  test('Tamga Family isolates favorites, progress, themes, and kids restrictions', () {
    final db = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(db);
      final server = repo.saveServer(const Server(
        id: 0,
        name: 'Provider',
        type: SourceType.m3uUrl,
        url: 'https://provider.test/list.m3u',
      ));
      final writer = CatalogWriter(db, server.id);
      final kidsCat = writer.category(Section.movie, 'anim', 'Animasyon');
      final adultCat = writer.category(Section.movie, 'adult', 'Yetişkin +18');
      final lockedCat = writer.category(Section.movie, 'locked', 'Kilitli Filmler');
      writer.item(Section.movie, kidsCat, 'm-kids', 'Çizgi Film',
          url: 'https://provider.test/kids.mp4', added: 100);
      writer.item(Section.movie, adultCat, 'm-adult', 'Gece Filmi',
          url: 'https://provider.test/adult.mp4', added: 200);
      writer.item(Section.movie, lockedCat, 'm-locked', 'Özel Film',
          url: 'https://provider.test/locked.mp4', added: 300);
      writer.dispose();

      final lockedCategory = repo
          .categories(server.id, Section.movie, respectProfile: false)
          .firstWhere((c) => c.id == lockedCat);
      repo.setLocked(lockedCategory, true);

      final kidsItem = repo.page(
        ListSpec(server.id, Section.movie, ListKind.category, kidsCat),
        0,
        10,
      ).single;

      // Primary profile adds favorite and progress.
      expect(repo.toggleFav(kidsItem), isTrue);
      repo.saveProgress(progressKeyFor(kidsItem), 90000, 600000);
      repo.setActiveProfileTheme(4);
      expect(repo.categories(server.id, Section.movie).length, 3);

      // Switch to Kids profile (id=2).
      final kidsProfile = repo.switchProfile(2);
      expect(kidsProfile.kidsRestricted, isTrue);
      expect(repo.isFav(kidsItem), isFalse);
      expect(repo.progress(progressKeyFor(kidsItem)), isNull);
      expect(
        repo.categories(server.id, Section.movie).map((c) => c.name).toList(),
        ['Animasyon'],
      );
      expect(repo.search(server.id, 'film').map((e) => e.extId).toList(), ['m-kids']);

      // Custom profile creation and deletion protection for Ana Profil.
      final custom = repo.saveProfile(const UserProfile(
        id: 0,
        name: 'Salon TV',
        role: ProfileRole.guest,
        themeIndex: 6,
      ));
      expect(custom.id, greaterThan(3));
      expect(() => repo.deleteProfile(1), throwsStateError);
      repo.deleteProfile(custom.id);
      expect(repo.profiles().any((p) => p.id == custom.id), isFalse);

      // Switch back to Ana Profil: theme & favorites preserved.
      final back = repo.switchProfile(1);
      expect(back.themeIndex, 4);
      expect(repo.isFav(kidsItem), isTrue);
      expect(repo.progress(progressKeyFor(kidsItem))?.pos, 90000);
    } finally {
      db.dispose();
    }
  });

  testWidgets('Tamga Discover shows real provider collections and preserves series grouping',
      (tester) async {
    final db = AppDb.openAt(':memory:');
    addTearDown(db.dispose);
    final repo = ContentRepo(db);
    final server = repo.saveServer(const Server(
      id: 0,
      name: 'Demo',
      type: SourceType.m3uUrl,
      url: 'https://demo.test/list.m3u',
    ));
    final writer = CatalogWriter(db, server.id);
    final movieCat = writer.category(Section.movie, 'm', 'TR Filmler');
    final seriesCat = writer.category(Section.series, 's', 'TR Diziler');
    final foreignCat = writer.category(Section.movie, 'de', 'DE Filmler');
    writer.item(Section.movie, movieCat, 'mov-1', 'Karanlık Gece',
        url: 'https://demo.test/m1.mp4', added: 500, rating: 8.4);
    writer.item(Section.movie, movieCat, 'mov-2', 'Yeni Şafak',
        url: 'https://demo.test/m2.mp4', added: 900, rating: 7.5);
    writer.item(Section.movie, foreignCat, 'mov-de', 'Berlin Film',
        url: 'https://demo.test/de.mp4', added: 950, rating: 9.9);
    writer.item(Section.series, seriesCat, 'ep-1', 'Kuzey S01E01',
        url: 'https://demo.test/s1e1.mp4', added: 700, rating: 9.0);
    writer.item(Section.series, seriesCat, 'ep-2', 'Kuzey S01E02',
        url: 'https://demo.test/s1e2.mp4', added: 800, rating: 9.0);
    writer.dispose();

    final mov1 = repo.search(server.id, 'Karanlık').single;
    final seriesRep = repo
        .page(ListSpec(server.id, Section.series, ListKind.category, seriesCat), 0, 10)
        .single;
    repo.toggleFav(mov1);
    repo.saveProgress(progressKeyFor(mov1), 120000, 3600000);
    repo.markEpisodeWatched(server.id, repo.seriesKey(seriesRep.id)!, 'ep-1');

    // Verify TR-only Tamga Trends excludes non-TR categories (DE Filmler).
    final trTrends = repo.discoverTamgaTrends(server.id);
    expect(trTrends.any((e) => e.extId == 'mov-de'), isFalse);
    final listTrends = repo.page(ListSpec(server.id, Section.movie, ListKind.trends), 0, 20);
    expect(listTrends.any((e) => e.extId == 'mov-de'), isFalse);

    // Verify grouped series appears once in Discover collections.
    final recent = repo.discoverRecentlyAdded(server.id);
    expect(recent.where((e) => e.section == Section.series).length, 1);

    final unfinished = repo.discoverUnfinishedSeries(server.id);
    expect(unfinished.length, 1);
    expect(unfinished.single.next?.label, 'S01E02');

    final unwatched = repo.discoverUnwatchedMovies(server.id);
    expect(unwatched.map((e) => e.extId), contains('mov-2'));
    expect(unwatched.map((e) => e.extId), isNot(contains('mov-1')));

    await tester.pumpWidget(MaterialApp(
      theme: tamgaTheme(0),
      home: DiscoverPage(server: server, repo: repo),
    ));
    await tester.pump();

    expect(find.text('İzlemeye Devam Et'), findsOneWidget);
    expect(find.text('Yerel Tamga Trendleri (TR)'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Yarım Kalan Diziler'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Yarım Kalan Diziler'), findsOneWidget);
    expect(find.byType(TamgaActionCard), findsWidgets);
    expect(find.byType(Chip), findsNothing);
  });

  test('CloudSync excludes IPTV passwords and syncs cleanly over WebDAV across devices',
      () async {
    final dbA = AppDb.openAt(':memory:');
    final dbB = AppDb.openAt(':memory:');
    try {
      final repoA = ContentRepo(dbA);
      final settingsA = SettingsStore(dbA);
      final credsA = InMemoryCloudCredentialStore();

      final serverA = repoA.saveServer(const Server(
        id: 0,
        name: 'Ev IPTV',
        type: SourceType.xtream,
        url: 'https://iptv.example.com',
        username: 'user1',
        password: 'SUPER_SECRET_IPTV_PASSWORD',
      ));
      final writerA = CatalogWriter(dbA, serverA.id);
      final catA = writerA.category(Section.movie, 'c1', 'Filmler');
      writerA.item(Section.movie, catA, 'vod-42', 'Yıldızlar',
          url: 'https://iptv.example.com/vod/42.mp4');
      writerA.dispose();

      final itemA = repoA.search(serverA.id, 'Yıldızlar').single;
      repoA.toggleFav(itemA);
      repoA.saveProgress(progressKeyFor(itemA), 240000, 3600000);
      repoA.setActiveProfileTheme(5);
      settingsA.liveFormat = 'm3u8';
      PinService(settingsA).setPin('1234');

      String? remotePayload;
      String? seenAuthHeader;
      final mockClient = MockClient((request) async {
        seenAuthHeader = request.headers['Authorization'];
        if (request.method == 'HEAD') {
          return http.Response('', remotePayload == null ? 404 : 200);
        }
        if (request.method == 'PUT') {
          remotePayload = utf8.decode(request.bodyBytes);
          return http.Response('', 201);
        }
        if (request.method == 'GET') {
          if (remotePayload == null) return http.Response('', 404);
          return http.Response.bytes(
            utf8.encode(remotePayload!),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('', 405);
      });

      final syncA = CloudSyncService(
        repo: repoA,
        settings: settingsA,
        credentials: credsA,
        client: mockClient,
      );
      await syncA.saveConfig(
        const CloudSyncConfig(
          enabled: true,
          provider: CloudProviderType.webdav,
          endpointUrl: 'https://cloud.example.com/dav/tamga/',
          username: 'alice',
        ),
        secret: 'webdav-app-pass',
      );

      final testMsg = await syncA.testConnection();
      expect(testMsg, contains('WebDAV'));
      expect(seenAuthHeader, startsWith('Basic '));

      await syncA.push();
      expect(remotePayload, isNotNull);
      // Security check: IPTV password, PIN hash, and WebDAV password never leave in snapshot.
      expect(remotePayload!, isNot(contains('SUPER_SECRET_IPTV_PASSWORD')));
      expect(remotePayload!, isNot(contains('webdav-app-pass')));
      expect(remotePayload!, isNot(contains('pin_hash')));
      final decoded = jsonDecode(remotePayload!) as Map<String, dynamic>;
      expect(decoded['includesProviderPasswords'], isFalse);

      // Device B has a DIFFERENT local server_id (id=2) for the same provider.
      final repoB = ContentRepo(dbB);
      final settingsB = SettingsStore(dbB);
      final credsB = InMemoryCloudCredentialStore();
      repoB.saveServer(const Server(
        id: 0,
        name: 'Other Provider',
        type: SourceType.m3uUrl,
        url: 'https://other.example.com/list.m3u',
      ));
      final serverB = repoB.saveServer(const Server(
        id: 0,
        name: 'Salon IPTV',
        type: SourceType.xtream,
        url: 'https://iptv.example.com',
        username: 'user1',
        password: 'LOCAL_ONLY_PASSWORD',
      ));
      expect(serverB.id, 2);
      final writerB = CatalogWriter(dbB, serverB.id);
      final catB = writerB.category(Section.movie, 'c1', 'Filmler');
      writerB.item(Section.movie, catB, 'vod-42', 'Yıldızlar',
          url: 'https://iptv.example.com/vod/42.mp4');
      writerB.dispose();

      final syncB = CloudSyncService(
        repo: repoB,
        settings: settingsB,
        credentials: credsB,
        client: mockClient,
      );
      await syncB.saveConfig(
        const CloudSyncConfig(
          enabled: true,
          provider: CloudProviderType.webdav,
          endpointUrl: 'https://cloud.example.com/dav/tamga/',
          username: 'alice',
        ),
        secret: 'webdav-app-pass',
      );

      final report = await syncB.pull();
      expect(report.favoritesMerged, 1);
      expect(report.progressMerged, 1);
      final itemB = repoB.search(serverB.id, 'Yıldızlar').single;
      expect(repoB.isFav(itemB), isTrue);
      expect(repoB.progress(progressKeyFor(itemB))?.pos, 240000);
      expect(settingsB.liveFormat, 'm3u8');
      expect(repoB.activeProfile().themeIndex, 5);
    } finally {
      dbA.dispose();
      dbB.dispose();
    }
  });

  test('CloudSync supports Google Drive appDataFolder and OneDrive AppRoot', () async {
    final db = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(db);
      final settings = SettingsStore(db);
      final creds = InMemoryCloudCredentialStore();
      String? driveBody;
      String? oneDriveBody;

      final client = MockClient((req) async {
        final url = req.url.toString();
        if (url.contains('googleapis.com/drive/v3/about')) {
          return http.Response('{"user":{"displayName":"Test"}}', 200);
        }
        if (url.contains('googleapis.com/drive/v3/files?spaces=appDataFolder')) {
          return http.Response(
            driveBody == null ? '{"files":[]}' : '{"files":[{"id":"file-1","name":"tamga-play-sync.json"}]}',
            200,
          );
        }
        if (url.contains('upload/drive/v3/files') && req.method == 'POST') {
          final raw = utf8.decode(req.bodyBytes);
          final start = raw.indexOf('{"schemaVersion"');
          final end = raw.lastIndexOf('}') + 1;
          driveBody = raw.substring(start, end);
          return http.Response('{"id":"file-1"}', 200);
        }
        if (url.contains('drive/v3/files/file-1?alt=media')) {
          return http.Response.bytes(
            utf8.encode(driveBody!),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (url.contains('graph.microsoft.com/v1.0/me/drive/special/approot:/')) {
          if (req.method == 'PUT') {
            oneDriveBody = utf8.decode(req.bodyBytes);
            return http.Response('{}', 200);
          }
          return http.Response.bytes(
            utf8.encode(oneDriveBody!),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (url.endsWith('special/approot')) {
          return http.Response('{"id":"approot"}', 200);
        }
        return http.Response('Not found', 404);
      });

      final sync = CloudSyncService(
        repo: repo,
        settings: settings,
        credentials: creds,
        client: client,
      );

      await sync.saveConfig(
        const CloudSyncConfig(enabled: true, provider: CloudProviderType.googleDrive),
        secret: 'gd-oauth-token',
      );
      expect(await sync.testConnection(), contains('Google Drive'));
      await sync.push();
      final gdReport = await sync.pull();
      expect(gdReport.profilesMerged, greaterThanOrEqualTo(1));

      await sync.saveConfig(
        const CloudSyncConfig(enabled: true, provider: CloudProviderType.oneDrive),
        secret: 'od-oauth-token',
      );
      expect(await sync.testConnection(), contains('OneDrive'));
      await sync.push();
      final odReport = await sync.pull();
      expect(odReport.profilesMerged, greaterThanOrEqualTo(1));
    } finally {
      db.dispose();
    }
  });

  test('BackupService preserves backward compatibility with v1 JSON backups', () {
    final db = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(db);
      final added = BackupService.import(repo, {
        'version': 1,
        'servers': [
          {
            'id': 9,
            'name': 'Legacy Server',
            'type': 'm3uUrl',
            'url': 'https://legacy.test/m3u',
          },
        ],
        'favorites': [
          {'server_id': 9, 'section': 'movie', 'ext_id': 'old-1', 'added_ts': 10},
        ],
        'watchedEpisodes': [
          {
            'server_id': 9,
            'series_key': 'show',
            'episode_id': 'ep-1',
            'watched_ts': 20,
          },
        ],
      });
      expect(added, 1);
      expect(repo.allFavorites(profileId: 1).length, 1);
      expect(repo.isEpisodeWatched(1, 'show', 'ep-1'), isTrue);
    } finally {
      db.dispose();
    }
  });

  testWidgets('Obsidian Teal theme and amber TV focus ring respect reduce-motion',
      (tester) async {
    final theme = tamgaTheme(0);
    expect(theme.scaffoldBackgroundColor, TamgaUiTokens.obsidianBg);
    expect(tamgaPalettes.first.accent, TamgaUiTokens.tealBright);

    await tester.pumpWidget(MaterialApp(
      theme: theme,
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Scaffold(
          body: Column(
            children: [
              TamgaActionCard(
                autofocus: true,
                onActivate: () {},
                onLongActivate: () {},
                child: const SizedBox(width: 120, height: 80, child: Text('Card')),
              ),
              SizedBox(
                width: 180,
                height: 160,
                child: CinemaTile(
                  icon: Icons.live_tv,
                  label: 'Canlı TV',
                  onTap: () {},
                ),
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();

    final cardContainer = tester.widget<AnimatedContainer>(find.descendant(
      of: find.byType(TamgaActionCard),
      matching: find.byType(AnimatedContainer),
    ));
    expect(cardContainer.duration, Duration.zero);
    final decoration = cardContainer.decoration! as BoxDecoration;
    expect((decoration.border! as Border).top.color, TamgaUiTokens.focusAmber);

    final tileContainer = tester.widget<AnimatedContainer>(find.descendant(
      of: find.byType(CinemaTile),
      matching: find.byType(AnimatedContainer),
    ));
    expect(tileContainer.duration, Duration.zero);
  });

  testWidgets('BrowsePage opens on TR category instead of empty Favoriler by default',
      (tester) async {
    final db = AppDb.openAt(':memory:');
    addTearDown(db.dispose);
    final repo = ContentRepo(db);
    final settings = SettingsStore(db);
    final server = repo.saveServer(const Server(
      id: 0,
      name: 'Provider',
      type: SourceType.m3uUrl,
      url: 'https://provider.test/list.m3u',
    ));
    final writer = CatalogWriter(db, server.id);
    final intlCat = writer.category(Section.live, 'uk', 'UK News');
    final trCat = writer.category(Section.live, 'tr', 'TR ULUSAL');
    writer.item(Section.live, intlCat, 'ch-uk', 'BBC', url: 'https://provider.test/uk.ts');
    writer.item(Section.live, trCat, 'ch-tr', 'TRT 1', url: 'https://provider.test/tr.ts');
    writer.dispose();

    await tester.pumpWidget(ProviderScope(
      overrides: [
        repoProvider.overrideWithValue(repo),
        settingsProvider.overrideWithValue(settings),
        pinProvider.overrideWithValue(PinService(settings)),
      ],
      child: MaterialApp(
        theme: tamgaTheme(0),
        home: BrowsePage(server: server, section: Section.live),
      ),
    ));
    await tester.pump();
    expect(find.textContaining('TR ULUSAL'), findsWidgets);
    expect(find.text('TRT 1'), findsOneWidget);
  });

  test('10 Special Collection themes are registered with early-access unlock and premium gating simulation', () {
    expect(tamgaPalettes.length, 20);
    final collection = tamgaPalettes.sublist(10);
    expect(collection.map((p) => p.name).toList(), [
      'Altın Aslan',
      'Lacivert Kanarya',
      'Kara Kartal',
      'Bordo Kaplan',
      'Ege Ankası',
      'Zümrüt Timsah',
      'Çift Başlı Kartal',
      'Derin Köpekbalığı',
      'Şahlanan Küheylan',
      'Sarı Mavi Sırtlan',
    ]);
    expect(collection[0].starCount, 5);
    expect(collection[2].starCount, 3);
    expect(collection[3].starCount, 1);
    for (final p in collection) {
      expect(p.tier, TamgaThemeTier.premium);
      expect(p.secondaryAccent, isNotNull);
      expect(p.emblemAssetPath, isNotNull);
      expect(File(p.emblemAssetPath!).existsSync(), isTrue);
    }

    expect(
      FeatureRegistry.availability(TamgaFeature.premiumThemes),
      FeatureAvailability.available,
    );
    expect(FeatureRegistry.paymentGatingEnabled, isFalse);

    // Erken erişim: paymentGatingEnabled == false iken tüm temalar açık.
    for (final p in tamgaPalettes) {
      expect(FeatureRegistry.isThemeUnlocked(p), isTrue);
    }

    // Simülasyon: paymentGatingEnabled == true iken standartlar açık,
    // koleksiyon temaları entitlement'a göre kilitlenir/açılır.
    for (final p in tamgaPalettes.take(10)) {
      expect(
        FeatureRegistry.isThemeUnlocked(
          p,
          hasPremiumEntitlement: false,
          paymentGatingOverride: true,
        ),
        isTrue,
      );
    }
    for (final p in collection) {
      expect(
        FeatureRegistry.isThemeUnlocked(
          p,
          hasPremiumEntitlement: false,
          paymentGatingOverride: true,
        ),
        isFalse,
      );
      expect(
        FeatureRegistry.isThemeUnlocked(
          p,
          hasPremiumEntitlement: true,
          paymentGatingOverride: true,
        ),
        isTrue,
      );
    }
  });

  testWidgets('ThemeSelectorPage switches tabs and persists selected collection theme',
      (tester) async {
    final db = AppDb.openAt(':memory:');
    addTearDown(db.dispose);
    final repo = ContentRepo(db);
    final settings = SettingsStore(db);
    tamgaThemeIndex.value = 0;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        repoProvider.overrideWithValue(repo),
        settingsProvider.overrideWithValue(settings),
      ],
      child: MaterialApp(
        theme: tamgaTheme(0),
        home: const ThemeSelectorPage(),
      ),
    ));
    await tester.pump();

    expect(find.text('Standart Temalar'), findsOneWidget);
    expect(find.text('Özel Koleksiyon'), findsOneWidget);

    await tester.tap(find.text('Özel Koleksiyon'));
    await tester.pump();

    expect(find.text('Erken Erişim: Tüm Kullanıcılara Açık'), findsOneWidget);
    expect(find.text('Altın Aslan'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('theme-card-altin_aslan')));
    await tester.pump();

    expect(tamgaThemeIndex.value, 10);
    expect(settings.read('theme_index'), '10');
    expect(repo.activeProfile().themeIndex, 10);
    tamgaThemeIndex.value = 0;
  });

  test('TR platform Top 10 returns at most 10 TR items per platform in requested order', () {
    final db = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(db);
      final server = repo.saveServer(const Server(
        id: 0,
        name: 'TR Provider',
        type: SourceType.m3uUrl,
        url: 'https://tr.test/list.m3u',
      ));
      final writer = CatalogWriter(db, server.id);
      final ntf = writer.category(Section.movie, 'ntf', 'TR Netflix Filmler');
      final amz = writer.category(Section.movie, 'amz', 'TR Amazon Prime');
      final foreignNtf = writer.category(Section.movie, 'de-ntf', 'DE Netflix');
      for (var i = 1; i <= 12; i++) {
        writer.item(Section.movie, ntf, 'ntf-$i', 'Netflix Film $i',
            url: 'https://tr.test/n$i.mp4', rating: i.toDouble());
      }
      writer.item(Section.movie, amz, 'amz-1', 'Amazon Film 1',
          url: 'https://tr.test/a1.mp4', rating: 8.5);
      writer.item(Section.movie, foreignNtf, 'de-1', 'German Netflix',
          url: 'https://tr.test/de1.mp4', rating: 10.0);
      writer.dispose();

      final rows = repo.discoverTrPlatformTop10(server.id, limit: 10);
      expect(rows.map((r) => r.platform).toList(), [
        'TR Netflix',
        'TR Amazon',
        'TR Apple TV',
        'TR Disney',
        'TR HBO',
      ]);
      expect(rows[0].items.length, 10);
      expect(rows[0].items.any((e) => e.extId == 'de-1'), isFalse);
      expect(rows[1].items.map((e) => e.extId).toList(), ['amz-1']);
    } finally {
      db.dispose();
    }
  });

  testWidgets('HomePage shows only the 6 streamlined main menu tiles', (tester) async {
    final db = AppDb.openAt(':memory:');
    addTearDown(db.dispose);
    final repo = ContentRepo(db);
    final settings = SettingsStore(db);
    final server = repo.saveServer(const Server(
      id: 0,
      name: 'Demo',
      type: SourceType.m3uUrl,
      url: 'https://demo.test/list.m3u',
    ));

    await tester.pumpWidget(ProviderScope(
      overrides: [
        repoProvider.overrideWithValue(repo),
        settingsProvider.overrideWithValue(settings),
        pinProvider.overrideWithValue(PinService(settings)),
      ],
      child: MaterialApp(
        theme: tamgaTheme(0),
        home: HomePage(server: server),
      ),
    ));
    await tester.pump();

    for (final label in [
      'Canlı TV',
      'Dizi',
      'Film',
      'Tamga Keşfet',
      'Yerel Medya',
      'Bağlantı tanılama',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Yayın Rehberi'), findsNothing);
    expect(find.text('Canlı favorileri'), findsNothing);
    expect(find.text('Film favorileri'), findsNothing);
    expect(find.text('Dizi favorileri'), findsNothing);
  });

  test('PlayerService disables hardware acceleration in compatibility and software modes', () {
    final auto = PlayerService(
      live: false,
      quality: QualityProfile.balanced,
      videoDecoder: VideoDecoderMode.automatic,
    );
    final compat = PlayerService(
      live: false,
      quality: QualityProfile.balanced,
      videoDecoder: VideoDecoderMode.androidCompatibility,
    );
    final sw = PlayerService(
      live: false,
      quality: QualityProfile.balanced,
      videoDecoder: VideoDecoderMode.software,
    );
    expect(auto.useHardwareAcceleration, isTrue);
    expect(compat.useHardwareAcceleration, isFalse);
    expect(sw.useHardwareAcceleration, isFalse);
  });

  test('AppUpdaterService compares versions and parses GitHub Release APK assets', () async {
    expect(AppUpdaterService.compareVersions('1.02', '1.01'), greaterThan(0));
    expect(AppUpdaterService.compareVersions('v1.01', '1.01'), 0);
    expect(AppUpdaterService.compareVersions('1.0.9', '1.1.0'), lessThan(0));

    final mock = MockClient((request) async {
      return http.Response.bytes(
        utf8.encode(jsonEncode({
          'tag_name': 'v1.02',
          'name': 'Tamga Play V1.02',
          'body': 'Yeni sürüm notları',
          'draft': false,
          'assets': [
            {
              'name': 'Tamga-Play-V1.02.apk',
              'browser_download_url': 'https://example.test/Tamga-Play-V1.02.apk',
              'size': 42000000,
            },
          ],
        })),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final updater = AppUpdaterService(client: mock);
    final info = await updater.checkForUpdate(currentVersion: '1.01');
    expect(info, isNotNull);
    expect(info!.isNewer, isTrue);
    expect(info.apkFileName, 'Tamga-Play-V1.02.apk');
    expect(info.apkUrl, 'https://example.test/Tamga-Play-V1.02.apk');
  });

  test('DvrService persists storage config, wake-screen preference, and duration options', () {
    final db = AppDb.openAt(':memory:');
    try {
      final settings = SettingsStore(db);
      final dvr = DvrService(db: db, settings: settings);
      expect(dvrDurationOptions, [15, 30, 60, 90, 120, 180, 0]);
      expect(dvr.loadStorageConfig().isConfigured, isFalse);

      dvr.saveStorageConfig(
        uri: 'content://com.android.externalstorage.documents/tree/USB1',
        label: 'USB1',
        kind: DvrStorageKind.safTree,
      );
      dvr.setWakeScreenOnRecord(true);
      final cfg = dvr.loadStorageConfig();
      expect(cfg.isConfigured, isTrue);
      expect(cfg.kind, DvrStorageKind.safTree);
      expect(cfg.label, 'USB1');
      expect(cfg.wakeScreen, isTrue);
    } finally {
      db.dispose();
    }
  });

  test('BackKeyLatch auto-releases stale press if KeyUpEvent was swallowed by IME', () {
    var now = DateTime(2026, 1, 1, 12, 0, 0);
    final latch = BackKeyLatch(clock: () => now);
    expect(latch.acceptDown(), isTrue);
    // Immediate repeat without key-up is rejected.
    expect(latch.acceptDown(), isFalse);
    // After 1.5s without KeyUpEvent (e.g. IME consumed it), latch self-heals.
    now = now.add(const Duration(milliseconds: 1500));
    expect(latch.acceptDown(), isTrue);
  });

  testWidgets('SearchPage Back releases input focus first, then pops cleanly on second Back',
      (tester) async {
    final db = AppDb.openAt(':memory:');
    addTearDown(db.dispose);
    final repo = ContentRepo(db);
    final settings = SettingsStore(db);
    final server = repo.saveServer(const Server(
      id: 0,
      name: 'Demo',
      type: SourceType.m3uUrl,
      url: 'https://demo.test/list.m3u',
    ));

    await tester.pumpWidget(ProviderScope(
      overrides: [
        repoProvider.overrideWithValue(repo),
        settingsProvider.overrideWithValue(settings),
      ],
      child: MaterialApp(
        theme: tamgaTheme(0),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(builder: (_) => SearchPage(server: server)),
                ),
                child: const Text('Aramaya Git'),
              ),
            ),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('Aramaya Git'));
    await tester.pumpAndSettle();
    expect(find.byType(SearchPage), findsOneWidget);

    // First Escape while TextField is focused releases input focus without popping.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SearchPage), findsOneWidget);

    // Second Escape pops cleanly back to previous screen.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SearchPage), findsNothing);
    expect(find.text('Aramaya Git'), findsOneWidget);
  });

  testWidgets('RemoteTimeline spans full width without Material Slider artifacts',
      (tester) async {
    final scrub = TimelineScrub();
    await tester.pumpWidget(MaterialApp(
      theme: tamgaTheme(0),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 800,
            height: 48,
            child: RemoteTimeline(
              position: const Duration(minutes: 12),
              duration: const Duration(minutes: 45),
              scrub: scrub,
              onScrubChanged: () {},
              onSeek: (_) {},
              onInteraction: () {},
            ),
          ),
        ),
      ),
    ));
    await tester.pump();

    expect(find.byType(Slider), findsNothing);
    final trackBox = tester.getSize(find.byKey(const Key('remote-timeline-track')));
    // Track should occupy >75% of the 800px bar (fixing the old ~42% narrow layout).
    expect(trackBox.width, greaterThan(600));
  });

  test('SettingsStore persists preferred AspectMode and Special Collection themes tint surfaces',
      () {
    final db = AppDb.openAt(':memory:');
    try {
      final settings = SettingsStore(db);
      expect(settings.aspectMode, AspectMode.fit);
      settings.aspectMode = AspectMode.zoom;
      expect(settings.aspectMode, AspectMode.zoom);

      final defaultTheme = tamgaTheme(0);
      final lionTheme = tamgaTheme(10); // Altın Aslan
      expect(lionTheme.colorScheme.primary, const Color(0xFFFACC15));
      expect(lionTheme.colorScheme.secondary, const Color(0xFFDC2626));
      expect(lionTheme.cardTheme.color, isNot(equals(defaultTheme.cardTheme.color)));
    } finally {
      db.dispose();
    }
  });

  test('SettingsStore controlsHideSeconds defaults to 5s and accepts 2,5,10,20,30', () {
    final db = AppDb.openAt(':memory:');
    try {
      final settings = SettingsStore(db);
      expect(settings.controlsHideSeconds, 5);
      expect(kControlsHideSecondsOptions, [2, 5, 10, 20, 30]);
      for (final sec in kControlsHideSecondsOptions) {
        settings.controlsHideSeconds = sec;
        expect(settings.controlsHideSeconds, sec);
      }
      settings.controlsHideSeconds = 99;
      expect(settings.controlsHideSeconds, 5);
    } finally {
      db.dispose();
    }
  });

  test('XtreamClient.shortEpg decodes base64 Turkish titles cleanly', () async {
    final titleB64 = base64Encode(utf8.encode('Ana Haber Bülteni'));
    final descB64 = base64Encode(utf8.encode('Günün öne çıkan gelişmeleri'));
    final mock = MockClient((req) async {
      expect(req.url.queryParameters['action'], 'get_short_epg');
      expect(req.url.queryParameters['stream_id'], '105');
      return http.Response.bytes(
        utf8.encode(jsonEncode({
          'epg_listings': [
            {
              'title': titleB64,
              'description': descB64,
              'start_timestamp': 1800000000,
              'stop_timestamp': 1800003600,
            },
          ],
        })),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final client = XtreamClient('https://iptv.example.test', 'u', 'p', client: mock);
    final list = await client.shortEpg('105');
    expect(list.length, 1);
    expect(list.single.title, 'Ana Haber Bülteni');
    expect(list.single.descr, 'Günün öne çıkan gelişmeleri');
  });

  test('DvrService supports direct USB storage targets without SAF', () {
    final db = AppDb.openAt(':memory:');
    try {
      final settings = SettingsStore(db);
      final dvr = DvrService(db: db, settings: settings);
      const target = DvrStorageTarget(
        uri: '/storage/USB-1234/Android/data/com.example.iptv_player/files/TamgaRecordings',
        label: 'USB: KINGSTON',
        isRemovable: true,
        freeBytes: 32 * 1024 * 1024 * 1024,
        kind: DvrStorageKind.usbApp,
      );
      expect(target.freeSpaceLabel, '32.0 GB boş');
      final cfg = dvr.selectStorageTarget(target);
      expect(cfg.isConfigured, isTrue);
      expect(cfg.kind, DvrStorageKind.usbApp);
      expect(cfg.label, 'USB: KINGSTON');
    } finally {
      db.dispose();
    }
  });
}
