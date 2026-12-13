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

  @override
  Widget build(BuildContext context) {
    final d = detail;
    final seasons = (episodes.map((e) => e.season).toSet().toList()..sort());
    final inSeason = [
      for (var i = 0; i < episodes.length; i++)
        if (episodes[i].season == season) i
    ];
    final fav = repo.isFav(item);

    return Scaffold(
      body: CustomScrollView(slivers: [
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
                    colors: [Colors.transparent, Colors.black87],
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
              if (seasons.length > 1) ...[
                const SizedBox(height: 12),
                DropdownButton<int>(
                  value: season,
                  items: [for (final s in seasons) DropdownMenuItem(value: s, child: Text('Sezon $s'))],
                  onChanged: (v) => setState(() => season = v ?? season),
                ),
              ],
            ]),
          ),
        ),
        if (_isSeries)
          SliverList.builder(
            itemCount: inSeason.length,
            itemBuilder: (c, k) {
              final idx = inSeason[k];
              final e = episodes[idx];
              final pr = repo.progress(entries[idx].progressKey!);
              return ListTile(
                leading: Text('${e.number}', style: Theme.of(context).textTheme.titleMedium),
                title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: pr == null
                    ? (e.durationSecs > 0 ? Text(fmtDuration(Duration(seconds: e.durationSecs))) : null)
                    : LinearProgressIndicator(value: pr.dur == 0 ? 0 : (pr.pos / pr.dur).clamp(0.0, 1.0).toDouble()),
                trailing: const Icon(Icons.play_arrow),
                onTap: () => _play(ListQueue(entries), idx),
              );
            },
          ),
      ]),
    );
  }
}
