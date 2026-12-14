import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/settings.dart';
import '../../core/util/series.dart';
import '../../data/content_repository.dart';
import '../../data/paged_source.dart';
import '../categories/category_manager_page.dart';
import '../common/pin_dialog.dart';
import '../common/widgets.dart';
import '../detail/detail_page.dart';
import '../player/launch.dart';
import '../player/play_queue.dart';
import '../search/search_page.dart';

/// Rayda gösterilen satır: gerçek kategori ya da sanal liste.
class RailEntry {
  const RailEntry(this.label, this.icon, this.spec, {this.cat});
  final String label;
  final IconData? icon;
  final ListSpec spec;
  final Category? cat;
}

/// Canlı TV / Dizi / Film / Yerel Medya için ortak gezinme ekranı:
/// solda kategori rayı (geniş ekranda kalıcı, dar ekranda çekmece), sağda sanal listelenen içerik.
class BrowsePage extends ConsumerStatefulWidget {
  const BrowsePage({
    super.key,
    required this.server,
    required this.section,
    this.initialListKind,
  });
  final Server server;
  final Section section;
  final ListKind? initialListKind;
  @override
  ConsumerState<BrowsePage> createState() => _State();
}

class _State extends ConsumerState<BrowsePage> {
  late final ContentRepo repo = ref.read(repoProvider);
  late final PinService pin = ref.read(pinProvider);
  late final SettingsStore prefs = ref.read(settingsProvider);
  String get _lastCategoryKey => 'last_category_${server.id}_${section.name}';
  late List<RailEntry> rail;
  int sel = 0;
  late PagedSource src;
  final picked = <int, MediaItem>{}; // Favoriler/Son izlenenler'de çoklu seçim

  Server get server => widget.server;
  Section get section => widget.section;
  bool get _isList => section == Section.live || section == Section.local;
  bool get _canPick =>
      src.spec.kind == ListKind.favorites || src.spec.kind == ListKind.history;

  @override
  void initState() {
    super.initState();
    _reload(first: true);
  }

  List<RailEntry> _buildRail() {
    final sv = server.id;
    final out = <RailEntry>[
      RailEntry('Favoriler', Icons.star_outline, ListSpec(sv, section, ListKind.favorites)),
      RailEntry('Son izlenenler', Icons.history, ListSpec(sv, section, ListKind.history)),
      if (section == Section.movie || section == Section.series)
        RailEntry('İzlemeye devam et', Icons.play_circle_outline, ListSpec(sv, section, ListKind.continueWatching)),
      if (section == Section.movie || section == Section.series) ...[
        RailEntry('Tamga Trendleri', Icons.local_fire_department_outlined, ListSpec(sv, section, ListKind.trends)),
        RailEntry('Son eklenenler', Icons.new_releases_outlined, ListSpec(sv, section, ListKind.recent)),
      ],
    ];
    for (final c in repo.categories(sv, section)) {
      out.add(RailEntry(c.name, null, ListSpec(sv, section, ListKind.category, c.id), cat: c));
      if (section == Section.movie || section == Section.series) {
        final n = c.name.toLowerCase();
        if (['netflix','hbo','blue','max','disney','prime','amazon','apple','exxen','gain','blutv'].any(n.contains)) {
          out.add(RailEntry('  ${c.name} • Son eklenenler', Icons.new_releases_outlined,
            ListSpec(sv, section, ListKind.platformRecent, c.id), cat: c));
          out.add(RailEntry('  ${c.name} • Tamga Trendleri (Top 10)', Icons.local_fire_department_outlined,
            ListSpec(sv, section, ListKind.platformTrends, c.id), cat: c));
        }
      }
    }
    return out;
  }

