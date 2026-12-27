import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../data/content_repository.dart';
import '../common/widgets.dart';
import '../home/home_page.dart';
import 'server_form_page.dart';

/// Birden fazla kayıtlı sunucu varken açılışta gelen sunucu seçim ekranı.
class ServerSelectPage extends ConsumerStatefulWidget {
  const ServerSelectPage({super.key, this.selectionOnly = false});
  final bool selectionOnly;
  @override
  ConsumerState<ServerSelectPage> createState() => _State();
}

class _State extends ConsumerState<ServerSelectPage> {
  Future<void> _edit([Server? s]) async {
    final repo = ref.read(repoProvider);
    if (s == null && repo.servers().where((e) => e.id > 0).length >= ContentRepo.maxServers) {
      snack(context, 'En fazla ${ContentRepo.maxServers} sunucu eklenebilir.');
      return;
    }
    await Navigator.push(context,
        MaterialPageRoute<Server?>(builder: (_) => ServerFormPage(server: s)));
    if (mounted) setState(() {});
  }

  Future<void> _delete(Server s) async {
    if (!await confirm(context, '"${s.name}" ve ona ait favori/geçmiş silinsin mi?')) return;
    final repo = ref.read(repoProvider)..deleteServer(s.id);
    if (!mounted) return;
    if (repo.servers().isEmpty) {
      Navigator.pushReplacement(context,
          MaterialPageRoute<void>(builder: (_) => const ServerFormPage(firstRun: true)));
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final servers = ref.read(repoProvider).servers();
    return Scaffold(
      appBar: AppBar(title: const Text('Sunucu seçin'), actions: [
        IconButton(tooltip: 'Sunucu ekle', icon: const Icon(Icons.add), onPressed: () => _edit()),
      ]),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          for (final s in servers)
            Card(
              child: ListTile(
                autofocus: s == servers.first,
                leading: Icon(s.type == SourceType.xtream ? Icons.cloud_outlined : Icons.playlist_play),
                title: Text(s.name),
                subtitle: Text(s.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () {
                  if (widget.selectionOnly) {
                    ref.read(settingsProvider).write('last_server_id', '${s.id}');
                    Navigator.pop(context, s);
                  } else {
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(builder: (_) => HomePage(server: s)),
                    );
                  }
                },
                trailing: s.id < 0
                    ? null
                    : Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(tooltip: 'Düzenle', icon: const Icon(Icons.edit_outlined), onPressed: () => _edit(s)),
                        IconButton(tooltip: 'Sil', icon: const Icon(Icons.delete_outline), onPressed: () => _delete(s)),
                      ]),
              ),
            ),
        ],
      ),
    );
  }
}
