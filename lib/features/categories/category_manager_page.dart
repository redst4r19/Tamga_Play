import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../common/pin_dialog.dart';
import '../common/widgets.dart';

/// Kategori yönetimi: sürükle-bırak sıralama (kalıcı), tek tek/toplu silme (gizleme),
/// gizlenenleri geri getirme, PIN kilidi.
class CategoryManagerPage extends ConsumerStatefulWidget {
  const CategoryManagerPage({super.key, required this.server, required this.section});
  final Server server;
  final Section section;
  @override
  ConsumerState<CategoryManagerPage> createState() => _State();
}

class _State extends ConsumerState<CategoryManagerPage> {
  late final repo = ref.read(repoProvider);
  late final pin = ref.read(pinProvider);
  List<Category> vis = [], hid = [];
  final sel = <int>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    vis = repo.categories(widget.server.id, widget.section, respectProfile: false);
    hid = repo.categories(widget.server.id, widget.section, hidden: true, respectProfile: false);
    sel.clear();
  }

  Future<void> _hideSelected() async {
    final list = vis.where((c) => sel.contains(c.id)).toList();
    if (!await confirm(context,
        '${list.length} kategori silinsin mi?\nSunucu yenilense bile geri gelmez; "Gizlenenler" sekmesinden geri getirebilirsiniz.')) {
      return;
    }
    repo.setHidden(list, true);
    setState(_load);
  }

  Future<void> _toggleLock(Category c) async {
    if (!pin.isSet) {
      snack(context, 'Önce Ayarlar bölümünden bir PIN belirleyin.');
      return;
    }
    if (c.locked && !await askPin(context, pin)) return;
    repo.setLocked(c, !c.locked);
    if (mounted) setState(_load);
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text('${widget.section.label} kategorileri'),
          actions: [
            if (sel.isEmpty)
              IconButton(
                tooltip: 'Tümünü seç',
                icon: const Icon(Icons.select_all),
                onPressed: () => setState(() => sel.addAll(vis.map((c) => c.id))),
              )
            else ...[
              IconButton(tooltip: 'Seçimi kaldır', icon: const Icon(Icons.close), onPressed: () => setState(sel.clear)),
              IconButton(tooltip: 'Seçilenleri sil', icon: const Icon(Icons.delete_outline), onPressed: _hideSelected),
            ],
          ],
          bottom: TabBar(tabs: [
            const Tab(text: 'Sıralama'),
            Tab(text: 'Gizlenenler (${hid.length})'),
          ]),
        ),
        body: TabBarView(children: [_visibleTab(), _hiddenTab()]),
      ),
    );
  }

  Widget _visibleTab() => ReorderableListView.builder(
        buildDefaultDragHandles: false,
        itemCount: vis.length,
        onReorder: (o, n) {
          if (n > o) n--;
          setState(() => vis.insert(n, vis.removeAt(o)));
          repo.setCategoryOrder(vis); // kalıcı kaydet
        },
        itemBuilder: (c, i) {
          final cat = vis[i];
          return ListTile(
            key: ValueKey(cat.id),
            leading: Checkbox(
              value: sel.contains(cat.id),
              onChanged: (v) => setState(() => v! ? sel.add(cat.id) : sel.remove(cat.id)),
            ),
            title: Text(cat.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: cat.isTr ? const Text('TR') : null,
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                tooltip: cat.locked ? 'Kilidi kaldır' : 'PIN ile kilitle',
                icon: Icon(cat.locked ? Icons.lock : Icons.lock_open),
                onPressed: () => _toggleLock(cat),
              ),
              ReorderableDragStartListener(index: i, child: const Padding(
                padding: EdgeInsets.all(8),
                child: Icon(Icons.drag_handle),
              )),
            ]),
          );
        },
      );

  Widget _hiddenTab() => hid.isEmpty
      ? const Center(child: Text('Gizlenmiş kategori yok.'))
      : ListView(children: [
          for (final cat in hid)
            ListTile(
              title: Text(cat.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: TextButton(
                onPressed: () {
                  repo.setHidden([cat], false);
                  setState(_load);
                },
                child: const Text('Geri getir'),
              ),
            ),
        ]);
}