  void _reload({bool first = false}) {
    rail = _buildRail();
    if (first) {
      final requested = widget.initialListKind == null
          ? -1
          : rail.indexWhere((e) => e.spec.kind == widget.initialListKind);
      // İlk açılışta kilitsiz ilk gerçek kategoriyi seç (TR kategorileri en başta gelir).
      final i = rail.indexWhere((e) => e.cat != null && !e.cat!.locked);
      sel = requested >= 0 ? requested : (i < 0 ? 0 : i);
      final last = prefs.read(_lastCategoryKey);
      final remembered = rail.indexWhere((e) => e.cat?.extId == last && !(e.cat?.locked ?? false));
      if (remembered >= 0) sel = remembered;
    } else {
      sel = math.min(sel, rail.length - 1);
    }
    src = PagedSource(repo, rail[sel].spec);
    picked.clear();
  }

  Future<void> _select(int i) async {
    final c = rail[i].cat;
    if (c != null && c.locked && pin.isSet && !pin.isUnlocked(c.id)) {
      if (!await askPin(context, pin, title: 'Kilitli kategori')) return;
      pin.markUnlocked(c.id);
    }
    if (!mounted) return;
    setState(() {
      sel = i;
      if (c != null) prefs.write(_lastCategoryKey, c.extId);
      src = PagedSource(repo, rail[i].spec);
      picked.clear();
    });
  }

  void _open(MediaItem it, int i) {
    if (picked.isNotEmpty) return _toggle(it);
    if (_isList) {
      final q = PagedQueue(src, server, ref.read(settingsProvider).liveFormat);
      launchPlayer(context, repo, q, i).then((_) => mounted ? setState(() {}) : null);
    } else {
      Navigator.push(context,
              MaterialPageRoute<void>(builder: (_) => DetailPage(server: server, item: it)))
          .then((_) => mounted ? setState(() => src.refresh()) : null);
    }
  }

  void _toggle(MediaItem it) =>
      setState(() => picked.containsKey(it.id) ? picked.remove(it.id) : picked[it.id] = it);

  void _fav(MediaItem it) => setState(() {
        repo.toggleFav(it);
        if (src.spec.kind == ListKind.favorites) src.refresh();
      });

  Future<void> _deleteSelected() async {
    repo.removeFromList(src.spec.kind, picked.values);
    setState(() {
      src.refresh();
      picked.clear();
    });
  }

  Future<void> _clearAll() async {
    if (!await confirm(context, 'Bu listedeki tüm öğeler temizlensin mi?', action: 'Temizle')) return;
    repo.clearList(src.spec);
    setState(src.refresh);
  }

  Future<void> _addLocal(String how) async {
    if (how == 'files') {
      final r = await FilePicker.platform.pickFiles(allowMultiple: true, type: FileType.any);
      if (r != null) repo.addLocalFiles(r.paths.whereType<String>());
    } else {
      final dir = await FilePicker.platform.getDirectoryPath();
      if (dir != null) await repo.addLocalFolder(dir);
    }
    if (mounted) setState(_reload);
  }

