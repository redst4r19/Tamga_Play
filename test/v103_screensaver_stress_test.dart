import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/core/db/app_database.dart';
import 'package:iptv_player/core/models.dart';
import 'package:iptv_player/core/screen_keep_alive.dart';
import 'package:iptv_player/core/screensaver_controller.dart';
import 'package:iptv_player/core/settings.dart';
import 'package:iptv_player/core/tamga_themes.dart';
import 'package:iptv_player/data/catalog_writer.dart';
import 'package:iptv_player/data/content_repository.dart';
import 'package:iptv_player/features/screensaver/screensaver_page.dart';

void main() {
  test('STRESS: TamgaScreenKeepAlive reference counting under 1,000 interleaved toggles',
      () {
    final toggles = <bool>[];
    final keepAlive = TamgaScreenKeepAlive(
      onTogglePlatform: (enabled) async => toggles.add(enabled),
    );

    // Interleave player, live_preview, and screensaver tokens heavily.
    for (var i = 0; i < 250; i++) {
      keepAlive.acquire('live_preview', isPlayback: true);
      keepAlive.acquire('live_preview', isPlayback: true); // duplicate acquire
      expect(keepAlive.isKeepScreenOn, isTrue);
      expect(keepAlive.isPlaybackActive, isTrue);

      keepAlive.acquire('player', isPlayback: true);
      keepAlive.release('live_preview');
      // Still held by 'player' — platform must NOT drop keepScreenOn!
      expect(keepAlive.isKeepScreenOn, isTrue);
      expect(keepAlive.isPlaybackActive, isTrue);

      keepAlive.acquire('tamga_screensaver', isPlayback: false);
      keepAlive.release('player');
      // Playback ended, screensaver still holds keepScreenOn.
      expect(keepAlive.isPlaybackActive, isFalse);
      expect(keepAlive.isKeepScreenOn, isTrue);

      keepAlive.release('tamga_screensaver');
      keepAlive.release('non_existent'); // safe double/unknown release
      expect(keepAlive.isKeepScreenOn, isFalse);
      expect(keepAlive.isPlaybackActive, isFalse);
    }

    // Platform toggle must alternate strictly true, false, true, false...
    expect(toggles.length, 500);
    for (var i = 0; i < toggles.length; i++) {
      expect(toggles[i], i.isEven);
    }
  });

  testWidgets(
      'STRESS: TamgaIdleController never triggers during playback, handles 500 activity bursts, triggers at 10m idle',
      (tester) async {
    final keepAlive = TamgaScreenKeepAlive(onTogglePlatform: (_) async {});
    var timeoutMinutes = 10;
    var triggers = 0;
    var fakeNow = DateTime(2026, 12, 30, 22, 0, 0);

    final controller = TamgaIdleController(
      keepAlive: keepAlive,
      idleMinutesProvider: () => timeoutMinutes,
      onTriggerScreensaver: () => triggers++,
      clock: () => fakeNow,
    );
    addTearDown(controller.dispose);
    controller.start();

    // 1. Live TV / Movie playback active for 30 minutes -> NEVER triggers screensaver!
    keepAlive.acquire('live_preview', isPlayback: true);
    await tester.pump(const Duration(minutes: 30));
    expect(triggers, 0);

    // 2. Playback ends -> 500 rapid activity pings within 1 second (throttled safely).
    keepAlive.release('live_preview');
    for (var i = 0; i < 500; i++) {
      fakeNow = fakeNow.add(const Duration(milliseconds: 2));
      controller.recordActivity();
    }
    expect(controller.isTimerArmed, isTrue);

    // After 9 min 59 sec: must NOT fire yet.
    await tester.pump(const Duration(minutes: 9, seconds: 59));
    expect(triggers, 0);

    // User taps a button -> timer resets for another 10 min!
    fakeNow = fakeNow.add(const Duration(minutes: 9, seconds: 59));
    controller.recordActivity();
    await tester.pump(const Duration(minutes: 9));
    expect(triggers, 0);

    // Final 1 min elapses -> triggers ONCE!
    await tester.pump(const Duration(minutes: 1, seconds: 1));
    expect(triggers, 1);
    expect(controller.isScreensaverOpen, isTrue);

    // Even if 30 more minutes pass while open, never stacks a second screensaver!
    await tester.pump(const Duration(minutes: 30));
    expect(triggers, 1);

    // Screensaver dismissed + disabled (0 min) -> never triggers again.
    timeoutMinutes = 0;
    controller.markScreensaverOpen(false);
    await tester.pump(const Duration(minutes: 20));
    expect(triggers, 1);
  });

  test('STRESS: screensaverShowcaseTr filters 10,000 items to TR-only, unlocked, grouped movies/series fast',
      () {
    final db = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(db);
      final server = repo.saveServer(const Server(
        id: 0,
        name: 'Stress Server',
        type: SourceType.m3uUrl,
        url: 'https://stress.test/list.m3u',
      ));
      final w = CatalogWriter(db, server.id);
      final trMovies = w.category(Section.movie, 'tr-mov', 'TR Netflix Filmler');
      final trSeries = w.category(Section.series, 'tr-ser', 'TR HBO Diziler');
      final trLive = w.category(Section.live, 'tr-live', 'TR Ulusal');
      final deMovies = w.category(Section.movie, 'de-mov', 'DE Kino');
      final lockedTr = w.category(Section.movie, 'tr-lock', 'TR Kilitli Filmler');
      final adultTr = w.category(Section.movie, 'tr-adult', 'TR Yetişkin +18');

      // Insert 10,000 mixed items (movies, grouped series episodes, live, non-TR, locked, adult).
      for (var i = 0; i < 3000; i++) {
        w.item(
          Section.movie,
          trMovies,
          'tr-m-$i',
          'TR Film $i',
          logo: i % 5 == 0 ? null : 'https://cdn.test/m$i.jpg',
          url: 'https://cdn.test/m$i.mp4',
          rating: (i % 10).toDouble(),
          added: 1000 + i,
        );
      }
      // 150 distinct TR series × 20 episodes = 3,000 episode rows
      for (var s = 0; s < 150; s++) {
        for (var e = 1; e <= 20; e++) {
          final epCode = 'S01E${e.toString().padLeft(2, '0')}';
          w.item(
            Section.series,
            trSeries,
            'tr-s-$s-$e',
            'TR Dizi $s $epCode',
            logo: 'https://cdn.test/s$s.jpg',
            url: 'https://cdn.test/s$s/$e.mp4',
            rating: 8.5,
            added: 2000 + s,
          );
        }
      }
      for (var i = 0; i < 2000; i++) {
        w.item(
          Section.movie,
          deMovies,
          'de-m-$i',
          'DE Film $i',
          logo: 'https://cdn.test/de$i.jpg',
          url: 'https://cdn.test/de$i.mp4',
          rating: 9.9,
        );
      }
      for (var i = 0; i < 1000; i++) {
        w.item(
          Section.live,
          trLive,
          'tr-l-$i',
          'TR Kanal $i',
          logo: 'https://cdn.test/l$i.png',
          url: 'https://cdn.test/l$i.ts',
        );
      }
      for (var i = 0; i < 500; i++) {
        w.item(
          Section.movie,
          lockedTr,
          'tr-lock-$i',
          'Kilitli TR Film $i',
          logo: 'https://cdn.test/lock$i.jpg',
          url: 'https://cdn.test/lock$i.mp4',
          rating: 10.0,
        );
        w.item(
          Section.movie,
          adultTr,
          'tr-adult-$i',
          'Yetişkin TR Film $i',
          logo: 'https://cdn.test/adult$i.jpg',
          url: 'https://cdn.test/adult$i.mp4',
          rating: 10.0,
        );
      }
      w.dispose();

      // Lock the lockedTr category.
      final lockCatObj = repo
          .categories(server.id, Section.movie, respectProfile: false)
          .firstWhere((c) => c.id == lockedTr);
      repo.setLocked(lockCatObj, true);

      final sw = Stopwatch()..start();
      final showcase = repo.screensaverShowcaseTr(server.id, limit: 30);
      sw.stop();

      expect(showcase.length, 30);
      // Must be fast even with 10,000 rows.
      expect(sw.elapsedMilliseconds, lessThan(500));
      // Strictly TR movies/series with posters, zero DE, zero locked, zero Live TV.
      final seenSeriesKeys = <String>{};
      for (final entry in showcase) {
        expect(entry.item.section, isNot(Section.live));
        expect(entry.item.logo, isNotNull);
        expect(entry.item.logo, isNotEmpty);
        expect(entry.item.categoryId, isNot(deMovies));
        expect(entry.item.categoryId, isNot(lockedTr));
        if (entry.item.section == Section.series) {
          final key = repo.seriesKey(entry.item.id);
          if (key != null) expect(seenSeriesKeys.add(key), isTrue);
        }
      }
      // Contains balanced mix of TR movies and TR series.
      expect(showcase.where((e) => e.item.section == Section.movie).length, greaterThan(5));
      expect(showcase.where((e) => e.item.section == Section.series).length, greaterThan(5));

      // Under Kids profile, adult category MUST be excluded as well.
      repo.switchProfile(2);
      final kidsShowcase = repo.screensaverShowcaseTr(server.id, limit: 30);
      expect(kidsShowcase.any((e) => e.item.categoryId == adultTr), isFalse);
    } finally {
      db.dispose();
    }
  });

  testWidgets(
      'STRESS: TamgaScreensaverPage handles 30 rapid flips, OK opens exact item, Back exits cleanly',
      (tester) async {
    final keepAlive = TamgaScreenKeepAlive(onTogglePlatform: (_) async {});
    final entries = <ScreensaverEntry>[
      for (var i = 0; i < 6; i++)
        (
          item: MediaItem(
            id: i + 1,
            serverId: 1,
            section: i.isEven ? Section.movie : Section.series,
            extId: 'ext-$i',
            categoryId: 10,
            name: i.isEven ? 'TR Sinema $i' : 'TR Dizi $i S01E01',
            rating: 8.0 + (i * 0.2),
          ),
          categoryName: i.isEven ? 'TR Netflix' : 'TR HBO',
        ),
    ];

    MediaItem? opened;
    var dismissed = 0;

    await tester.pumpWidget(MaterialApp(
      theme: tamgaTheme(10), // Altın Aslan
      home: TamgaScreensaverPage(
        entries: entries,
        fetchMetadata: false,
        keepAlive: keepAlive,
        onOpenItem: (item) => opened = item,
        onDismiss: () => dismissed++,
      ),
    ));
    await tester.pump();

    expect(
      tester.widget<Text>(find.byKey(const Key('screensaver-title'))).data,
      'TR Sinema 0',
    );
    expect(keepAlive.isKeepScreenOn, isTrue);
    expect(keepAlive.isPlaybackActive, isFalse);

    // 31 rapid right flips (31 % 6 == 1 -> index 1: 'TR Dizi 1').
    for (var i = 0; i < 31; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 50));
    }
    // Let both AnimatedSwitchers (650ms hero, 850ms backdrop) finish cleanly.
    await tester.pump(const Duration(milliseconds: 900));
    expect(
      tester.widget<Text>(find.byKey(const Key('screensaver-title'))).data,
      'TR Dizi 1',
    );
    expect(tester.takeException(), isNull);

    // OK opens exact focused item.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(opened?.id, 2);

    // Test clean dismissal on Back & empty fallback (fresh widget key -> fresh State).
    await tester.pumpWidget(MaterialApp(
      theme: tamgaTheme(0),
      home: TamgaScreensaverPage(
        key: const ValueKey('empty-screensaver'),
        entries: const [],
        fetchMetadata: false,
        keepAlive: keepAlive,
        onDismiss: () => dismissed++,
      ),
    ));
    await tester.pump();
    expect(find.text('Tamga Player Ekran Koruyucusu'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(dismissed, 1);

    // Unmount releases keepAlive cleanly.
    await tester.pumpWidget(const SizedBox());
    expect(keepAlive.isKeepScreenOn, isFalse);
  });

  test('SettingsStore screensaverMinutes defaults to 10m and validates allowed options', () {
    final db = AppDb.openAt(':memory:');
    try {
      final settings = SettingsStore(db);
      expect(settings.screensaverMinutes, 10);
      expect(kScreensaverMinuteOptions, [0, 3, 5, 10, 15, 30]);
      for (final m in kScreensaverMinuteOptions) {
        settings.screensaverMinutes = m;
        expect(settings.screensaverMinutes, m);
      }
      settings.screensaverMinutes = 77;
      expect(settings.screensaverMinutes, 10);
    } finally {
      db.dispose();
    }
  });

  test('M3U series watched on episode 2+ remains in ListKind.history and removes cleanly', () {
    final db = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(db);
      final serverId = repo
          .saveServer(
            const Server(
              id: 0,
              name: 'Test',
              type: SourceType.m3uUrl,
              url: 'http://example.com/list.m3u',
            ),
          )
          .id;
      final w = CatalogWriter(db, serverId);
      final catId = w.category(Section.series, 'TR Dizi', 'TR Dizi', index: 0);
      w.item(Section.series, catId, 'ep1', 'Dizi A S01E01', url: 'http://example.com/1.mp4');
      w.item(Section.series, catId, 'ep2', 'Dizi A S01E02', url: 'http://example.com/2.mp4');
      w.item(Section.series, catId, 'ep3', 'Dizi A S01E03', url: 'http://example.com/3.mp4');
      w.dispose();

      final catRows = repo.page(ListSpec(serverId, Section.series, ListKind.category, catId), 0, 10);
      expect(catRows.length, 1); // Grouped representative item (ep1)
      final rep = catRows.first;
      final episodes = repo.seriesEpisodes(rep);
      expect(episodes.length, 3);

      // Watch episode 2 (not representative ep1!)
      repo.addHistory(episodes[1], epTitle: 'S1 B2');

      final historySpec = ListSpec(serverId, Section.series, ListKind.history);
      expect(repo.count(historySpec), 1);
      final historyRows = repo.page(historySpec, 0, 10);
      expect(historyRows.length, 1);
      expect(historyRows.first.id, rep.id);

      // Removing representative item from history also clears sibling episode history.
      repo.removeFromList(ListKind.history, [rep]);
      expect(repo.count(historySpec), 0);
    } finally {
      db.dispose();
    }
  });
}
