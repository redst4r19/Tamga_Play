import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../core/tamga_ui_tokens.dart';
import '../../core/util/series.dart';
import '../../data/content_repository.dart';
import '../common/cinema.dart';
import '../common/widgets.dart';
import '../detail/detail_page.dart';

/// Türkiye platform rows. No licensed, verified ranking source is wired in,
/// so every row states that honestly instead of inventing rankings, and no
/// provider content is attributed to a platform.
const discoverTurkeyPlatforms = <String>[
  'Amazon Prime Video TR',
  'Netflix TR',
  'HBO Max TR',
  'Disney+ TR',
  'Apple TV+ TR',
];

class _DiscoverCollection {
  const _DiscoverCollection({
    required this.id,
    required this.title,
    required this.entries,
    this.subtitle,
    this.ranked = false,
  });

  final String id;
  final String title;
  final String? subtitle;
  final bool ranked;
  final List<({MediaItem item, String? badge})> entries;
}

class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key, this.server, this.repo});

  final Server? server;
  final ContentRepo? repo;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  List<_DiscoverCollection> _collections = const [];
  final Map<int, double?> _progressCache = {};
  final Set<int> _favIds = {};

  @override
  void initState() {
    super.initState();
    _loadCollections();
  }

  void _loadCollections() {
    final server = widget.server;
    final repo = widget.repo;
    if (server == null || repo == null) {
      _collections = const [];
      return;
    }

    final trPlatforms = repo.discoverTrPlatformTop10(server.id, limit: 10);
    final tamgaTrends = repo.discoverTamgaTrends(server.id);
    final continueWatching = repo.discoverContinueWatching(server.id);
    final unfinishedSeries = repo.discoverUnfinishedSeries(server.id);
    final newEpisodes = repo.discoverNewEpisodes(server.id);
    final recentlyAdded = repo.discoverRecentlyAdded(server.id);
    final favorites = repo.discoverFavorites(server.id);
    final unwatchedMovies = repo.discoverUnwatchedMovies(server.id);

    _collections = <_DiscoverCollection>[
      if (continueWatching.isNotEmpty)
        _DiscoverCollection(
          id: 'continue-watching',
          title: 'İzlemeye Devam Et',
          entries: [
            for (final item in continueWatching)
              (
                item: item,
                badge: item.section == Section.series
                    ? repo.nextEpisode(item)?.label
                    : null,
              ),
          ],
        ),
      for (final row in trPlatforms)
        if (row.items.isNotEmpty)
          _DiscoverCollection(
            id: 'tr-platform-${row.platform.toLowerCase().replaceAll(' ', '-')}',
            title: '${row.platform} • İlk 10',
            ranked: true,
            entries: [
              for (final item in row.items)
                (
                  item: item,
                  badge: item.rating > 0
                      ? '★ ${item.rating.toStringAsFixed(1)}'
                      : null,
                ),
            ],
          ),
      if (tamgaTrends.isNotEmpty)
        _DiscoverCollection(
          id: 'tamga-trends',
          title: 'Yerel Tamga Trendleri (TR)',
          subtitle:
              'Yalnızca TR kodlu kategorilerdeki en çok izlenen ve en yüksek puanlı içerikler.',
          entries: [
            for (final item in tamgaTrends)
              (
                item: item,
                badge: item.rating > 0
                    ? '★ ${item.rating.toStringAsFixed(1)}'
                    : null,
              ),
          ],
        ),
      if (unfinishedSeries.isNotEmpty)
        _DiscoverCollection(
          id: 'unfinished-series',
          title: 'Yarım Kalan Diziler',
          entries: [
            for (final entry in unfinishedSeries)
              (
                item: entry.item,
                badge: entry.next == null
                    ? 'Devam ediyor'
                    : 'Sıradaki ${entry.next!.label}',
              ),
          ],
        ),
      if (recentlyAdded.isNotEmpty)
        _DiscoverCollection(
          id: 'recently-added',
          title: 'Yeni Eklenenler',
          entries: [
            for (final item in recentlyAdded) (item: item, badge: null),
          ],
        ),
      if (newEpisodes.isNotEmpty)
        _DiscoverCollection(
          id: 'new-episodes',
          title: 'Yeni Bölümler',
          entries: [
            for (final item in newEpisodes) (item: item, badge: null),
          ],
        ),
      if (favorites.isNotEmpty)
        _DiscoverCollection(
          id: 'favorites',
          title: 'Favorilerim',
          entries: [
            for (final item in favorites) (item: item, badge: null),
          ],
        ),
      if (unwatchedMovies.isNotEmpty)
        _DiscoverCollection(
          id: 'unwatched-movies',
          title: 'İzlenmemiş Filmler',
          entries: [
            for (final item in unwatchedMovies) (item: item, badge: null),
          ],
        ),
    ];

    _progressCache.clear();
    _favIds.clear();
    for (final c in _collections) {
      for (final e in c.entries) {
        final item = e.item;
        if (!_progressCache.containsKey(item.id)) {
          final pr = repo.progress(progressKeyFor(item));
          _progressCache[item.id] = (pr != null && pr.dur > 0 && pr.pos > 0)
              ? (pr.pos / pr.dur).clamp(0.0, 1.0).toDouble()
              : null;
          if (repo.isFav(item)) _favIds.add(item.id);
        }
      }
    }
  }

  String _displayTitle(MediaItem item) {
    if (item.section != Section.series) return item.name;
    return parseSeriesIdentity(item.name)?.title ?? item.name;
  }

  Future<void> _openItem(MediaItem item) async {
    final server = widget.server;
    if (server == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(server: server, item: item),
      ),
    );
    if (mounted) setState(_loadCollections);
  }

  void _toggleFavorite(MediaItem item) {
    final repo = widget.repo;
    if (repo == null) return;
    final added = repo.toggleFav(item);
    setState(_loadCollections);
    snack(
      context,
      added
          ? 'Favorilere eklendi: ${_displayTitle(item)}'
          : 'Favorilerden çıkarıldı: ${_displayTitle(item)}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasServer = widget.server != null && widget.repo != null;
    var firstCardAssigned = false;

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: Text(hasServer ? 'Tamga Keşfet' : 'Keşfet • Türkiye'),
      ),
      body: CinemaBackdrop(
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              if (hasServer && _collections.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Card(
                    child: ListTile(
                      leading: Icon(Icons.explore_outlined),
                      title: Text('Keşfet listesi boş'),
                      subtitle: Text(
                        'Öne çıkan TR film ve dizileri görmek için önce sağlayıcı listesini yenileyin.',
                      ),
                    ),
                  ),
                ),
              for (final collection in _collections) ...[
                CinemaSectionTitle(collection.title),
                if (collection.subtitle != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text(
                      collection.subtitle!,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                SizedBox(
                  key: ValueKey('discover-row-${collection.id}'),
                  height: 215,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: collection.entries.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 12),
                    itemBuilder: (context, index) {
                      final entry = collection.entries[index];
                      final item = entry.item;
                      final isFav = _favIds.contains(item.id);
                      final progress = _progressCache[item.id];
                      final title = _displayTitle(item);
                      final autofocus = !firstCardAssigned;
                      firstCardAssigned = true;
                      return SizedBox(
                        width: 142,
                        child: TamgaActionCard(
                          autofocus: autofocus,
                          semanticLabel: collection.ranked
                              ? '${index + 1}. $title'
                              : title,
                          onActivate: () => _openItem(item),
                          onLongActivate: () => _toggleFavorite(item),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              PosterImage(
                                item.logo,
                                icon: item.section == Section.series
                                    ? Icons.tv
                                    : Icons.movie,
                              ),
                              if (collection.ranked)
                                Positioned(
                                  top: 6,
                                  left: 6,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: TamgaUiTokens.obsidianBg.withValues(alpha: .88),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: TamgaUiTokens.focusAmber,
                                        width: 1.5,
                                      ),
                                    ),
                                    child: Text(
                                      '${index + 1}',
                                      style: const TextStyle(
                                        color: TamgaUiTokens.focusAmber,
                                        fontWeight: FontWeight.w900,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ),
                              if (isFav)
                                Positioned(
                                  top: 6,
                                  right: 6,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(alpha: .55),
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Padding(
                                      padding: EdgeInsets.all(4),
                                      child: Icon(
                                        Icons.star,
                                        size: 16,
                                        color: TamgaUiTokens.focusAmber,
                                      ),
                                    ),
                                  ),
                                ),
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: Container(
                                  padding: EdgeInsets.fromLTRB(
                                    8,
                                    24,
                                    8,
                                    progress != null ? 10 : 8,
                                  ),
                                  decoration: const BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Colors.transparent,
                                        Color(0xB80B0F17),
                                        Color(0xF00B0F17),
                                      ],
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        title,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: TamgaUiTokens.textPrimary,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13,
                                        ),
                                      ),
                                      if (entry.badge != null) ...[
                                        const SizedBox(height: 2),
                                        Text(
                                          entry.badge!,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: TamgaUiTokens.tealBright,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                              if (progress != null)
                                Positioned(
                                  left: 0,
                                  right: 0,
                                  bottom: 0,
                                  child: LinearProgressIndicator(
                                    value: progress,
                                    minHeight: 3,
                                    color: TamgaUiTokens.tealBright,
                                    backgroundColor: Colors.white24,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
              if (!hasServer) ...[
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: Text(
                    'Platform sıralamaları yalnızca doğrulanmış ve lisanslı bir '
                    'kaynak bağlandığında gösterilir. Sağlayıcı içeriği hiçbir '
                    'platforma atfedilmez.',
                  ),
                ),
                for (final platform in discoverTurkeyPlatforms) ...[
                  CinemaSectionTitle(platform),
                  _row(platform),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(String platform) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Card(
        child: ListTile(
          key: ValueKey('discover-empty-$platform'),
          leading: const Icon(Icons.info_outline),
          title: const Text('Kullanılabilir değil'),
          subtitle: Text('$platform için doğrulanmış sıralama kaynağı bağlı değil.'),
        ),
      ),
    );
  }
}