  PreferredSizeWidget _appBar() {
    if (picked.isNotEmpty) {
      return AppBar(
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(picked.clear)),
        title: Text('${picked.length} seçildi'),
        actions: [
          IconButton(tooltip: 'Seçilenleri sil', icon: const Icon(Icons.delete_outline), onPressed: _deleteSelected),
        ],
      );
    }
    return AppBar(
      title: Text('${section.label} • ${rail[sel].label}', overflow: TextOverflow.ellipsis),
      actions: [
        IconButton(
          tooltip: 'Ara',
          icon: const Icon(Icons.search),
          onPressed: () => Navigator.push(
              context, MaterialPageRoute<void>(builder: (_) => SearchPage(server: server))),
        ),
        if (_canPick && src.total > 0)
          IconButton(tooltip: 'Tümünü temizle', icon: const Icon(Icons.delete_sweep_outlined), onPressed: _clearAll),
        if (section == Section.local)
          PopupMenuButton<String>(
            tooltip: 'Ekle',
            icon: const Icon(Icons.add),
            onSelected: _addLocal,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'files', child: Text('Dosya ekle')),
              PopupMenuItem(value: 'folder', child: Text('Klasör ekle')),
            ],
          ),
        IconButton(
          tooltip: 'Kategorileri düzenle',
          icon: const Icon(Icons.reorder),
          onPressed: () async {
            await Navigator.push(
                context,
                MaterialPageRoute<void>(
                    builder: (_) => CategoryManagerPage(server: server, section: section)));
            if (mounted) setState(_reload);
          },
        ),
      ],
    );
  }

  Widget _railView({required bool inDrawer}) => ListView.builder(
        itemCount: rail.length,
        itemBuilder: (c, i) {
          final e = rail[i];
          return ListTile(
            dense: true,
            selected: i == sel,
            leading: e.cat != null ? CategoryIcon(e.cat!) : Icon(e.icon),
            title: Text(e.label, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: (e.cat?.locked ?? false) ? const Icon(Icons.lock_outline, size: 16) : null,
            onTap: () {
              if (inDrawer) Navigator.pop(context);
              _select(i);
            },
          );
        },
      );

  Widget _row(MediaItem it, int i) {
    final on = picked.containsKey(it.id);
    final row = ListTile(
        selected: on,
        leading: SizedBox(
          width: 44,
          height: 44,
          child: PosterImage(it.logo, size: 44, fit: BoxFit.contain),
        ),
        title: Text(
          section == Section.series ? (parseSeriesIdentity(it.name)?.title ?? it.name) : it.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: section == Section.live ? NowNextBar(repo: repo, item: it) : null,
        trailing: IconButton(
          tooltip: 'Favori',
          icon: Icon(repo.isFav(it) ? Icons.star : Icons.star_border,
              color: repo.isFav(it) ? Colors.amber : null),
          onPressed: () => _fav(it),
        ),
        onTap: () => _open(it, i),
        onLongPress: section == Section.live
            ? null
            : _canPick
                ? () => _toggle(it)
                : null,
      ),
    if (section != Section.live) return row;
    return RawGestureDetector(
      gestures: {
        LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<
            LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(
            duration: const Duration(milliseconds: 700),
          ),
          (recognizer) => recognizer.onLongPress = () => _fav(it),
        ),
      },
      child: row,
    );
  }

  Widget _poster(MediaItem it, int i) {
    final fav = repo.isFav(it);
    final on = picked.containsKey(it.id);
    return InkWell(
      onTap: () => _open(it, i),
      onLongPress: _canPick ? () => _toggle(it) : null,
      child: Container(
        decoration: BoxDecoration(
          border: on ? Border.all(color: Theme.of(context).colorScheme.primary, width: 3) : null,
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: Stack(fit: StackFit.expand, children: [
              PosterImage(it.logo, icon: Icons.movie_outlined),
              Positioned(
                top: 0,
                right: 0,
                child: IconButton(
                  tooltip: 'Favori',
                  iconSize: 20,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                  style: IconButton.styleFrom(backgroundColor: Colors.black45),
                  icon: Icon(fav ? Icons.star : Icons.star_border, color: fav ? Colors.amber : Colors.white),
                  onPressed: () => _fav(it),
                ),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.all(4),
            child: Text(section == Section.series ? (parseSeriesIdentity(it.name)?.title ?? it.name) : it.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
          ),
        ]),
      ),
    );
  }

  Widget _content() {
    if (src.total == 0) {
      return const Center(child: Text('Bu listede içerik yok.'));
    }
    if (_isList) {
      return ListView.builder(
        itemCount: src.total,
        itemExtent: 72, // sabit yükseklik: kaydırma ve yerleşim hesabı ucuz
        itemBuilder: (c, i) {
          final it = src.at(i);
          return it == null ? const SizedBox() : _row(it, i);
        },
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.all(8),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 150,
        childAspectRatio: 0.58,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
      ),
      itemCount: src.total,
      itemBuilder: (c, i) {
        final it = src.at(i);
        return it == null ? const SizedBox() : _poster(it, i);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 720;
    return Scaffold(
      appBar: _appBar(),
      drawer: wide ? null : Drawer(child: SafeArea(child: _railView(inDrawer: true))),
      body: wide
          ? Row(children: [
              SizedBox(width: 250, child: _railView(inDrawer: false)),
              const VerticalDivider(width: 1),
              Expanded(child: _content()),
            ])
          : _content(),
    );
  }
}
