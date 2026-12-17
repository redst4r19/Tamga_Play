import '../common/cinema.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/util/text.dart';
import '../../core/util/series.dart';
import '../../data/api/xtream_client.dart';
import '../common/widgets.dart';
import '../player/launch.dart';
import '../player/play_queue.dart';

/// Film/dizi detay ekranı: poster + arka plan, özet, puan/yıl/tür/süre/yaş sınırı
/// (sunucu veriyorsa), dizilerde sezon-bölüm listesi.
class DetailPage extends ConsumerStatefulWidget {
  const DetailPage({super.key, required this.server, required this.item});
  final Server server;
  final MediaItem item;
  @override
  ConsumerState<DetailPage> createState() => _State();
}

class _State extends ConsumerState<DetailPage> {
  late final repo = ref.read(repoProvider);
  ContentDetail? detail;
  List<Episode> episodes = [];
  List<PlayEntry> entries = [];
  int season = 1;
  bool loading = true;
  String? error;

  MediaItem get item => widget.item;
  bool get _isSeries => item.section == Section.series;
  bool get _xtream => widget.server.type == SourceType.xtream;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!_xtream) {
      if (_isSeries) {
        final siblings = repo.seriesEpisodes(item);
        if (siblings.length > 1) {
          episodes = [for (final e in siblings) Episode(
            extId: e.extId,
            season: repo.episodeSeason(e.id),
            number: repo.episodeNumber(e.id),
            title: 'Bölüm ${repo.episodeNumber(e.id)}',
            ext: e.ext ?? 'mp4',
          )];
          season = episodes.first.season;
          entries = [for (final e in siblings) PlayEntry.fromItem(widget.server, e)];
          final localSeriesKey = repo.seriesKey(item.id);
          if (localSeriesKey != null) {
            entries = [
              for (final e in siblings)
                PlayEntry.fromItem(
                  widget.server,
                  e,
                  seriesKey: '${item.categoryId}:$localSeriesKey',
                  episodeId: e.extId,
                ),
            ];
          }
        }
      }
      if (mounted) setState(() => loading = false);
      return;
    }
    try {
      final x = XtreamClient.of(widget.server);
      if (_isSeries) {
        final (d, eps) = await x.seriesInfo(item.extId);
        detail = d;
        episodes = eps;
        season = eps.isEmpty ? 1 : eps.first.season;
        entries = [
          for (final e in eps)
            PlayEntry(
              title: item.name,
              epTitle: 'S${e.season} B${e.number} · ${e.title}',
              url: x.episodeUrl(e.extId, e.ext),
              item: item,
              progressKey: progressKeyFor(item, e.extId),
              seriesKey: item.extId,
              episodeId: e.extId,
            ),
        ];
      } else {
        detail = await x.movieInfo(item.extId);
      }
    } catch (e) {
      error = '$e';
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _play(PlayQueue q, int i) async {
    await launchPlayer(context, repo, q, i);
    if (mounted) setState(() {}); // devam bilgisi yenilensin
  }

  void _playMain() {
    if (_isSeries && entries.isNotEmpty) {
      // Son izlenen bölümden (ilerlemesi olan en yakın) devam; yoksa ilk bölüm.
      var idx = 0;
      for (var i = 0; i < entries.length; i++) {
        final pr = repo.progress(entries[i].progressKey!);
        if (pr != null) idx = i;
      }
      _play(ListQueue(entries), idx);
    } else if (!_isSeries || item.streamUrl != null) {
      final e = PlayEntry.fromItem(widget.server, item,
          liveFmt: ref.read(settingsProvider).liveFormat);
      _play(ListQueue([e]), 0);
    }
  }

  int get _nextUnwatchedIndex => entries.indexWhere((entry) {
        final item = entry.item;
        final seriesKey = entry.seriesKey;
        final episodeId = entry.episodeId;
        return item != null &&
            seriesKey != null &&
            episodeId != null &&
            !repo.isEpisodeWatched(item.serverId, seriesKey, episodeId);
      });

  Widget _episodeTile(int idx) {
    final e = episodes[idx];
    final entry = entries[idx];
    final pr = entry.progressKey == null ? null : repo.progress(entry.progressKey!);
    final watched = entry.seriesKey != null && entry.episodeId != null
        ? repo.isEpisodeWatched(item.serverId, entry.seriesKey!, entry.episodeId!)
        : false;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: ListTile(
      leading: watched
          ? const Icon(Icons.check_circle, color: Colors.green)
          : Text('${e.number}', style: Theme.of(context).textTheme.titleMedium),
      title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: pr == null
          ? Text(watched
              ? 'İzlendi'
              : (e.durationSecs > 0
                  ? fmtDuration(Duration(seconds: e.durationSecs))
                  : 'İzlenmedi'))
          : LinearProgressIndicator(
              value: pr.dur == 0 ? 0 : (pr.pos / pr.dur).clamp(0.0, 1.0).toDouble(),
            ),
      trailing: const Icon(Icons.play_arrow),
      onTap: () => _play(ListQueue(entries), idx),
    ));
  }

  Widget _seasonSelector(List<int> seasons) {
    if (seasons.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: DropdownButton<int>(
        value: season,
        isExpanded: true,
        items: [
          for (final value in seasons)
            DropdownMenuItem(value: value, child: Text('Sezon $value')),
        ],
        onChanged: (value) => setState(() => season = value ?? season),
      ),
    );
  }

  Widget _wideSeriesOverview(ContentDetail? detail) => SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 190,
              height: 280,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: PosterImage(detail?.poster ?? item.logo, icon: Icons.movie_outlined),
              ),
            ),
            const SizedBox(height: 18),
            Text(parseSeriesIdentity(item.name)?.title ?? item.name,
                style: Theme.of(context).textTheme.headlineSmall),
            Wrap(spacing: 8, runSpacing: 4, children: [
              if ((detail?.rating ?? '').isNotEmpty && detail!.rating != '0')
                Chip(label: Text('★ ${detail.rating}')),
              if (detail?.year != null) Chip(label: Text(detail!.year!)),
              if (detail?.genre != null) Chip(label: Text(detail!.genre!)),
              if (detail?.age != null) Chip(label: Text(detail!.age!)),
            ]),
            if (detail?.plot != null) Text(detail!.plot!),
            if (loading) const LinearProgressIndicator(),
            if (error != null)
              Text('Ayrıntılar alınamadı: $error',
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                autofocus: true,
                onPressed: loading ? null : _playMain,
                icon: const Icon(Icons.play_arrow),
                label: const Text('Devam et'),
              ),
            ),
            if (_nextUnwatchedIndex >= 0)
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => _play(ListQueue(entries), _nextUnwatchedIndex),
                  icon: const Icon(Icons.skip_next),
                  label: const Text('Sonraki izlenmemiş bölüm'),
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: IconButton.outlined(
                tooltip: repo.isFav(item) ? 'Favorilerden çıkar' : 'Favorilere ekle',
                icon: Icon(repo.isFav(item) ? Icons.star : Icons.star_border),
                onPressed: () => setState(() => repo.toggleFav(item)),
              ),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final d = detail;
    final seasons = (episodes.map((e) => e.season).toSet().toList()..sort());
    final inSeason = [
      for (var i = 0; i < episodes.length; i++)
        if (episodes[i].season == season) i
    ];
    final fav = repo.isFav(item);

    if (_isSeries && MediaQuery.sizeOf(context).width >= 900) {
      return Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppBar(title: Text(parseSeriesIdentity(item.name)?.title ?? item.name)),
        body: CinemaBackdrop(child: SafeArea(child: Row(
          children: [
            SizedBox(
              width: (MediaQuery.sizeOf(context).width * 0.36)
                  .clamp(320.0, 520.0)
                  .toDouble(),
              child: _wideSeriesOverview(d),
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _seasonSelector(seasons),
                  Expanded(
                    child: ListView.builder(
                      itemCount: inSeason.length,
                      itemBuilder: (context, index) => _episodeTile(inSeason[index]),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ))),
      );
    }

    return Scaffold(
      body: CinemaBackdrop(child: CustomScrollView(slivers: [
        SliverAppBar(
          pinned: true,
          expandedHeight: 220,
          flexibleSpace: FlexibleSpaceBar(
            title: Text(parseSeriesIdentity(item.name)?.title ?? item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            background: Stack(fit: StackFit.expand, children: [
              PosterImage(d?.backdrop ?? d?.poster ?? item.logo, icon: Icons.movie_outlined),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black54],
                  ),
                ),
              ),
            ]),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(
                  width: 110,
                  height: 165,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: PosterImage(d?.poster ?? item.logo, icon: Icons.movie_outlined),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Wrap(spacing: 8, runSpacing: 4, children: [
                      if ((d?.rating ?? '').isNotEmpty && d!.rating != '0') Chip(label: Text('★ ${d.rating}')),
                      if (d?.year != null) Chip(label: Text(d!.year!)),
                      if (d?.duration != null) Chip(label: Text(d!.duration!)),
                      if (d?.age != null) Chip(label: Text(d!.age!)),
                      if (d?.genre != null) Chip(label: Text(d!.genre!)),
                    ]),
                    const SizedBox(height: 8),
                    if (loading) const LinearProgressIndicator(),
                    if (error != null) Text('Ayrıntılar alınamadı: $error', style: const TextStyle(color: Colors.white54)),
                    if (d?.plot != null) Text(d!.plot!),
                  ]),
                ),
              ]),
              const SizedBox(height: 16),
              Row(children: [
                FilledButton.icon(
                  autofocus: true,
                  onPressed: loading ? null : _playMain,
                  icon: const Icon(Icons.play_arrow),
                  label: Text(_isSeries ? 'Oynat / devam et' : 'Oynat'),
                ),
                const SizedBox(width: 8),
                IconButton.outlined(
                  tooltip: fav ? 'Favorilerden çıkar' : 'Favorilere ekle',
                  icon: Icon(fav ? Icons.star : Icons.star_border, color: fav ? Colors.amber : null),
                  onPressed: () => setState(() => repo.toggleFav(item)),
                ),
              ]),
              if (seasons.length > 1) _seasonSelector(seasons),
            ]),
          ),
        ),
        if (_isSeries)
          SliverList.builder(
            itemCount: inSeason.length,
            itemBuilder: (c, k) => _episodeTile(inSeason[k]),
          ),
      ])),
    );
  }
}
