import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import '../core/tamga_themes.dart';
import '../core/util/back_key_latch.dart';
import '../features/home/launch_home_page.dart';

class IptvApp extends ConsumerStatefulWidget {
  const IptvApp({super.key});
  @override
  ConsumerState<IptvApp> createState() => _IptvAppState();
}
class _IptvAppState extends ConsumerState<IptvApp> {
  final _backKeyRepeatGuard = BackKeyRepeatGuard();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_backKeyRepeatGuard.handle);
    final saved = int.tryParse(ref.read(settingsProvider).read('theme_index') ?? '0') ?? 0;
    tamgaThemeIndex.value = saved.clamp(0, tamgaPalettes.length - 1).toInt();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_backKeyRepeatGuard.handle);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: tamgaThemeIndex,
    builder: (context, selected, _) => MaterialApp(
      title: 'Tamga Play',
      debugShowCheckedModeBanner: false,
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
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context,
          Animation<double> animation, Animation<double> secondaryAnimation, Widget child) =>
      child;
}

/// Açılış ekranı: sağlayıcı seçimi, ekleme, bağlantı testi ve ayarlara erişim.
class StartupGate extends ConsumerWidget {
  const StartupGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => const LaunchHomePage();
}

/// Branded opening screen; transitions to the existing server startup gate.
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
      if (mounted) Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => const StartupGate()));
    });
  }
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF101923),
    body: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
      Image.asset('assets/tamga_brand.jpg', width: 260, height: 260),
      const SizedBox(height: 12),
      const Text('Tamga Play', style: TextStyle(fontSize: 27, fontWeight: FontWeight.bold)),
    ])),
  );
}
