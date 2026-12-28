import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../common/cinema.dart';
import '../common/pin_dialog.dart';
import '../diagnostics/connection_diagnostics_page.dart';
import '../servers/server_form_page.dart';
import '../servers/server_select_page.dart';
import '../settings/family_profiles_page.dart';
import '../settings/settings_page.dart';
import 'home_page.dart';

class LaunchHomePage extends ConsumerStatefulWidget {
  const LaunchHomePage({super.key});

  @override
  ConsumerState<LaunchHomePage> createState() => _LaunchHomePageState();
}

class _LaunchHomePageState extends ConsumerState<LaunchHomePage> {
  int? _selectedServerId;

  @override
  void initState() {
    super.initState();
    final servers = ref.read(repoProvider).servers();
    _selectedServerId = _resolveServerId(
      servers,
      int.tryParse(ref.read(settingsProvider).read('last_server_id') ?? ''),
    );
  }

  int? _resolveServerId(List<Server> servers, int? preferred) {
    for (final server in servers) {
      if (server.id == preferred) return server.id;
    }
    return servers.isEmpty ? null : servers.first.id;
  }

  Future<void> _manageServers() async {
    await Navigator.push<Server?>(
      context,
      MaterialPageRoute<Server?>(
        builder: (_) => const ServerSelectPage(selectionOnly: true),
      ),
    );
    if (!mounted) return;
    final servers = ref.read(repoProvider).servers();
    final last = int.tryParse(ref.read(settingsProvider).read('last_server_id') ?? '');
    setState(() => _selectedServerId = _resolveServerId(servers, last));
  }

  Future<void> _addServer() async {
    final server = await Navigator.push<Server?>(
      context,
      MaterialPageRoute<Server?>(builder: (_) => const ServerFormPage()),
    );
    if (!mounted || server == null) return;
    ref.read(settingsProvider).write('last_server_id', '${server.id}');
    setState(() => _selectedServerId = server.id);
  }

  Future<void> _openProfiles() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(builder: (_) => const FamilyProfilesPage()),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openSettings() async {
    if (!await askPin(context, ref.read(pinProvider), title: 'Ayarlar için PIN')) return;
    if (mounted) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final servers = ref.read(repoProvider).servers();
    Server? selected;
    for (final server in servers) {
      if (server.id == _selectedServerId) {
        selected = server;
        break;
      }
    }
    final activeServer = selected;
    final profile = ref.read(repoProvider).activeProfile();
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: const Text('Tamga Player'),
        actions: [
          TextButton.icon(
            onPressed: _openProfiles,
            icon: Icon(
              profile.kidsRestricted ? Icons.child_care : Icons.person_outline,
            ),
            label: Text(profile.name),
          ),
          IconButton(
            tooltip: 'Ayarlar',
            icon: const Icon(Icons.settings_outlined),
            onPressed: _openSettings,
          ),
        ],
      ),
      body: CinemaBackdrop(
       child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(24),
            shrinkWrap: true,
            children: [
              Icon(Icons.play_circle_fill,
                  size: 72, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 8),
              Text(
                'Tamga Player',
                style: Theme.of(context)
                    .textTheme
                    .headlineMedium
                    ?.copyWith(fontWeight: FontWeight.w800),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              if (servers.isNotEmpty)
                DropdownButtonFormField<int>(
                  value: selected?.id,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'İçerik sağlayıcısı',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final server in servers)
                      DropdownMenuItem(
                        value: server.id,
                        child: Text(server.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (id) {
                    if (id != null) {
                      ref.read(settingsProvider).write('last_server_id', '$id');
                      setState(() => _selectedServerId = id);
                    }
                  },
                )
              else
                const Card(
                  child: ListTile(
                    leading: Icon(Icons.info_outline),
                    title: Text('Henüz sağlayıcı eklenmedi'),
                    subtitle: Text('Başlamak için bir Xtream veya M3U kaynağı ekleyin.'),
                  ),
                ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: activeServer == null
                    ? null
                    : () {
                        ref.read(settingsProvider).write('last_server_id', '${activeServer.id}');
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => HomePage(server: activeServer),
                          ),
                        );
                      },
                icon: const Icon(Icons.play_arrow),
                label: const Text('İçeriği aç'),
              ),
              OutlinedButton.icon(
                onPressed: _manageServers,
                icon: const Icon(Icons.dns_outlined),
                label: const Text('Sağlayıcıları yönet / seç'),
              ),
              OutlinedButton.icon(
                onPressed: _addServer,
                icon: const Icon(Icons.add),
                label: const Text('Sağlayıcı ekle'),
              ),
              OutlinedButton.icon(
                onPressed: activeServer == null
                    ? null
                    : () => Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => ConnectionDiagnosticsPage(
                              server: activeServer,
                              repo: ref.read(repoProvider),
                            ),
                          ),
                        ),
                icon: const Icon(Icons.speed),
                label: const Text('Bağlantı testi'),
              ),
              OutlinedButton.icon(
                onPressed: _openSettings,
                icon: const Icon(Icons.settings_outlined),
                label: const Text('Ayarlar'),
              ),
              if (Platform.isAndroid)
                TextButton.icon(
                  onPressed: SystemNavigator.pop,
                  icon: const Icon(Icons.exit_to_app),
                  label: const Text('Uygulamadan çık'),
                ),
            ],
          ),
        ),
       ),
      ),
    );
  }
}
