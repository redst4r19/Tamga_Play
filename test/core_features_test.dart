import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iptv_player/core/app_updater.dart';
import 'package:iptv_player/core/db/app_database.dart';
import 'package:iptv_player/core/feature_registry.dart';
import 'package:iptv_player/core/models.dart';
import 'package:iptv_player/core/playback_engine.dart';
import 'package:iptv_player/core/media3_subtitles.dart';
import 'package:iptv_player/core/media3_diagnostics.dart';
import 'package:iptv_player/core/media3_playback.dart';
import 'package:iptv_player/core/settings.dart';
import 'package:iptv_player/core/tamga_themes.dart';
import 'package:iptv_player/core/util/back_key_latch.dart';
import 'package:iptv_player/core/util/browse_initial_selection.dart';
import 'package:iptv_player/core/util/controls_hide_timer.dart';
import 'package:iptv_player/core/util/deferred_resume.dart';
import 'package:iptv_player/core/util/playback_seek.dart';
import 'package:iptv_player/core/util/live_preview.dart';
import 'package:iptv_player/core/util/series.dart';
import 'package:iptv_player/core/util/subtitle_captions.dart';
import 'package:iptv_player/data/api/xtream_client.dart';
import 'package:iptv_player/data/catalog_writer.dart';
import 'package:iptv_player/data/content_repository.dart';
import 'package:iptv_player/data/parsers/m3u_parser.dart';
import 'package:iptv_player/features/common/widgets.dart';
import 'package:iptv_player/features/browse/live_preview_layout.dart';
import 'package:iptv_player/features/player/control_key_activity.dart';
import 'package:iptv_player/features/common/cinema.dart';
import 'package:iptv_player/features/discover/discover_page.dart';
import 'package:iptv_player/core/providers.dart';
import 'package:iptv_player/features/player/play_queue.dart';
import 'package:iptv_player/features/player/player_page.dart';
import 'package:iptv_player/features/player/remote_timeline.dart';
import 'package:iptv_player/features/player/subtitle_studio_dialog.dart';
import 'package:iptv_player/features/player/seek_action_button.dart';
import 'package:iptv_player/features/player/subtitle_caption.dart';
import 'package:iptv_player/features/player/subtitle_style_dialog.dart';
import 'package:iptv_player/features/servers/server_form_page.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:video_player/video_player.dart' as media3;
import 'package:video_player_platform_interface/video_player_platform_interface.dart'
    as video_platform;

