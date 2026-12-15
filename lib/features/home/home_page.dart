import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/tamga_ui_tokens.dart';
import '../browse/browse_page.dart';
import '../diagnostics/connection_diagnostics_page.dart';
import '../common/pin_dialog.dart';
import '../common/sync_ui.dart';
import '../epg/epg_page.dart';
import '../search/search_page.dart';
import '../servers/server_select_page.dart';
import '../settings/settings_page.dart';

/// Ana menü: Canlı TV, Dizi, Film, Yayın Rehberi, Yerel Medya.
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
      (Icons.event_note, 'Yayın Rehberi', () => go(EpgPage(server: server))),
      (Icons.folder_open, 'Yerel Medya',
          () => go(const BrowsePage(server: Server.local, section: Section.local))),
      (
        Icons.star_border,
        'Canlı favorileri',
        () => go(BrowsePage(
              server: server,
              section: Section.live,
              initialListKind: ListKind.favorites,
            ))
      ),
      (
        Icons.movie_outlined,
        'Film favorileri',
        () => go(BrowsePage(
              server: server,
              section: Section.movie,
              initialListKind: ListKind.favorites,
            ))
      ),
      (
        Icons.tv,
        'Dizi favorileri',
        () => go(BrowsePage(
              server: server,
              section: Section.series,
              initialListKind: ListKind.favorites,
            ))
      ),
      (
        Icons.speed,
        'Bağlantı tanılama',
        () => go(ConnectionDiagnosticsPage(server: server, repo: repo))
      ),
      if (Platform.isAndroid)
        (Icons.exit_to_app, 'Uygulamadan çık', () => SystemNavigator.pop()),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text('Tamga Play • ${server.name}'),
        actions: [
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
      body: GridView.extent(
        maxCrossAxisExtent: 220,
        padding: const EdgeInsets.all(16),
        mainAxisSpacing: TamgaUiTokens.gridSpacing,
        crossAxisSpacing: TamgaUiTokens.gridSpacing,
        children: [
          for (var i = 0; i < tiles.length; i++)
            Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                autofocus: i == 0,
                focusColor: Theme.of(context).colorScheme.primary.withValues(alpha: .24),
                borderRadius: BorderRadius.circular(TamgaUiTokens.cardRadius),
                onTap: tiles[i].$3,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(tiles[i].$1, size: 44),
                    const SizedBox(height: 10),
                    Flexible(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          tiles[i].$2,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
