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
  });

  final String id;
  final String title;
  final String? subtitle;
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
  List<_DiscoverCollection> _buildCollections() {
    final server = widget.server;
    final repo = widget.repo;
    if (server == null || repo == null) return const [];

    final continueWatching = repo.discoverContinueWatching(server.id);
    final unfinishedSeries = repo.discoverUnfinishedSeries(server.id);
    final newEpisodes = repo.discoverNewEpisodes(server.id);
    final recentlyAdded = repo.discoverRecentlyAdded(server.id);
    final tamgaTrends = repo.discoverTamgaTrends(server.id);
    final favorites = repo.discoverFavorites(server.id);
    final unwatchedMovies = repo.discoverUnwatchedMovies(server.id);

    final collections = <_DiscoverCollection>[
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
      if (newEpisodes.isNotEmpty)
        _DiscoverCollection(
          id: 'new-episodes',
          title: 'Yeni Bölümler',
          entries: [
            for (final item in newEpisodes) (item: item, badge: null),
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
      if (tamgaTrends.isNotEmpty)
        _DiscoverCollection(
          id: 'tamga-trends',
          title: 'Tamga Trendleri',
          subtitle:
              'Yerel izleme geçmişi ve sağlayıcı puanına göre sıralanır; '
              'sunucunun sağlamadığı istatistikler uydurulmaz.',
          entries: [
            for (final item in tamgaTrends)
              (
                item: item,
                badge: item.rating > 0
                    ? item.rating.toStringAsFixed(1)
                    : null,
              ),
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
    return collections;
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
    if (mounted) setState(() {});
  }

  void _toggleFavorite(MediaItem item) {
    final repo = widget.repo;
    if (repo == null) return;
    final added = repo.toggleFav(item);
    setState(() {});
    snack(
      context,
      added
          ? 'Favorilere eklendi: ${_displayTitle(item)}'
          : 'Favorilerden çıkarıldı: ${_displayTitle(item)}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final collections = _buildCollections();
    final repo = widget.repo;
    var firstCardAssigned = false;

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: Text(
          widget.server == null ? 'Keşfet • Türkiye' : 'Tamga Keşfet',
        ),
      ),
      body: CinemaBackdrop(
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              for (final collection in collections) ...[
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
                      final isFav = repo?.isFav(item) ?? false;
                      final pr = repo?.progress(progressKeyFor(item));
                      final progress = (pr != null && pr.dur > 0 && pr.pos > 0)
                          ? (pr.pos / pr.dur).clamp(0.0, 1.0).toDouble()
                          : null;
                      final title = _displayTitle(item);
                      final autofocus = !firstCardAssigned;
                      firstCardAssigned = true;
                      return SizedBox(
                        width: 142,
                        child: TamgaActionCard(
                          autofocus: autofocus,
                          semanticLabel: title,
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
          ),
        ),
      ),
    );
  }

  Widget _row(String platform) {
    // No verified region/platform/ranking integration exists yet. Adding one
    // must separately prove region, platform and rank, and cap rows at 10.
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
