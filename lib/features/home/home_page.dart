import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/tamga_ui_tokens.dart';
import '../browse/browse_page.dart';
import '../common/cinema.dart';
import '../common/pin_dialog.dart';
import '../common/sync_ui.dart';
import '../diagnostics/connection_diagnostics_page.dart';
import '../discover/discover_page.dart';
import '../dvr/recordings_page.dart';
import '../search/search_page.dart';
import '../servers/server_select_page.dart';
import '../settings/family_profiles_page.dart';
import '../settings/settings_page.dart';

/// Sadeleştirilmiş ana menü: Canlı TV, Dizi, Film, Tamga Keşfet, Yerel Medya, Bağlantı Tanılama.
class HomePage extends ConsumerWidget {
  const HomePage({super.key, required this.server});
  final Server server;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (server.id > 0) {
      final settings = ref.read(settingsProvider);
      if (settings.read('last_server_id') != '${server.id}') {
        settings.write('last_server_id', '${server.id}');
      }
    }
    void go(Widget page) =>
        Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
    final repo = ref.read(repoProvider);

    final tiles = <(IconData, String, VoidCallback)>[
      (Icons.live_tv, 'Canlı TV', () => go(BrowsePage(server: server, section: Section.live))),
      (Icons.tv, 'Dizi', () => go(BrowsePage(server: server, section: Section.series))),
      (Icons.movie_outlined, 'Film', () => go(BrowsePage(server: server, section: Section.movie))),
      (Icons.explore_outlined, 'Tamga Keşfet', () => go(DiscoverPage(server: server, repo: repo))),
      (
        Icons.folder_open,
        'Yerel Medya',
        () => go(const BrowsePage(server: Server.local, section: Section.local)),
      ),
      (
        Icons.speed,
        'Bağlantı tanılama',
        () => go(ConnectionDiagnosticsPage(server: server, repo: repo)),
      ),
    ];

    return ValueListenableBuilder<int>(
      valueListenable: tamgaActiveProfileId,
      builder: (context, _, __) {
        final profile = repo.activeProfile();
        return Scaffold(
          appBar: AppBar(
            title: Text('Tamga Player • ${server.name}'),
            actions: [
              TextButton.icon(
                onPressed: () => go(const FamilyProfilesPage()),
                icon: Icon(
                  profile.kidsRestricted ? Icons.child_care : Icons.person_outline,
                ),
                label: Text(profile.name),
              ),
              IconButton(
                tooltip: 'Kayıtlar',
                icon: const Icon(Icons.video_library_outlined),
                onPressed: () => go(const RecordingsPage()),
              ),
              IconButton(
                tooltip: 'Ara',
                icon: const Icon(Icons.search),
                onPressed: () => go(SearchPage(server: server)),
              ),
              IconButton(
                tooltip: 'Listeyi yenile',
                icon: const Icon(Icons.sync),
                onPressed: () => syncWithDialog(context, ref, server),
              ),
              IconButton(
                tooltip: 'Sunucular',
                icon: const Icon(Icons.dns_outlined),
                onPressed: () => Navigator.pushReplacement(
                    context, MaterialPageRoute<void>(builder: (_) => const ServerSelectPage())),
              ),
              IconButton(
                tooltip: 'Ayarlar',
                icon: const Icon(Icons.settings_outlined),
                onPressed: () async {
                  // Ayarlar PIN ile korunabilir.
                  if (await askPin(context, ref.read(pinProvider), title: 'Ayarlar için PIN')) {
                    if (context.mounted) go(const SettingsPage());
                  }
                },
              ),
            ],
          ),
          extendBodyBehindAppBar: true,
          body: CinemaBackdrop(
            child: SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1020),
                  child: GridView.extent(
                    maxCrossAxisExtent: 280,
                    padding: const EdgeInsets.all(20),
                    mainAxisSpacing: TamgaUiTokens.gridSpacing + 4,
                    crossAxisSpacing: TamgaUiTokens.gridSpacing + 4,
                    children: [
                      for (var i = 0; i < tiles.length; i++)
                        CinemaTile(
                          autofocus: i == 0,
                          icon: tiles[i].$1,
                          label: tiles[i].$2,
                          onTap: tiles[i].$3,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
