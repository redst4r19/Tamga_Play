import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/app_updater.dart';
import '../core/models.dart';
import '../core/providers.dart';
import '../core/screen_keep_alive.dart';
import '../core/screensaver_controller.dart';
import '../core/tamga_themes.dart';
import '../core/tamga_ui_tokens.dart';
import '../core/util/back_key_latch.dart';
import '../features/detail/detail_page.dart';
import '../features/home/launch_home_page.dart';
import '../features/screensaver/screensaver_page.dart';

/// Ayarlar ekranından bekleme süresi değiştiğinde idle zamanlayıcısını yeniler.
VoidCallback? tamgaRefreshScreensaverTimer;

/// Ayarlar ekranından TR Film & Dizi Ekran Koruyucusunu anında önizler.
Future<void> launchTamgaScreensaverPreview(
  BuildContext context,
  WidgetRef ref,
) async {
  final repo = ref.read(repoProvider);
  final settings = ref.read(settingsProvider);
  final servers = repo.servers();
  final lastId = int.tryParse(settings.read('last_server_id') ?? '');
  Server? active;
  for (final s in servers) {
    if (s.id == lastId) {
      active = s;
      break;
    }
  }
  active ??= servers.isEmpty ? null : servers.first;
  final entries = active == null
      ? const <ScreensaverEntry>[]
      : repo.screensaverShowcaseTr(active.id, limit: 30);

  final picked = await Navigator.of(context).push<MediaItem?>(
    MaterialPageRoute<MediaItem?>(
      builder: (_) => TamgaScreensaverPage(entries: entries, server: active),
    ),
  );
  if (picked != null && active != null && context.mounted) {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(server: active!, item: picked),
      ),
    );
  }
}

class IptvApp extends ConsumerStatefulWidget {
  const IptvApp({super.key});
  @override
  ConsumerState<IptvApp> createState() => _IptvAppState();
}

class _IptvAppState extends ConsumerState<IptvApp> with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  late final TamgaIdleController _idle;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final repo = ref.read(repoProvider);
    final profile = repo.activeProfile();
    tamgaActiveProfileId.value = profile.id;
    final saved = int.tryParse(ref.read(settingsProvider).read('theme_index') ?? '') ??
        profile.themeIndex;
    tamgaThemeIndex.value = saved.clamp(0, tamgaPalettes.length - 1).toInt();

    _idle = TamgaIdleController(
      keepAlive: TamgaScreenKeepAlive.instance,
      idleMinutesProvider: () => ref.read(settingsProvider).screensaverMinutes,
      onTriggerScreensaver: () => unawaited(_openScreensaver()),
    );
    tamgaRefreshScreensaverTimer = _idle.refreshTimeout;
    HardwareKeyboard.instance.addHandler(_onGlobalHardwareKey);
    _idle.start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onGlobalHardwareKey);
    if (identical(tamgaRefreshScreensaverTimer, _idle.refreshTimeout)) {
      tamgaRefreshScreensaverTimer = null;
    }
    _idle.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _idle.setAppResumed(state == AppLifecycleState.resumed);
  }

  bool _onGlobalHardwareKey(KeyEvent event) {
    if (event is KeyDownEvent) {
      _idle.recordActivity();
    }
    return false;
  }

  Future<void> _openScreensaver() async {
    final nav = _navKey.currentState;
    if (nav == null || !mounted || TamgaScreenKeepAlive.instance.isPlaybackActive) {
      _idle.markScreensaverOpen(false);
      return;
    }
    final repo = ref.read(repoProvider);
    final settings = ref.read(settingsProvider);
    final servers = repo.servers();
    final lastId = int.tryParse(settings.read('last_server_id') ?? '');
    Server? active;
    for (final s in servers) {
      if (s.id == lastId) {
        active = s;
        break;
      }
    }
    active ??= servers.isEmpty ? null : servers.first;
    final entries = active == null
        ? const <ScreensaverEntry>[]
        : repo.screensaverShowcaseTr(active.id, limit: 30);

    try {
      final picked = await nav.push<MediaItem?>(
        MaterialPageRoute<MediaItem?>(
          builder: (_) => TamgaScreensaverPage(entries: entries, server: active),
        ),
      );
      if (picked != null && active != null && mounted) {
        unawaited(nav.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => DetailPage(server: active!, item: picked),
          ),
        ));
      }
    } finally {
      _idle.markScreensaverOpen(false);
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: tamgaThemeIndex,
        builder: (context, selected, _) => MaterialApp(
          navigatorKey: _navKey,
          title: 'Tamga Player',
          debugShowCheckedModeBanner: false,
          builder: (context, child) => Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _idle.recordActivity(),
            onPointerMove: (_) => _idle.recordActivity(),
            onPointerSignal: (_) => _idle.recordActivity(),
            child: BackKeyRepeatScope(child: child!),
          ),
          theme: tamgaTheme(selected).copyWith(
            pageTransitionsTheme: const PageTransitionsTheme(builders: {
              TargetPlatform.android: _NoTransition(),
              TargetPlatform.iOS: _NoTransition(),
              TargetPlatform.windows: _NoTransition(),
              TargetPlatform.linux: _NoTransition(),
              TargetPlatform.macOS: _NoTransition(),
            }),
          ),
          home: const TamgaSplash(),
        ),
      );
}