void main() {
  test('explicit browse destinations take priority over remembered categories', () {
    expect(browseInitialSelection(requested: 0, remembered: 4, firstAvailable: 2), 0);
    expect(browseInitialSelection(requested: -1, remembered: 4, firstAvailable: 2), 4);
    expect(browseInitialSelection(requested: -1, remembered: -1, firstAvailable: 2), 2);
    expect(browseInitialSelection(requested: -1, remembered: -1, firstAvailable: -1), 0);
  });

  testWidgets('media cards respect the reduce-motion accessibility setting',
      (tester) async {
    Widget card(bool reduced) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: TamgaActionCard(
          onActivate: () {},
          onLongActivate: () {},
          child: const Text('Media'),
        ),
      ),
    );
    await tester.pumpWidget(card(false));
    final animation = find.descendant(
      of: find.byType(TamgaActionCard),
      matching: find.byType(AnimatedContainer),
    );
    expect(tester.widget<AnimatedContainer>(animation).duration,
        greaterThan(Duration.zero));
    await tester.pumpWidget(card(true));
    expect(tester.widget<AnimatedContainer>(animation).duration, Duration.zero);
  });

  testWidgets('poster placeholders remain visible in light and dark themes',
      (tester) async {
    for (final index in [0, 7]) {
      final theme = tamgaTheme(index);
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: const Scaffold(body: PosterImage(null, icon: Icons.movie)),
      ));
      await tester.pumpAndSettle();
      final icon = tester.widget<Icon>(find.byIcon(Icons.movie));
      final foreground = Color.alphaBlend(icon.color!, theme.scaffoldBackgroundColor);
      final foregroundLuminance = foreground.computeLuminance();
      final backgroundLuminance = theme.scaffoldBackgroundColor.computeLuminance();
      final lighter = foregroundLuminance > backgroundLuminance
          ? foregroundLuminance
          : backgroundLuminance;
      final darker = foregroundLuminance < backgroundLuminance
          ? foregroundLuminance
          : backgroundLuminance;
      expect((lighter + .05) / (darker + .05), greaterThanOrEqualTo(3));
    }
  });

  testWidgets('control key activity resets timeout even when child consumes it',
      (tester) async {
    final controlsFocus = FocusNode();
    final childFocus = FocusNode();
    var hides = 0;
    final timer = ControlsHideTimer(() => hides++);
    addTearDown(() {
      timer.cancel();
      controlsFocus.dispose();
      childFocus.dispose();
    });
    await tester.pumpWidget(MaterialApp(
      home: Focus(
        focusNode: controlsFocus,
        child: ControlKeyActivity(
          focusNode: controlsFocus,
          onActivity: () => timer.reset(suspended: false),
          child: Focus(
            focusNode: childFocus,
            autofocus: true,
            onKeyEvent: (_, __) => KeyEventResult.handled,
            child: const SizedBox(),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(childFocus.hasPrimaryFocus, isTrue);
    timer.reset(suspended: false);
    await tester.pump(const Duration(seconds: 9));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(seconds: 9));
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(seconds: 9));
    expect(hides, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(hides, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(seconds: 10));
    expect(hides, 1);
  });

  testWidgets('subtitle presets update the preview and persist on reopening',
      (tester) async {
    final db = AppDb.openAt(':memory:');
    final settings = SettingsStore(db);
    addTearDown(db.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(builder: (context) => TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => SubtitleStyleDialog(
              initialStyle: settings.subStyle,
              onChanged: (style) => settings.subStyle = style,
            ),
          ),
          child: const Text('Open'),
        )),
      ),
    ));

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.widget<SubtitleCaption>(find.byType(SubtitleCaption)).style.box,
        isFalse);
    await tester.ensureVisible(find.text('Yüksek kontrast'));
    await tester.tap(find.text('Yüksek kontrast'));
    await tester.pumpAndSettle();
    final preview = tester.widget<SubtitleCaption>(find.byType(SubtitleCaption));
    expect(preview.style.box, isTrue);
    expect(preview.style.size, 44);
    expect(settings.subStyle.backgroundOpacity, .8);
    await tester.tap(find.text('Tamam'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.widget<SubtitleCaption>(find.byType(SubtitleCaption)).style.box,
        isTrue);
    await tester.ensureVisible(find.text('Varsayılan'));
    await tester.tap(find.text('Varsayılan'));
    await tester.pumpAndSettle();
    expect(settings.subStyle.box, isFalse);
    expect(tester.widget<SubtitleCaption>(find.byType(SubtitleCaption)).style.box,
        isFalse);
    await tester.tap(find.text('Tamam'));
    await tester.pumpAndSettle();
  });

  testWidgets('subtitle border and shadow toggle independently, persist, Back exits',
      (tester) async {
    final db = AppDb.openAt(':memory:');
    final settings = SettingsStore(db);
    addTearDown(db.dispose);
    // Legacy store: only sub_outline=0 exists, so shadow follows it.
    settings.write('sub_outline', '0');
    expect(settings.subStyle.shadow, isFalse);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(builder: (context) => TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => SubtitleStyleDialog(
              initialStyle: settings.subStyle,
              onChanged: (style) => settings.subStyle = style,
            ),
          ),
          child: const Text('Open'),
        )),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    SubStyle preview() =>
        tester.widget<SubtitleCaption>(find.byType(SubtitleCaption)).style;
    expect(subtitleShadows(preview()), isNull);

    await tester.ensureVisible(find.text('Metin gölgesi'));
    await tester.tap(find.text('Metin gölgesi'));
    await tester.pumpAndSettle();
    expect(preview().shadow, isTrue);
    expect(preview().outline, isFalse);
    expect(subtitleShadows(preview()), hasLength(1));
    expect(settings.subStyle.shadow, isTrue);
    expect(settings.subStyle.outline, isFalse);

    await tester.ensureVisible(find.text('Metin kenarlığı'));
    await tester.tap(find.text('Metin kenarlığı'));
    await tester.pumpAndSettle();
    expect(preview().outline, isTrue);
    expect(subtitleShadows(preview()), hasLength(5));
    await tester.tap(find.text('Metin gölgesi'));
    await tester.pumpAndSettle();
    expect(settings.subStyle.shadow, isFalse);
    expect(settings.subStyle.outline, isTrue);
    expect(subtitleShadows(preview()), hasLength(4));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SubtitleStyleDialog), findsNothing);
  });

  testWidgets('PlayerPage: delayed engine detection never builds libmpv',
      (tester) async {
    final db = AppDb.openAt(':memory:');
    addTearDown(db.dispose);
    final previousPlatform = video_platform.VideoPlayerPlatform.instance;
    final platform = _SeekTestVideoPlayerPlatform()
      ..duration = const Duration(seconds: 90);
    video_platform.VideoPlayerPlatform.instance = platform;
    addTearDown(() => video_platform.VideoPlayerPlatform.instance = previousPlatform);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('com.tamga.play/media3_playback');
    messenger.setMockMethodCallHandler(channel, (call) async => 90000);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final probe = Completer<bool>();

    await tester.pumpWidget(ProviderScope(
      overrides: [
        repoProvider.overrideWithValue(ContentRepo(db)),
        settingsProvider.overrideWithValue(SettingsStore(db)),
      ],
      child: MaterialApp(
        home: PlayerPage(
          queue: const ListQueue([
            PlayEntry(title: 'Film', url: 'https://example.test/v.mp4'),
          ]),
          index: 0,
          debugEngine: PlaybackEngine.media3,
          debugTvProbe: () => probe.future,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
    for (final key in [
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.space,
      LogicalKeyboardKey.mediaPlayPause,
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.pageUp,
      LogicalKeyboardKey.channelDown,
      LogicalKeyboardKey.keyM,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull, reason: '$key');
    }
    expect(platform.seekTargets, isEmpty);

    probe.complete(false);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    expect(find.byType(PlayerPage), findsOneWidget);
  });

  testWidgets('PlayerPage: Back leaves while engine detection is pending',
      (tester) async {
    final db = AppDb.openAt(':memory:');
    addTearDown(db.dispose);
    final probe = Completer<bool>();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        repoProvider.overrideWithValue(ContentRepo(db)),
        settingsProvider.overrideWithValue(SettingsStore(db)),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => PlayerPage(
                  queue: const ListQueue([
                    PlayEntry(title: 'Film', url: 'https://example.test/v.mp4'),
                  ]),
                  index: 0,
                  debugEngine: PlaybackEngine.media3,
                  debugTvProbe: () => probe.future,
                ),
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    expect(find.byType(PlayerPage), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(PlayerPage), findsNothing);
    probe.complete(false);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
  });

  test('playback info formatting never invents values', () {
    expect(formatStreamRate(null), 'Bilinmiyor');
    expect(formatStreamRate(0), 'Bilinmiyor');
    expect(formatStreamRate(625000), '5,0 Mb/sn');
    expect(formatStreamRate(2500000), '20 Mb/sn');
    expect(formatSummary(), 'Bilinmiyor • Bilinmiyor');
    expect(
      formatSummary(width: 1920, height: 1080, codec: shortCodecName('video/avc'), fps: 25),
      '1920×1080 • H.264 • 25 fps',
    );
    expect(shortCodecName('video/x-unknown'), isNull);
    final d = Media3VideoDiagnostics.fromMap({'measuredBytesPerSecond': 125000});
    expect(formatStreamRate(d.measuredBytesPerSecond), '1,0 Mb/sn');
    expect(Media3VideoDiagnostics.fromMap({}).measuredBytesPerSecond, isNull);
  });

  testWidgets('PlayerPage: failed seek reverts pending target and Back unwinds',
      (tester) async {
    final db = AppDb.openAt(':memory:');
    addTearDown(db.dispose);
    final previousPlatform = video_platform.VideoPlayerPlatform.instance;
    final platform = _SeekTestVideoPlayerPlatform()
      ..duration = const Duration(seconds: 90)
      ..failSeeks = true;
    video_platform.VideoPlayerPlatform.instance = platform;
    addTearDown(() => video_platform.VideoPlayerPlatform.instance = previousPlatform);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('com.tamga.play/media3_playback');
    messenger.setMockMethodCallHandler(channel, (call) async => 90000);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(ProviderScope(
      overrides: [
        repoProvider.overrideWithValue(ContentRepo(db)),
        settingsProvider.overrideWithValue(SettingsStore(db)),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => const PlayerPage(
                  queue: ListQueue([
                    PlayEntry(title: 'Film', url: 'https://example.test/v.mp4'),
                  ]),
                  index: 0,
                  debugEngine: PlaybackEngine.media3,
                  debugAndroidTv: false,
                ),
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(PlayerPage), findsOneWidget);
    expect(find.byKey(const Key('playback-info-line')), findsOneWidget);
    expect(find.textContaining('Akış hızı: Bilinmiyor'), findsOneWidget);

    // First Back hides the controls and keeps the player open.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(PlayerPage), findsOneWidget);

    // A failed seek must not leave a phantom pending target behind.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 100));
    expect(platform.seekTargets, isEmpty);
    expect(find.text('Konuma gidilemedi. Lütfen tekrar deneyin.'), findsOneWidget);
    platform.failSeeks = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 100));
    expect(platform.seekTargets, [const Duration(seconds: 10)]);

    // Seeking re-shows the controls: Back hides them first, then leaves.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(PlayerPage), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(PlayerPage), findsNothing);
  });

  for (final narrow in [true, false]) {
    testWidgets(
        'PlayerPage info bar clears stale data and fits ${narrow ? 'a narrow phone' : 'a TV'} with a long title',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = narrow ? const Size(320, 480) : const Size(1920, 1080);
      addTearDown(tester.view.reset);
      final db = AppDb.openAt(':memory:');
      addTearDown(db.dispose);
      final previousPlatform = video_platform.VideoPlayerPlatform.instance;
      final platform = _SeekTestVideoPlayerPlatform()
        ..duration = const Duration(seconds: 90);
      video_platform.VideoPlayerPlatform.instance = platform;
      addTearDown(() => video_platform.VideoPlayerPlatform.instance = previousPlatform);
      var diagnosticsWork = true;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('com.tamga.play/media3_playback');
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getVideoDiagnostics') {
          if (!diagnosticsWork) throw PlatformException(code: 'gone');
          return {
            'sampleMimeType': 'video/avc',
            'videoWidth': 1920,
            'videoHeight': 1080,
            'frameRate': 25.0,
            'measuredBytesPerSecond': 625000.0,
          };
        }
        return 90000;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final settings = SettingsStore(db)..controlsHideSeconds = 10;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          repoProvider.overrideWithValue(ContentRepo(db)),
          settingsProvider.overrideWithValue(settings),
        ],
        child: MaterialApp(
          home: PlayerPage(
            queue: ListQueue([
              PlayEntry(title: 'Çok uzun bir kanal ya da bölüm adı ' * 6, url: 'https://example.test/v.mp4'),
            ]),
            index: 0,
            debugEngine: PlaybackEngine.media3,
            debugAndroidTv: false,
          ),
        ),
      ));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining('H.264'), findsOneWidget);
      expect(find.textContaining('5,0 Mb/sn'), findsOneWidget);

      diagnosticsWork = false;
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('H.264'), findsNothing);
      expect(find.textContaining('Akış hızı: Bilinmiyor'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Media3 seek buttons follow duration changes', (tester) async {
    final player = ValueNotifier(
      const media3.VideoPlayerValue(duration: Duration.zero),
    );
    addTearDown(player.dispose);
    var backward = 0;
    var forward = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Row(children: [
          SeekActionButton(
            icon: Icons.replay_10,
            tooltip: 'Back',
            duration: Duration.zero,
            controller: player,
            onPressed: () => backward++,
          ),
          SeekActionButton(
            icon: Icons.forward_10,
            tooltip: 'Forward',
            duration: Duration.zero,
            controller: player,
            onPressed: () => forward++,
          ),
        ]),
      ),
    ));

    Finder button(String tooltip) => find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == tooltip);
    expect(tester.widget<IconButton>(button('Back')).onPressed, isNull);
    expect(tester.widget<IconButton>(button('Forward')).onPressed, isNull);
    player.value = player.value.copyWith(duration: const Duration(minutes: 2));
    await tester.pump();
    await tester.tap(button('Back'));
    await tester.tap(button('Forward'));
    expect(backward, 1);
    expect(forward, 1);
    player.value = player.value.copyWith(duration: Duration.zero);
    await tester.pump();
    expect(tester.widget<IconButton>(button('Back')).onPressed, isNull);
    expect(tester.widget<IconButton>(button('Forward')).onPressed, isNull);
  });

  testWidgets('Media3 seek buttons require a confirmed seekable duration',
      (tester) async {
    final player = ValueNotifier(
      const media3.VideoPlayerValue(duration: Duration(minutes: 2)),
    );
    addTearDown(player.dispose);
    var seekCount = 0;

    Widget buildButton({required bool canSeek}) => MaterialApp(
          home: Scaffold(
            body: SeekActionButton(
              icon: Icons.forward_10,
              tooltip: 'Forward',
              duration: const Duration(minutes: 2),
              controller: player,
              canSeek: canSeek,
              onPressed: () => seekCount++,
            ),
          ),
        );

    await tester.pumpWidget(buildButton(canSeek: false));
    final button = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Forward');
    expect(tester.widget<IconButton>(button).onPressed, isNull);

    await tester.pumpWidget(buildButton(canSeek: true));
    await tester.tap(button);
    expect(seekCount, 1);
    await tester.pumpWidget(buildButton(canSeek: false));
    expect(tester.widget<IconButton>(button).onPressed, isNull);
  });

  testWidgets('subtitle outline does not draw a box when background is off',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SubtitleCaption(text: 'Caption', style: SubStyle()),
      ),
    );
    final box = tester.widget<DecoratedBox>(find.descendant(
      of: find.byType(SubtitleCaption),
      matching: find.byType(DecoratedBox),
    ));
    final decoration = box.decoration as BoxDecoration;
    expect(decoration.color, Colors.transparent);
    expect(decoration.border, isNull);
    final caption = tester.widget<Text>(find.text('Caption'));
    expect(caption.style!.shadows, isNotEmpty);

    await tester.pumpWidget(
      const MaterialApp(
        home: SubtitleCaption(
          text: 'Caption',
          style: SubStyle(box: true, outline: false, shadow: false, backgroundOpacity: .5),
        ),
      ),
    );
    final background = tester.widget<DecoratedBox>(find.descendant(
      of: find.byType(SubtitleCaption),
      matching: find.byType(DecoratedBox),
    ));
    expect((background.decoration as BoxDecoration).color,
        Colors.black.withValues(alpha: .5));
    expect(tester.widget<Text>(find.text('Caption')).style!.shadows, isNull);
  });

  test(
    'Media3 subtitle metadata retains real IDs and prioritizes the selected track',
    () {
      final english = Media3SubtitleTrack.fromMap({
        'groupIndex': 2,
        'trackIndex': 0,
        'label': 'English',
        'language': 'en',
        'mimeType': 'text/vtt',
        'selected': true,
      });
      final turkish = Media3SubtitleTrack.fromMap({
        'groupIndex': 1,
        'trackIndex': 1,
        'label': null,
        'language': 'tr-TR',
        'mimeType': 'application/x-subrip',
        'selected': false,
      });
      expect(turkish.id, '1:1');
      expect(turkish.displayName, 'tr-TR');
      expect(compareMedia3SubtitleTracks(english, turkish), lessThan(0));
      expect(english.copyWith(selected: false).selected, isFalse);
      expect(
        () => Media3SubtitleTrack.fromMap({'groupIndex': 'bad'}),
        throwsFormatException,
      );
    },
  );

  test('duplicate Media3 subtitle labels get neutral track indexes', () {
    final tracks = [
      Media3SubtitleTrack.fromMap({
        'groupIndex': 0,
        'trackIndex': 0,
        'label': 'Türkçe',
        'language': 'tr',
        'mimeType': 'text/vtt',
        'selected': false,
      }),
      Media3SubtitleTrack.fromMap({
        'groupIndex': 0,
        'trackIndex': 1,
        'label': 'Türkçe',
        'language': 'tr',
        'mimeType': 'text/vtt',
        'selected': false,
      }),
    ];

    expect(
      media3SubtitleTrackDisplayNames(tracks),
      {
        '0:0': 'Türkçe • tr • Parça 1.1',
        '0:1': 'Türkçe • tr • Parça 1.2',
      },
    );
  });

  test(
    'Media3 subtitle bridge requests tracks from the existing player instance',
    () async {
      const channel = MethodChannel('com.tamga.play/media3_subtitles');
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return [
          {
            'groupIndex': 0,
            'trackIndex': 1,
            'label': 'Türkçe',
            'language': 'tr',
            'mimeType': 'text/vtt',
            'selected': true,
          },
        ];
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final tracks = await Media3SubtitleBridge().tracks(42);

      expect(calls.single.method, 'getTracks');
      expect(calls.single.arguments, {'playerId': 42});
      expect(tracks.single.id, '0:1');
      expect(tracks.single.language, 'tr');
      expect(tracks.single.selected, isTrue);
    },
  );

  test(
      'Media3 seekability can appear later without a saved resume position',
      () async {
    const channel = MethodChannel('com.tamga.play/media3_playback');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Object? result;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return result;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final bridge = Media3PlaybackBridge();

    expect(await bridge.seekableDuration(42), isNull);
    result = 90000;
    expect(await bridge.seekableDuration(42), const Duration(seconds: 90));
    result = null;
    expect(await bridge.seekableDuration(42), isNull);
    result = 120000;
    expect(await bridge.seekableDuration(42), const Duration(seconds: 120));
    expect(calls.last.method, 'getSeekableDuration');
    expect(calls.last.arguments, {'playerId': 42});
    result = -1;
    await expectLater(bridge.seekableDuration(42), throwsFormatException);
  });

  test(
    'late Media3 duration and simultaneous repeats seek the actual player target',
    () async {
      final previousPlatform = video_platform.VideoPlayerPlatform.instance;
      final platform = _SeekTestVideoPlayerPlatform();
      video_platform.VideoPlayerPlatform.instance = platform;
      final controller = media3.VideoPlayerController.networkUrl(
        Uri.parse('https://example.test/video.m3u8'),
      );
      addTearDown(() async {
        await controller.dispose();
        video_platform.VideoPlayerPlatform.instance = previousPlatform;
      });
      await controller.initialize();
      expect(controller.value.duration, Duration.zero);

      const channel = MethodChannel('com.tamga.play/media3_playback');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final delayedProbe = Completer<Object?>();
      var probeCalls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'getSeekableDuration');
        probeCalls++;
        if (probeCalls == 1) return delayedProbe.future;
        return 90000;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final bridge = Media3PlaybackBridge();
      final probes =
          SeekableDurationProbeRegistry<media3.VideoPlayerController>();
      final queue = SerialSeekQueue();
      final deferredResume = DeferredResume();
      DateTime? lastProbe;
      var resumedFromSavedPosition = false;
      deferredResume.start(
        position: const Duration(seconds: 45),
        onSeek: (_) => resumedFromSavedPosition = true,
        onTimeout: () {},
      );
      Duration? pending;
      Future<void> repeatSeek() => runUserSeek(
            queue: queue,
            cancelDeferredResume: deferredResume.cancel,
            operation: () async {
              await seekMedia3Relative(
                controller: controller,
                pendingTarget: () => pending,
                delta: const Duration(seconds: 10),
                isCurrent: () => true,
                onTarget: (target) => pending = target,
                refreshDuration: () async {
                  final previousProbe = lastProbe;
                  if (previousProbe != null &&
                      DateTime.now().difference(previousProbe) <
                          const Duration(seconds: 1)) {
                    return controller.value.duration;
                  }
                  lastProbe = DateTime.now();
                  final duration = await probes.run(
                    controller,
                    () => bridge
                        .seekableDuration(controller.playerId)
                        .timeout(const Duration(seconds: 2)),
                  );
                  if (duration != null) {
                    applyMedia3SeekableDuration(controller, duration);
                  }
                  return duration;
                },
              );
            },
          );

      final firstRepeat = repeatSeek();
      expect(deferredResume.isPending, isFalse);
      final secondRepeat = repeatSeek();
      await Future<void>.delayed(Duration.zero);
      expect(probeCalls, 1);
      delayedProbe.complete(90000);
      await Future.wait([firstRepeat, secondRepeat]);

      expect(controller.value.duration, const Duration(seconds: 90));
      expect(
        platform.seekTargets,
        [const Duration(seconds: 10), const Duration(seconds: 20)],
      );
      expect(probeCalls, 1);
      expect(resumedFromSavedPosition, isFalse);
    },
  );

  test('a stale seekability probe does not block a replacement player', () async {
    final probes = SeekableDurationProbeRegistry<int>();
    final staleProbe = Completer<Duration?>();
    var replacementProbeStarted = false;

    final stale = probes.run(1, () => staleProbe.future);
    final replacement = probes.run(2, () async {
      replacementProbeStarted = true;
      return const Duration(seconds: 90);
    });

    expect(await replacement, const Duration(seconds: 90));
    expect(replacementProbeStarted, isTrue);
    expect(probes.hasActive(1), isTrue);
    expect(probes.hasActive(2), isFalse);
    staleProbe.complete(const Duration(seconds: 30));
    expect(await stale, const Duration(seconds: 30));
    expect(probes.hasActive(1), isFalse);
  });

  test('back key latch accepts once until the physical key is released', () {
    final latch = BackKeyLatch();
    expect(latch.acceptDown(), isTrue);
    expect(latch.acceptDown(), isFalse);
    latch.release();
    expect(latch.acceptDown(), isTrue);
  });

  test('global back guard absorbs both Back key forms until key-up', () {
    final guard = BackKeyRepeatGuard();
    const timeStamp = Duration.zero;
    const physicalKey = PhysicalKeyboardKey.escape;

    for (final key in const [
      LogicalKeyboardKey.escape,
      LogicalKeyboardKey.goBack,
    ]) {
      final initialDown = KeyDownEvent(
        physicalKey: physicalKey,
        logicalKey: key,
        timeStamp: timeStamp,
      );
      expect(guard.handle(initialDown), KeyEventResult.ignored);

      final repeatedDown = KeyDownEvent(
        physicalKey: physicalKey,
        logicalKey: key,
        timeStamp: timeStamp,
      );
      expect(guard.handle(repeatedDown), KeyEventResult.handled);

      final repeat = KeyRepeatEvent(
        physicalKey: physicalKey,
        logicalKey: key,
        timeStamp: timeStamp,
      );
      expect(guard.handle(repeat), KeyEventResult.handled);

      final up = KeyUpEvent(
        physicalKey: physicalKey,
        logicalKey: key,
        timeStamp: timeStamp,
      );
      expect(guard.handle(up), KeyEventResult.ignored);
    }
  });

  testWidgets('held Escape and Android Back do not pop a second route',
      (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    var rootRepeats = 0;
    var rootDowns = 0;
    var rootUps = 0;

    Widget page({required bool root}) => Scaffold(
          body: Focus(
            autofocus: true,
            onKeyEvent: (_, event) {
              final isBack = event.logicalKey == LogicalKeyboardKey.escape ||
                  event.logicalKey == LogicalKeyboardKey.goBack;
              if (!isBack) {
                return KeyEventResult.ignored;
              }
              if (root) {
                if (event is KeyDownEvent) rootDowns++;
                if (event is KeyRepeatEvent) rootRepeats++;
                if (event is KeyUpEvent) rootUps++;
              } else if (event is KeyDownEvent) {
                navigatorKey.currentState!.pop();
              }
              return KeyEventResult.handled;
            },
            child: Text(root ? 'Root route' : 'Top route'),
          ),
        );

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        builder: (context, child) => BackKeyRepeatScope(child: child!),
        home: page(root: true),
      ),
    );
    for (final backKey in const [
      LogicalKeyboardKey.escape,
      LogicalKeyboardKey.goBack,
    ]) {
      navigatorKey.currentState!.push<void>(
        MaterialPageRoute<void>(builder: (_) => page(root: false)),
      );
      await tester.pumpAndSettle();

      final previousKeyUps = rootUps;
      const physicalBackKey = PhysicalKeyboardKey.escape;
      await tester.sendKeyDownEvent(backKey, physicalKey: physicalBackKey);
      await tester.pumpAndSettle();
      expect(find.text('Root route'), findsOneWidget);

      await tester.sendKeyRepeatEvent(backKey, physicalKey: physicalBackKey);
      expect(rootRepeats, 0);
      await tester.sendKeyUpEvent(backKey, physicalKey: physicalBackKey);
      expect(rootUps, previousKeyUps + 1);
    }

    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    expect(rootDowns, 1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
  });

  testWidgets('controls timeout resets on interaction and pauses while suspended',
      (tester) async {
    var hides = 0;
    final timer = ControlsHideTimer(() => hides++);
    addTearDown(timer.cancel);

    timer.reset(suspended: false);
    await tester.pump(const Duration(seconds: 9));
    timer.reset(suspended: false);
    await tester.pump(const Duration(seconds: 9));
    expect(hides, 0);
    timer.reset(suspended: true);
    await tester.pump(const Duration(seconds: 20));
    expect(hides, 0);
    timer.reset(suspended: false);
    await tester.pump(const Duration(seconds: 10));
    expect(hides, 1);
    timer.reset(suspended: false);
    timer.cancel();
    await tester.pump(const Duration(seconds: 10));
    expect(hides, 1);
  });

  test('seek targets clamp at both ends when duration is known', () {
    const duration = Duration(minutes: 2);
    expect(clampSeekPosition(const Duration(seconds: -10), duration), Duration.zero);
    expect(clampSeekPosition(const Duration(seconds: 130), duration), duration);
    expect(clampSeekPosition(const Duration(seconds: 70), duration),
        const Duration(seconds: 70));
  });

  test('rapid seek repeats accumulate from the last requested target', () {
    const current = Duration(seconds: 30);
    const duration = Duration(minutes: 2);
    final first = nextSeekTarget(
      current: current,
      pending: null,
      delta: const Duration(seconds: 10),
      duration: duration,
    );
    final second = nextSeekTarget(
      current: current,
      pending: first,
      delta: const Duration(seconds: 10),
      duration: duration,
    );
    final third = nextSeekTarget(
      current: current,
      pending: second,
      delta: const Duration(seconds: 10),
      duration: duration,
    );

    expect([first, second, third], [
      const Duration(seconds: 40),
      const Duration(seconds: 50),
      const Duration(seconds: 60),
    ]);
    expect(
      nextSeekTarget(
        current: const Duration(seconds: 110),
        pending: const Duration(seconds: 120),
        delta: const Duration(seconds: 10),
        duration: duration,
      ),
      duration,
    );
  });

  test('seek targets are rejected when duration is unknown', () {
    expect(clampSeekPosition(const Duration(seconds: 30), Duration.zero), isNull);
    expect(
      clampSeekPosition(const Duration(seconds: -10), const Duration(seconds: -1)),
      isNull,
    );
  });

  testWidgets('deferred resume waits for duration and respects cancellation',
      (tester) async {
    final resume = DeferredResume();
    final targets = <Duration>[];
    var timeouts = 0;
    addTearDown(resume.cancel);

    void start() => resume.start(
          position: const Duration(seconds: 80),
          onSeek: targets.add,
          onTimeout: () => timeouts++,
        );

    start();
    expect(resume.isPending, isTrue);
    resume.durationAvailable(Duration.zero);
    await tester.pump(const Duration(seconds: 9));
    expect(targets, isEmpty);
    resume.durationAvailable(const Duration(seconds: 60));
    expect(resume.isPending, isFalse);
    expect(targets, [const Duration(seconds: 60)]);
    await tester.pump(const Duration(seconds: 2));
    expect(timeouts, 0);

    start();
    resume.cancel();
    expect(resume.isPending, isFalse);
    resume.durationAvailable(const Duration(seconds: 100));
    await tester.pump(const Duration(seconds: 10));
    expect(targets, hasLength(1));
    expect(timeouts, 0);

    start();
    await tester.pump(const Duration(seconds: 10));
    resume.durationAvailable(const Duration(seconds: 100));
    expect(targets, hasLength(1));
    expect(timeouts, 1);
  });

  group('series grouping', () {
    test('groups explicit episode markers without merging unrelated names', () {
      final parsed = parseSeriesIdentity('Örnek Dizi S02E03');
      expect(parsed, isNotNull);
      expect(parsed!.season, 2);
      expect(parsed.episode, 3);
      expect(parseSeriesIdentity('Örnek Dizi - özel bölüm'), isNull);
    });
  });

  test('SRT and WebVTT subtitles parse timestamped cues and reject malformed rows', () {
    final srt = parseSubtitleCues('''
1
00:00:01,250 --> 00:00:03,000
<i>Merhaba</i>
Dünya

00:00:04,000 --> 00:00:05,000
Altyazı
''');
    expect(srt, hasLength(2));
    expect(srt.first.start, const Duration(milliseconds: 1250));
    expect(srt.first.text, 'Merhaba\nDünya');

    final vtt = parseSubtitleCues('''
WEBVTT

intro
00:01.000 --> 00:02.500 align:start
Hello

not a cue
''');
    expect(vtt, hasLength(1));
    expect(vtt.single.start, const Duration(seconds: 1));
    expect(vtt.single.end, const Duration(milliseconds: 2500));
    expect(vtt.single.text, 'Hello');
  });

  test('M3U parser retains allowlisted request headers and rejects injection', () async {
    final parser = M3uParser();
    final entries = await parser.parse(Stream<String>.fromIterable([
      '#EXTM3U',
      '#EXTINF:-1 group-title="Haber",Haberler',
      '#EXTVLCOPT:http-user-agent=Tamga Test',
      '#EXTVLCOPT:http-referrer=https://example.test/',
      '#EXTVLCOPT:http-authorization=Bearer sample-token',
      '#EXTVLCOPT:http-cookie=session=sample',
      '#EXTVLCOPT:http-origin=https://example.test',
      '#EXTVLCOPT:http-user-agent=bad\r\nInjected: yes',
      '#EXTVLCOPT:network-caching=1000',
      'https://example.test/live.m3u8',
      '#EXTINF:-1,Sonraki',
      'https://example.test/next.ts',
    ])).toList();

    expect(entries, hasLength(2));
    expect(entries.first.httpHeaders, {
      'User-Agent': 'Tamga Test',
      'Referer': 'https://example.test/',
      'Authorization': 'Bearer sample-token',
      'Cookie': 'session=sample',
      'Origin': 'https://example.test',
    });
    expect(entries.last.httpHeaders, isEmpty);
  });

  test('Xtream series parser handles grouped seasons and metadata', () async {
    final client = MockClient((request) async => http.Response.bytes(
          utf8.encode(jsonEncode({
            'info': {'cover': 'poster.jpg', 'plot': 'Özet'},
            'episodes': {
              '2': [
                {
                  'id': 42,
                  'episode_num': 1,
                  'title': 'İkinci sezon',
                  'container_extension': 'mkv',
                  'info': {'duration_secs': 1800}
                }
              ]
            }
          })),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        ));
    try {
      final (detail, episodes) =
          await XtreamClient('https://example.test', 'user', 'pass', client: client)
              .seriesInfo('7');
      expect(detail.poster, 'poster.jpg');
      expect(episodes, hasLength(1));
      expect(episodes.single.season, 2);
      expect(episodes.single.extId, '42');
      expect(episodes.single.durationSecs, 1800);
    } finally {
      client.close();
    }
  });

  test('Xtream expiration reports exact date, remaining days, or unknown', () {
    final now = DateTime(2026, 12, 14, 23);
    final expiry = DateTime(2026, 12, 16, 8);
    final status = XtreamAccountStatus.fromUserInfo({
      'exp_date': expiry.millisecondsSinceEpoch ~/ 1000,
    });
    expect(status.remainingDays(now), 2);
    expect(status.summary(now), contains('2026-12-16'));
    expect(status.summary(now), contains('2 gün kaldı'));
    expect(
      XtreamAccountStatus.fromUserInfo({'exp_date': '0'}).summary(now),
      'Abonelik bitişi: Bilinmiyor',
    );
  });

  test('Media3 auto preference uses Android TV platform detection', () {
    expect(
      choosePlaybackEngine(
        preference: PlaybackEnginePreference.auto,
        isAndroid: true,
        isAndroidTv: true,
      ),
      PlaybackEngine.media3,
    );
    expect(
      choosePlaybackEngine(
        preference: PlaybackEnginePreference.auto,
        isAndroid: true,
        isAndroidTv: false,
      ),
      PlaybackEngine.libmpv,
    );
    expect(
      choosePlaybackEngine(
        preference: PlaybackEnginePreference.media3,
        isAndroid: false,
        isAndroidTv: true,
      ),
      PlaybackEngine.libmpv,
    );
    expect(
      choosePlaybackEngine(
        preference: PlaybackEnginePreference.libmpv,
        isAndroid: true,
        isAndroidTv: true,
      ),
      PlaybackEngine.libmpv,
    );
  });

  test('SmartPlay preferences scope to platform, device class, and media section', () {
    final appDb = AppDb.openAt(':memory:');
    try {
      final settings = SettingsStore(appDb);
      final tvLive = playbackPreferenceScope(
        platform: 'android',
        isTv: true,
        section: Section.live,
      );
      final phoneLive = playbackPreferenceScope(
        platform: 'android',
        isTv: false,
        section: Section.live,
      );
      settings.setPlaybackEngineFor(tvLive, PlaybackEnginePreference.media3);

      expect(settings.playbackEngineFor(tvLive), PlaybackEnginePreference.media3);
      expect(settings.playbackEngineFor(phoneLive), PlaybackEnginePreference.auto);
      expect(
        playbackPreferenceScope(
          platform: 'android',
          isTv: true,
          section: Section.movie,
        ),
        isNot(tvLive),
      );
    } finally {
      appDb.dispose();
    }
  });

  test('SmartPlay only falls back on a known Media3 decoder failure', () {
    expect(
      classifyMedia3Failure('MediaCodecVideoRenderer: DecoderInitializationException'),
      Media3FailureType.decoder,
    );
    expect(
      shouldFallbackToLibmpv('MediaCodecVideoRenderer: DecoderInitializationException'),
      isTrue,
    );
    expect(
      shouldFallbackToLibmpv('HttpDataSourceException: response code 403'),
      isFalse,
    );
    expect(shouldFallbackToLibmpv('Playback failed'), isFalse);
  });

  test('focus memory persists item and scroll position per browse scope', () {
    final appDb = AppDb.openAt(':memory:');
    try {
      final settings = SettingsStore(appDb);
      settings.rememberPosition('browse_1_live_category_7', itemId: 'channel-42', offset: 812.5);
      expect(settings.focusedItem('browse_1_live_category_7'), 'channel-42');
      expect(settings.scrollOffset('browse_1_live_category_7'), 812.5);
      expect(settings.focusedItem('browse_1_movie_category_7'), isNull);
    } finally {
      appDb.dispose();
    }
  });

  test('live preview requires a second activation of the same active channel for fullscreen', () {
    expect(
      shouldEnterLivePreviewFullscreen(
        previewItemId: 7,
        activatedItemId: 7,
        previewReadyOrLoading: true,
      ),
      isTrue,
    );
    expect(
      shouldEnterLivePreviewFullscreen(
        previewItemId: 7,
        activatedItemId: 8,
        previewReadyOrLoading: true,
      ),
      isFalse,
    );
    expect(
      shouldEnterLivePreviewFullscreen(
        previewItemId: 7,
        activatedItemId: 7,
        previewReadyOrLoading: false,
      ),
      isFalse,
    );
  });

  testWidgets('compact TV preview and channel list fit side by side or stacked',
      (tester) async {
    Future<void> checkLayout(Size size, {required bool horizontal}) async {
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: SizedBox.fromSize(
            size: size,
            child: const LivePreviewLayout(
              channels: ColoredBox(key: ValueKey('channels'), color: Colors.blue),
              preview: ColoredBox(key: ValueKey('preview'), color: Colors.black),
            ),
          ),
        ),
      ));
      final channels = tester.getRect(find.byKey(const ValueKey('channels')));
      final preview = tester.getRect(find.byKey(const ValueKey('preview')));
      expect(channels.width, greaterThan(0));
      expect(channels.height, greaterThan(0));
      expect(preview.width, greaterThan(0));
      expect(preview.height, greaterThan(0));
      if (horizontal) {
        expect(channels.right, lessThanOrEqualTo(preview.left));
      } else {
        expect(preview.bottom, lessThanOrEqualTo(channels.top));
      }
      expect(tester.takeException(), isNull);
    }

    await checkLayout(const Size(640, 300), horizontal: true);
    await checkLayout(const Size(360, 500), horizontal: false);
    await checkLayout(const Size(320, 100), horizontal: false);
  });

  test('queued seeks and resume are dropped after the source is replaced',
      () async {
    final queue = SerialSeekQueue();
    final epoch = PlaybackEpoch();
    var userGen = 0;
    final applied = <String>[];
    final gate = Completer<void>();

    Future<void> seek(String name) {
      userGen++;
      final e = epoch.value;
      return runUserSeek(
        queue: queue,
        cancelDeferredResume: () {},
        operation: () async {
          await gate.future;
          if (!epoch.isCurrent(e)) return;
          applied.add(name);
        },
      );
    }

    final slider = seek('old-slider');
    epoch.bump(); // next episode / same index reopened
    final fresh = seek('new');
    gate.complete();
    await Future.wait([slider, fresh]);
    expect(applied, ['new']);

    // in-flight resume superseded by a newer user seek
    final resumeGen = userGen;
    final resume = queue.run(() async {
      if (resumeGen != userGen) return;
      applied.add('resume');
    });
    userGen++;
    await resume;
    expect(applied, ['new']);
  });

  test('Media3 video diagnostics show unknown for missing fields', () {
    final full = Media3VideoDiagnostics.fromMap({
      'sampleMimeType': 'video/hevc',
      'codecs': 'hvc1.1.6.L93',
      'videoWidth': 1920,
      'videoHeight': 1080,
      'videoPixelRatio': 1.0,
      'decoderName': 'c2.test.hevc',
      'surfaceHandlesCropAndRotation': true,
    }).lines().join('\n');
    expect(full, contains('video/hevc / hvc1.1.6.L93'));
    expect(full, contains('c2.test.hevc'));
    expect(full, contains('1920 × 1080'));
    expect(full, contains('Yüzey üreticisi işliyor'));
    final empty = Media3VideoDiagnostics.fromMap({
      'videoPixelRatio': 0.0,
      'codecs': ' ',
    }).lines().join('\n');
    expect(empty, contains('Çözücü: Bilinmiyor'));
    expect(empty, contains('Yüzey üreticisi kırpma/döndürme: Bilinmiyor'));
    expect(empty, contains('Çözücü çıkışı/kırpma: Bilinmiyor'));
    expect(empty, isNot(contains('http')));
  });

  test('failed or unavailable user seek keeps unapplied resume protected',
      () async {
    final appDb = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(appDb);
      repo.saveProgress('k', 80000, 100000);
      final guard = ResumeProgressGuard()..arm(const Duration(seconds: 80));
      void save(Duration pos) {
        if (guard.allowsSave(pos)) {
          repo.saveProgress('k', pos.inMilliseconds, 100000);
        }
      }

      expect(await guard.releaseAfter(() async => false), isFalse);
      await expectLater(
        guard.releaseAfter(() async => throw StateError('seek failed')),
        throwsStateError,
      );
      save(const Duration(seconds: 2));
      expect(repo.progress('k')!.pos, 80000);

      expect(await guard.releaseAfter(() async => true), isTrue);
      save(const Duration(seconds: 30));
      expect(repo.progress('k')!.pos, 30000);
    } finally {
      appDb.dispose();
    }
  });

  test('failed relative seek reverts pending target so a retry is not skewed',
      () async {
    final previousPlatform = video_platform.VideoPlayerPlatform.instance;
    final platform = _SeekTestVideoPlayerPlatform();
    video_platform.VideoPlayerPlatform.instance = platform;
    final controller = media3.VideoPlayerController.networkUrl(
      Uri.parse('https://example.test/video.m3u8'),
    );
    addTearDown(() async {
      await controller.dispose();
      video_platform.VideoPlayerPlatform.instance = previousPlatform;
    });
    await controller.initialize();
    applyMedia3SeekableDuration(controller, const Duration(seconds: 90));
    Duration? pending;
    Future<Duration?> relative() => seekMedia3Relative(
          controller: controller,
          pendingTarget: () => pending,
          delta: const Duration(seconds: 10),
          isCurrent: () => true,
          onTarget: (t) => pending = t,
          refreshDuration: () async => const Duration(seconds: 90),
          onFailed: (previous) => pending = previous,
        );

    platform.failSeeks = true;
    await expectLater(relative(), throwsStateError);
    expect(pending, isNull);
    platform.failSeeks = false;
    expect(await relative(), const Duration(seconds: 10));
    expect(platform.seekTargets, [const Duration(seconds: 10)]);
  });

  testWidgets('discover shows five honest unavailable rows and no ranks',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: tamgaTheme(0),
      home: const DiscoverPage(),
    ));
    for (final p in discoverTurkeyPlatforms) {
      await tester.scrollUntilVisible(
          find.byKey(ValueKey('discover-empty-$p')), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.byKey(ValueKey('discover-empty-$p')), findsOneWidget);
    }
    expect(discoverTurkeyPlatforms, [
      'Amazon Prime Video TR',
      'Netflix TR',
      'HBO Max TR',
      'Disney+ TR',
      'Apple TV+ TR',
    ]);
    expect(find.text('Kullanılabilir değil'), findsWidgets);
    expect(find.byType(Chip), findsNothing);
  });

  testWidgets('cinema tile is focusable and activates on OK', (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      theme: tamgaTheme(0),
      home: Scaffold(
        body: CinemaTile(
            autofocus: true,
            icon: Icons.tv,
            label: 'Dizi',
            onTap: () => taps++),
      ),
    ));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('subtitle studio returns real track selection and off commands',
      (tester) async {
    const tracks = [
      Media3SubtitleTrack(
          groupIndex: 0,
          trackIndex: 0,
          label: 'Türkçe',
          language: 'tr',
          mimeType: 'text/vtt',
          selected: false),
      Media3SubtitleTrack(
          groupIndex: 1,
          trackIndex: 0,
          label: 'English',
          language: 'en',
          mimeType: 'application/x-subrip',
          selected: true),
    ];
    final names = media3SubtitleTrackDisplayNames(tracks);
    Future<String?> open(WidgetTester t, {bool external = false}) async {
      String? result;
      await t.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showDialog<String>(
              context: context,
              builder: (_) => SubtitleStudioDialog(
                tracks: tracks,
                displayNames: names,
                selectedTrackId: tracks[1].id,
                bridgeError: null,
                hasExternal: external,
                subtitlesEnabled: true,
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      return result;
    }

    await open(tester);
    expect(find.text('text/vtt'), findsOneWidget);
    expect(find.text('Harici altyazıyı kaldır'), findsNothing);
    await tester.tap(find.text('text/vtt'));
    await tester.pumpAndSettle();

    await open(tester);
    expect(find.text('Gömülü/HLS altyazıyı kapat'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('subtitle-off')));
    await tester.pumpAndSettle();
    expect(find.byType(SubtitleStudioDialog), findsNothing);

    expect(
        subtitlesAreOff(
            selectedTrackId: '1:0', hasExternal: false, subtitlesEnabled: true),
        isFalse);
    expect(
        subtitlesAreOff(
            selectedTrackId: null, hasExternal: false, subtitlesEnabled: true),
        isTrue);
    expect(
        subtitlesAreOff(
            selectedTrackId: null, hasExternal: true, subtitlesEnabled: true),
        isFalse);
    expect(
        subtitlesAreOff(
            selectedTrackId: null, hasExternal: true, subtitlesEnabled: false),
        isTrue);

    await open(tester, external: true);
    expect(find.text('Harici altyazıyı kaldır'), findsOneWidget);
    expect(find.text('Altyazı görünümü…'), findsOneWidget);
  });

  testWidgets('focused timeline: arrows adjust, OK applies once, Back cancels',
      (tester) async {
    final scrub = TimelineScrub();
    final seeks = <Duration>[];
    var changes = 0;
    var pokes = 0;
    late StateSetter rebuild;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          rebuild = setState;
          return RemoteTimeline(
            position: const Duration(seconds: 50),
            duration: const Duration(seconds: 100),
            scrub: scrub,
            onScrubChanged: () {
              changes++;
              rebuild(() {});
            },
            onSeek: seeks.add,
            onInteraction: () => pokes++,
          );
        }),
      ),
    ));
    final focusNode = Focus.of(tester.element(find.descendant(
        of: find.byType(RemoteTimeline), matching: find.byType(DecoratedBox))));
    focusNode.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(scrub.target, const Duration(seconds: 60));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(seeks, isEmpty);
    expect(scrub.target, const Duration(seconds: 70));
    expect(pokes, greaterThan(0));
    expect(changes, 2);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(scrub.isActive, isFalse);
    expect(seeks, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(scrub.target, const Duration(seconds: 40));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(seeks, [const Duration(seconds: 40)]);
    expect(scrub.isActive, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(seeks, hasLength(1));
  });

  testWidgets('controls auto-hide stays suspended while adjusting the timeline',
      (tester) async {
    expect(
      controlsHideSuspended(
          modalActive: false,
          adjustingSlider: false,
          scrubbing: true,
          pointersDown: false),
      isTrue,
    );
    expect(
      controlsHideSuspended(
          modalActive: false,
          adjustingSlider: false,
          scrubbing: false,
          pointersDown: false),
      isFalse,
    );
    var hides = 0;
    final timer = ControlsHideTimer(() => hides++);
    addTearDown(timer.cancel);
    timer.reset(
        suspended: controlsHideSuspended(
            modalActive: false,
            adjustingSlider: false,
            scrubbing: true,
            pointersDown: false));
    await tester.pump(const Duration(seconds: 30));
    expect(hides, 0);
  });

  test('timeline scrub adjusts target without seeking until committed', () {
    final scrub = TimelineScrub();
    expect(
        scrub.begin(
            position: const Duration(seconds: 50), duration: Duration.zero),
        isFalse);
    expect(scrub.isActive, isFalse);
    expect(
        scrub.begin(
            position: const Duration(seconds: 50),
            duration: const Duration(seconds: 100)),
        isTrue);
    expect(scrub.adjust(1), const Duration(seconds: 60));
    expect(scrub.adjust(1, repeatCount: 3), const Duration(seconds: 90));
    expect(scrub.adjust(1, repeatCount: 12), const Duration(seconds: 100));
    expect(scrub.adjust(-1), const Duration(seconds: 90));
    expect(scrub.commit(), const Duration(seconds: 90));
    expect(scrub.isActive, isFalse);

    scrub.begin(
        position: const Duration(seconds: 10),
        duration: const Duration(seconds: 100));
    scrub.adjust(1);
    scrub.cancel();
    expect(scrub.commit(), isNull);

    scrub.begin(
        position: const Duration(seconds: 10),
        duration: const Duration(seconds: 100));
    scrub.adjust(1);
    scrub.adjust(-1);
    expect(scrub.commit(), isNull); // unchanged: no needless seek
  });

  test('unapplied resume does not overwrite saved progress in SQLite', () {
    final appDb = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(appDb);
      repo.saveProgress('k', 80000, 100000);
      final guard = ResumeProgressGuard()..arm(const Duration(seconds: 80));
      void save(Duration pos) {
        if (guard.allowsSave(pos)) {
          repo.saveProgress('k', pos.inMilliseconds, 100000);
        }
      }

      save(const Duration(seconds: 3)); // timed out, late duration, exit
      expect(repo.progress('k')!.pos, 80000);
      guard.release(); // deliberate user seek
      save(const Duration(seconds: 5));
      expect(repo.progress('k')!.pos, 5000);

      guard.arm(const Duration(seconds: 50));
      save(const Duration(seconds: 51)); // real progress past saved point
      expect(repo.progress('k')!.pos, 51000);
    } finally {
      appDb.dispose();
    }
  });

  test('Continue keeps a series with a finished episode and an unwatched next one', () {
    final appDb = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(appDb);
      final ids = <int>[];
      for (final name in ['One', 'Two']) {
        appDb.execute('INSERT INTO servers(name,type) VALUES(?,?)',
            [name, SourceType.m3uUrl.name]);
        final server = appDb.lastInsertRowId;
        ids.add(server);
        appDb.execute(
            'INSERT INTO categories(server_id,section,ext_id,name) VALUES(?,?,?,?)',
            [server, Section.series.name, 'series', 'Series']);
        final cat = appDb.lastInsertRowId;
        for (var e = 1; e <= 2; e++) {
          appDb.execute(
              'INSERT INTO items(server_id,section,ext_id,category_id,name,name_norm,series_key,season_no,episode_no) '
              'VALUES(?,?,?,?,?,?,?,?,?)',
              [server, Section.series.name, 'e$e', cat, 'S S01E0$e', 's', 'sk', 1, e]);
        }
      }
      List<MediaItem> cont(int s) => repo
          .page(ListSpec(s, Section.series, ListKind.continueWatching), 0, 10);
      expect(cont(ids[0]), isEmpty);
      repo.saveProgress('${ids[0]}|series|e1', 3500000, 3600000);
      repo.markEpisodeWatched(ids[0], 'sk', 'e1');
      expect(cont(ids[0]), hasLength(1));
      expect(cont(ids[1]), isEmpty);
      repo.markEpisodeWatched(ids[0], 'sk', 'e2');
      expect(cont(ids[0]), isEmpty);

      // Unknown numbering is not treated as proven order.
      appDb.execute('UPDATE items SET episode_no=NULL WHERE server_id=?', [ids[1]]);
      repo.markEpisodeWatched(ids[1], 'sk', 'e1');
      expect(cont(ids[1]), isEmpty);
    } finally {
      appDb.dispose();
    }
  });

  test('nextEpisode returns the first existing unwatched ordered episode', () {
    final appDb = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(appDb);
      appDb.execute('INSERT INTO servers(name,type) VALUES(?,?)',
          ['One', SourceType.m3uUrl.name]);
      final server = appDb.lastInsertRowId;
      appDb.execute(
          'INSERT INTO categories(server_id,section,ext_id,name) VALUES(?,?,?,?)',
          [server, Section.series.name, 'series', 'Series']);
      final cat = appDb.lastInsertRowId;
      void add(String id, int? s, int? e) => appDb.execute(
          'INSERT INTO items(server_id,section,ext_id,category_id,name,name_norm,series_key,season_no,episode_no) '
          'VALUES(?,?,?,?,?,?,?,?,?)',
          [server, Section.series.name, id, cat, 'S $id', 's', 'sk', s, e]);
      add('e1', 1, 1);
      add('e2', 1, 2);
      add('e4', 1, 4); // e3 missing: next is the first that exists
      add('x', null, null); // unknown order is ignored
      MediaItem first() => MediaItem.fromRow(
          appDb.select('SELECT * FROM items WHERE ext_id=?', ['e1']).first);
      expect(repo.nextEpisode(first()), isNull); // nothing watched yet
      repo.markEpisodeWatched(server, 'sk', 'e1');
      expect(repo.nextEpisode(first())!.item.extId, 'e2');
      expect(repo.nextEpisode(first())!.label, 'S01E02');
      repo.markEpisodeWatched(server, 'sk', 'e2');
      expect(repo.nextEpisode(first())!.item.extId, 'e4');
      repo.markEpisodeWatched(server, 'sk', 'e4');
      expect(repo.nextEpisode(first()), isNull);
    } finally {
      appDb.dispose();
    }
  });

  test('Continue groups M3U episode progress and isolates providers', () {
    final appDb = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(appDb);
      int addServer(String name) {
        appDb.execute(
          'INSERT INTO servers(name,type) VALUES(?,?)',
          [name, SourceType.m3uUrl.name],
        );
        return appDb.lastInsertRowId;
      }

      final firstServer = addServer('One');
      final secondServer = addServer('Two');
      final categories = <int>[];
      for (final serverId in [firstServer, secondServer]) {
        appDb.execute(
          'INSERT INTO categories(server_id,section,ext_id,name) VALUES(?,?,?,?)',
          [serverId, Section.series.name, 'series', 'Series'],
        );
        categories.add(appDb.lastInsertRowId);
      }
      final servers = [firstServer, secondServer];
      for (var serverIndex = 0; serverIndex < servers.length; serverIndex++) {
        for (var index = 0; index < 2; index++) {
          appDb.execute(
            'INSERT INTO items(server_id,section,ext_id,category_id,name,name_norm,series_key,season_no,episode_no) '
            'VALUES(?,?,?,?,?,?,?,?,?)',
            [
              servers[serverIndex],
              Section.series.name,
              'episode-${index + 1}',
              categories[serverIndex],
              'Series S01E0${index + 1}',
              'series',
              'series-a',
              1,
              index + 1,
            ],
          );
        }
      }
      repo.saveProgress('$firstServer|series|episode-2', 60000, 3600000);

      final firstContinue = repo.page(
        ListSpec(firstServer, Section.series, ListKind.continueWatching),
        0,
        10,
      );
      final secondContinue = repo.page(
        ListSpec(secondServer, Section.series, ListKind.continueWatching),
        0,
        10,
      );
      expect(firstContinue, hasLength(1));
      expect(firstContinue.single.extId, 'episode-1');
      expect(secondContinue, isEmpty);
    } finally {
      appDb.dispose();
    }
  });

  test('category recent and local trends stay within their provider category',
      () {
    final appDb = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(appDb);
      appDb.execute(
        'INSERT INTO servers(name,type) VALUES(?,?)',
        ['Test', SourceType.m3uUrl.name],
      );
      final serverId = appDb.lastInsertRowId;
      appDb.execute(
        'INSERT INTO categories(server_id,section,ext_id,name) VALUES(?,?,?,?)',
        [serverId, Section.movie.name, 'movies-a', 'Movies A'],
      );
      final categoryA = appDb.lastInsertRowId;
      appDb.execute(
        'INSERT INTO categories(server_id,section,ext_id,name) VALUES(?,?,?,?)',
        [serverId, Section.movie.name, 'movies-b', 'Movies B'],
      );
      final categoryB = appDb.lastInsertRowId;

      void addItem({
        required String id,
        required int categoryId,
        required int added,
        required int plays,
      }) {
        appDb.execute(
          'INSERT INTO items(server_id,section,ext_id,category_id,name,name_norm,added_ts,play_count) '
          'VALUES(?,?,?,?,?,?,?,?)',
          [
            serverId,
            Section.movie.name,
            id,
            categoryId,
            id,
            id,
            added,
            plays,
          ],
        );
      }

      addItem(id: 'old', categoryId: categoryA, added: 1, plays: 1);
      addItem(id: 'recent', categoryId: categoryA, added: 2, plays: 2);
      addItem(id: 'other-category', categoryId: categoryB, added: 3, plays: 99);

      final recent = repo.page(
        ListSpec(serverId, Section.movie, ListKind.categoryRecent, categoryA),
        0,
        10,
      );
      final trends = repo.page(
        ListSpec(serverId, Section.movie, ListKind.categoryTrends, categoryA),
        0,
        10,
      );

      expect(recent.map((item) => item.extId), ['recent', 'old']);
      expect(trends.map((item) => item.extId), ['recent', 'old']);
    } finally {
      appDb.dispose();
    }
  });

  test('feature availability does not introduce payment gating', () {
    expect(
      FeatureRegistry.availability(TamgaFeature.media3Playback),
      FeatureAvailability.available,
    );
    expect(
      FeatureRegistry.availability(TamgaFeature.cloudSync),
      FeatureAvailability.available,
    );
    expect(
      FeatureRegistry.availability(TamgaFeature.streamRecording),
      FeatureAvailability.available,
    );
    expect(
      FeatureRegistry.availability(TamgaFeature.familyProfiles),
      FeatureAvailability.available,
    );
    expect(
      FeatureRegistry.availability(TamgaFeature.embeddedSubtitleSelection),
      FeatureAvailability.available,
    );
    expect(FeatureRegistry.paymentGatingEnabled, isFalse);
  });

  test('theme names and selected engine preference persist in SQLite', () {
    final appDb = AppDb.openAt(':memory:');
    try {
      final settings = SettingsStore(appDb);
      expect(tamgaPalettes.take(10).map((palette) => palette.name).toList(), [
        'Tamga Signature',
        'Obsidian',
        'Arctic Blue',
        'Emerald',
        'Royal Night',
        'Graphite Pro',
        'Copper',
        'Nordic Light',
        'Ocean Depth',
        'Cinema Red',
      ]);
      settings.write('theme_index', '9');
      settings.playbackEngine = PlaybackEnginePreference.media3;
      expect(settings.read('theme_index'), '9');
      expect(settings.playbackEngine, PlaybackEnginePreference.media3);
    } finally {
      appDb.dispose();
    }
  });

  test('subtitle appearance preferences persist and clamp unsupported positions', () {
    final appDb = AppDb.openAt(':memory:');
    try {
      final settings = SettingsStore(appDb);
      expect(settings.subStyle.box, isFalse);
      expect(settings.subStyle.position, 0);
      settings.subStyle = const SubStyle(
        color: 0xFFFFFF00,
        size: 44,
        box: true,
        backgroundOpacity: .35,
        outline: false,
        position: 2,
      );
      final restored = settings.subStyle;
      expect(restored.color, 0xFFFFFF00);
      expect(restored.size, 44);
      expect(restored.box, isTrue);
      expect(restored.backgroundOpacity, .35);
      expect(restored.outline, isFalse);
      expect(restored.position, 2);
      settings.write('sub_position', '9');
      expect(settings.subStyle.position, 2);
    } finally {
      appDb.dispose();
    }
  });

  testWidgets('a held TV confirm activates the long action without short activation',
      (tester) async {
    var activated = 0;
    var longActivated = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TamgaActionCard(
          autofocus: true,
          onActivate: () => activated++,
          onLongActivate: () => longActivated++,
          child: const Text('Poster'),
        ),
      ),
    ));
    await tester.pump();
    expect(activated, 0);
    expect(longActivated, 0);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 750));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(longActivated, 1);
    expect(activated, 0);
  });

  testWidgets('a short TV confirm activates a media card once', (tester) async {
    var activated = 0;
    var longActivated = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TamgaActionCard(
          autofocus: true,
          onActivate: () => activated++,
          onLongActivate: () => longActivated++,
          child: const Text('Poster'),
        ),
      ),
    ));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(activated, 1);
    expect(longActivated, 0);
  });

  testWidgets('releasing confirm after focus moves does not activate another card',
      (tester) async {
    var firstActivations = 0;
    var secondActivations = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          TamgaActionCard(
            autofocus: true,
            onActivate: () => firstActivations++,
            onLongActivate: () {},
            child: const Text('First card'),
          ),
          TamgaActionCard(
            onActivate: () => secondActivations++,
            onLongActivate: () {},
            child: const Text('Second card'),
          ),
        ]),
      ),
    ));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    final secondFocus = tester
        .widgetList<Focus>(find.ancestor(
          of: find.text('Second card'),
          matching: find.byType(Focus),
        ))
        .firstWhere((focus) => focus.focusNode?.debugLabel == 'tamga-media-card')
        .focusNode!;
    secondFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(firstActivations, 0);
    expect(secondActivations, 0);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(secondActivations, 1);
  });

  testWidgets('TV password editor does not reopen on the dialog confirm release',
      (tester) async {
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: ServerFormPage(
          detectTvMode: () async => true,
          server: const Server(
            id: 1,
            name: 'Provider',
            type: SourceType.xtream,
            url: 'https://example.test',
            username: 'test',
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final passwordFocus = tester
        .widgetList<Focus>(find.ancestor(
          of: find.text('Şifre'),
          matching: find.byType(Focus),
        ))
        .firstWhere((focus) =>
            focus.focusNode?.debugLabel?.startsWith('server-field-') ?? false)
        .focusNode!;
    passwordFocus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'new-password');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('••••••••'), findsOneWidget);
  });

  test('favorites and history persist without replacing item records', () {
    final appDb = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(appDb);
      appDb.execute(
        "INSERT INTO servers(name,type) VALUES('Test','m3uUrl')",
      );
      appDb.execute(
        "INSERT INTO categories(server_id,section,ext_id,name) VALUES(1,'movie','c','Movies')",
      );
      appDb.execute(
        "INSERT INTO items(server_id,section,ext_id,category_id,name,name_norm) "
        "VALUES(1,'movie','film-1',1,'Film','film')",
      );
      final item = MediaItem(
        id: 1,
        serverId: 1,
        section: Section.movie,
        extId: 'film-1',
        categoryId: 1,
        name: 'Film',
      );

      expect(repo.toggleFav(item), isTrue);
      expect(repo.isFav(item), isTrue);
      repo.addHistory(item);
      expect(appDb.select('SELECT COUNT(*) FROM history').single.columnAt(0), 1);
      expect(appDb.select('SELECT COUNT(*) FROM items').single.columnAt(0), 1);
      repo.markEpisodeWatched(1, 'series-1', 'episode-1');
      expect(repo.isEpisodeWatched(1, 'series-1', 'episode-1'), isTrue);
    } finally {
      appDb.dispose();
    }
  });

  test('catalog writer persists M3U headers for playback', () {
    final appDb = AppDb.openAt(':memory:');
    try {
      appDb.execute(
        "INSERT INTO servers(name,type) VALUES('Test','m3uUrl')",
      );
      final writer = CatalogWriter(appDb, 1);
      final categoryId = writer.category(Section.live, 'news', 'News');
      writer.item(
        Section.live,
        categoryId,
        'channel-1',
        'News',
        url: 'https://example.test/live.m3u8',
        httpHeaders: const {'Referer': 'https://example.test/'},
      );
      writer.dispose();
      final row = appDb.select('SELECT * FROM items').single;
      expect(MediaItem.fromRow(row).httpHeaders, {'Referer': 'https://example.test/'});
    } finally {
      appDb.dispose();
    }
  });

  test('version 2 database migration keeps items and adds headers and watch tables', () {
    final directory = Directory.systemTemp.createTempSync('tamga-db-migration-');
    final path = '${directory.path}/v2.db';
    final oldDb = sqlite3.open(path);
    oldDb.execute('''
      CREATE TABLE items(
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        section TEXT NOT NULL,
        series_key TEXT,
        season_no INTEGER,
        episode_no INTEGER,
        stream_url TEXT
      );
      INSERT INTO items(id,name,section,series_key,stream_url)
        VALUES(1,'Film','movie',NULL,'https://example.test/movie.mp4');
      PRAGMA user_version=2;
    ''');
    oldDb.dispose();

    final upgraded = AppDb.openAt(path);
    try {
      expect(upgraded.select('PRAGMA user_version').single.columnAt(0), 7);
      expect(upgraded.select('SELECT name FROM items WHERE id=1').single['name'], 'Film');
      expect(
        upgraded.select('PRAGMA table_info(items)').map((row) => row['name']),
        contains('headers_json'),
      );
      final tables = upgraded
          .select("SELECT name FROM sqlite_master WHERE type='table'")
          .map((row) => row['name'])
          .toList();
      expect(tables, contains('watched_episodes'));
      expect(tables, contains('profiles'));
      expect(tables, contains('dvr_recordings'));
      expect(tables, contains('dvr_schedules'));
    } finally {
      upgraded.dispose();
      directory.deleteSync(recursive: true);
    }
  });
  test('delayed Media3 subtitle responses are rejected after media change', () {
    final epoch = PlaybackEpoch();
    final a = Object(), b = Object();
    final e = epoch.value;
    expect(
        ownsMedia3Response(
            current: a, requested: a, epoch: epoch, requestedEpoch: e),
        isTrue);
    expect(
        ownsMedia3Response(
            current: b, requested: a, epoch: epoch, requestedEpoch: e),
        isFalse);
    epoch.bump();
    expect(
        ownsMedia3Response(
            current: a, requested: a, epoch: epoch, requestedEpoch: e),
        isFalse);
  });

  test('app version constants match V1.05 release', () {
    expect(kTamgaVersionName, '1.05');
    expect(kTamgaVersionCode, 26);
  });

  testWidgets('PlayerPage waits for TV video init, records history, and clears overlay cleanly on hide',
      (tester) async {
    final db = AppDb.openAt(':memory:');
    addTearDown(db.dispose);
    final repo = ContentRepo(db);
    final server = repo.saveServer(const Server(
      id: 0,
      name: 'Test',
      type: SourceType.m3uUrl,
      url: 'https://example.test/list.m3u',
    ));
    final writer = CatalogWriter(db, server.id);
    final catId = writer.category(Section.movie, 'movies', 'TR Film', index: 0);
    writer.item(Section.movie, catId, 'm1', 'Ultrawide Film',
        url: 'https://example.test/v.mp4');
    writer.dispose();
    final movie =
        repo.page(ListSpec(server.id, Section.movie, ListKind.category, catId), 0, 1).single;

    final previousPlatform = video_platform.VideoPlayerPlatform.instance;
    final platform = _SeekTestVideoPlayerPlatform()
      ..duration = const Duration(seconds: 120);
    video_platform.VideoPlayerPlatform.instance = platform;
    addTearDown(
      () => video_platform.VideoPlayerPlatform.instance = previousPlatform,
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('com.tamga.play/media3_playback');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'setDisplayAspectMode') return null;
      return 120000;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(ProviderScope(
      overrides: [
        repoProvider.overrideWithValue(repo),
        settingsProvider.overrideWithValue(SettingsStore(db)),
      ],
      child: MaterialApp(
        home: PlayerPage(
          queue: ListQueue([
            PlayEntry(
              title: movie.name,
              url: 'https://example.test/v.mp4',
              item: movie,
              progressKey: progressKeyFor(movie),
            ),
          ]),
          index: 0,
          debugEngine: PlaybackEngine.media3,
          debugTvProbe: _alwaysTvProbe,
        ),
      ),
    ));
    // First frame before Media3 initializes + 2 post-frame callbacks: overlay must stay hidden on TV.
    await tester.pump();
    expect(find.byKey(const Key('player-black-backdrop')), findsOneWidget);
    expect(find.byIcon(Icons.info_outline), findsNothing);

    await tester.pumpAndSettle();

    expect(find.byKey(const Key('player-black-backdrop')), findsOneWidget);
    expect(find.byIcon(Icons.info_outline), findsOneWidget);
    expect(calls, contains('setDisplayAspectMode'));
    expect(
      repo.page(ListSpec(server.id, Section.movie, ListKind.continueWatching), 0, 10)
          .map((e) => e.extId),
      ['m1'],
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('player-black-backdrop')), findsOneWidget);
    expect(find.byIcon(Icons.info_outline), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('Unified continueWatching covers movies, Xtream series, and M3U series with cleanup', () {
    final db = AppDb.openAt(':memory:');
    try {
      final repo = ContentRepo(db);
      final server = repo.saveServer(const Server(
        id: 0,
        name: 'Unified',
        type: SourceType.m3uUrl,
        url: 'https://example.test/list.m3u',
      ));
      final w = CatalogWriter(db, server.id);
      final movieCat = w.category(Section.movie, 'mc', 'TR Film', index: 0);
      final seriesCat = w.category(Section.series, 'sc', 'TR Dizi', index: 0);
      w.item(Section.movie, movieCat, 'mov1', 'Film Bir', url: 'https://example.test/m1.mp4');
      w.item(Section.series, seriesCat, 'xt1', 'Xtream Dizi'); // no url -> ungrouped card
      w.item(Section.series, seriesCat, 'ep1', 'Dizi M S01E01', url: 'https://example.test/e1.mp4');
      w.item(Section.series, seriesCat, 'ep2', 'Dizi M S01E02', url: 'https://example.test/e2.mp4');
      w.dispose();

      final movie = repo.page(ListSpec(server.id, Section.movie, ListKind.category, movieCat), 0, 5).single;
      final seriesCards = repo.page(ListSpec(server.id, Section.series, ListKind.category, seriesCat), 0, 10);
      final xtSeries = seriesCards.firstWhere((e) => e.extId == 'xt1');
      final m3uRep = seriesCards.firstWhere((e) => e.extId == 'ep1');
      final m3uEp2 = repo.seriesEpisodes(m3uRep)[1];

      // History alone puts movies and series into continueWatching immediately.
      repo.addHistory(movie);
      repo.addHistory(xtSeries, epTitle: 'S1 B1');
      repo.addHistory(m3uEp2, epTitle: 'S1 B2');

      final movieCW = repo.page(ListSpec(server.id, Section.movie, ListKind.continueWatching), 0, 10);
      expect(movieCW.map((e) => e.extId), ['mov1']);

      final seriesCW = repo.page(ListSpec(server.id, Section.series, ListKind.continueWatching), 0, 10);
      expect(seriesCW.map((e) => e.extId).toSet(), {'xt1', 'ep1'});

      // Progress across Xtream episode key & M3U sibling episode resolves via itemProgress.
      repo.saveProgress('${server.id}|series|xt1|9001', 12000, 100000);
      repo.saveProgress('${server.id}|series|ep2', 25000, 100000);
      expect(repo.itemProgress(xtSeries)?.pos, 12000);
      expect(repo.itemProgress(m3uRep)?.pos, 25000);

      // nextEpisode matches legacy 'categoryId:seriesKey' entries too.
      final sKey = repo.seriesKey(m3uRep.id)!;
      repo.markEpisodeWatched(server.id, '${m3uRep.categoryId}:$sKey', m3uRep.extId);
      expect(repo.nextEpisode(m3uRep)?.item.extId, 'ep2');

      // removeFromList clears history, progress, and watched_episodes cleanly.
      repo.removeFromList(ListKind.continueWatching, [m3uRep]);
      expect(
        repo.page(ListSpec(server.id, Section.series, ListKind.continueWatching), 0, 10)
            .map((e) => e.extId),
        ['xt1'],
      );
      expect(repo.itemProgress(m3uRep), isNull);

      // clearList empties remaining section items across all tables.
      repo.clearList(ListSpec(server.id, Section.series, ListKind.continueWatching));
      expect(repo.count(ListSpec(server.id, Section.series, ListKind.continueWatching)), 0);
      expect(repo.itemProgress(xtSeries), isNull);
    } finally {
      db.dispose();
    }
  });

}

Future<bool> _alwaysTvProbe() async => true;

class _SeekTestVideoPlayerPlatform extends video_platform.VideoPlayerPlatform {
  final seekTargets = <Duration>[];
  bool failSeeks = false;
  Duration duration = Duration.zero;

  @override
  Widget buildView(int playerId) => const SizedBox.expand();

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(
    video_platform.VideoCreationOptions options,
  ) async =>
      1;

  @override
  Stream<video_platform.VideoEvent> videoEventsFor(int playerId) =>
      Stream.value(video_platform.VideoEvent(
        eventType: video_platform.VideoEventType.initialized,
        duration: duration,
        size: const Size(1920, 1080),
      ));

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    if (failSeeks) throw StateError('seek failed');
    seekTargets.add(position);
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Future<void> dispose(int playerId) async {}
}