class _NoTransition extends PageTransitionsBuilder {
  const _NoTransition();
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      child;
}

/// Açılış ekranı: sağlayıcı seçimi, ekleme, bağlantı testi ve ayarlara erişim.
class StartupGate extends ConsumerWidget {
  const StartupGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => const LaunchHomePage();
}

/// Atmosferik bütünleşik açılış ekranı: düşük opaklıklı flu amblem zemini +
/// geometrik Tamga damga halkaları + parlayan bütünleşik logo.
class TamgaSplash extends StatefulWidget {
  const TamgaSplash({super.key});
  @override
  State<TamgaSplash> createState() => _TamgaSplashState();
}

class _TamgaSplashState extends State<TamgaSplash> {
  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(milliseconds: 1100), () {
      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(builder: (_) => const StartupGate()),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = currentTamgaPalette();
    final accent = palette.accent;
    final secondary = palette.effectiveSecondary;
    return Scaffold(
      backgroundColor: palette.light ? TamgaUiTokens.obsidianBg : palette.background,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Arka planda düşük opaklıklı flu büyütülmüş Tamga amblemi
          Opacity(
            opacity: 0.22,
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
              child: Image.asset(
                'assets/tamga_brand.jpg',
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
          ),
          // Tema renkleriyle uyumlu koyu radyal atmosfer
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment.center,
                radius: 1.05,
                colors: [
                  accent.withValues(alpha: .16),
                  secondary.withValues(alpha: .10),
                  TamgaUiTokens.obsidianBg.withValues(alpha: .94),
                ],
                stops: const [0.0, 0.45, 1.0],
              ),
            ),
          ),
          // İnce geometrik Tamga damga motif halkası
          IgnorePointer(
            child: CustomPaint(
              painter: _TamgaSplashMotifPainter(accent: accent, secondary: secondary),
            ),
          ),
          // Bütünleşik merkez amblem ve başlık
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 196,
                  height: 196,
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        accent.withValues(alpha: .65),
                        secondary.withValues(alpha: .45),
                      ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: accent.withValues(alpha: .35),
                        blurRadius: 36,
                        spreadRadius: 4,
                      ),
                    ],
                  ),
                  child: ClipOval(
                    child: Image.asset(
                      'assets/tamga_brand.jpg',
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Icon(
                        Icons.play_circle_fill,
                        size: 96,
                        color: accent,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  'TAMGA PLAYER',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 4,
                    color: TamgaUiTokens.textPrimary,
                    shadows: [
                      Shadow(
                        color: accent.withValues(alpha: .45),
                        blurRadius: 18,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'V$kTamgaVersionName',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2.5,
                    color: accent.withValues(alpha: .85),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TamgaSplashMotifPainter extends CustomPainter {
  const _TamgaSplashMotifPainter({required this.accent, required this.secondary});
  final Color accent;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2 - 20);
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = accent.withValues(alpha: .16);
    final outerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = secondary.withValues(alpha: .12);

    canvas.drawCircle(center, 140, ringPaint);
    canvas.drawCircle(center, 200, outerPaint);

    // 4 köşeli minimalist Tamga elmas çizgisi
    final r = 170.0;
    final path = Path()
      ..moveTo(center.dx, center.dy - r)
      ..lineTo(center.dx + r, center.dy)
      ..lineTo(center.dx, center.dy + r)
      ..lineTo(center.dx - r, center.dy)
      ..close();
    canvas.drawPath(path, ringPaint);
  }

  @override
  bool shouldRepaint(covariant _TamgaSplashMotifPainter old) =>
      old.accent != accent || old.secondary != secondary;
}
