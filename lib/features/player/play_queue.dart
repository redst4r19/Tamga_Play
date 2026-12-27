import '../../core/models.dart';
import '../../data/api/xtream_client.dart';
import '../../data/paged_source.dart';

/// Oynatıcıya verilen tek bir oynatma girdisi.
class PlayEntry {
  const PlayEntry({
    required this.title,
    required this.url,
    this.item,
    this.epTitle,
    this.progressKey,
    this.live = false,
    this.httpHeaders = const {},
    this.seriesKey,
    this.episodeId,
  });

  final String title, url;
  final MediaItem? item;
  final String? epTitle;
  final String? progressKey; // null → ilerleme kaydedilmez (canlı yayın)
  final bool live;
  final Map<String, String> httpHeaders;
  final String? seriesKey, episodeId;

  /// Xtream için adres oynatma anında üretilir (veritabanında şifre içeren URL tutulmaz).
  factory PlayEntry.fromItem(
    Server server,
    MediaItem i, {
    String liveFmt = 'ts',
    String? seriesKey,
    String? episodeId,
  }) {
    final x = server.type == SourceType.xtream ? XtreamClient.of(server) : null;
    final url = i.streamUrl ??
        switch (i.section) {
          Section.live => x?.liveUrl(i.extId, fmt: liveFmt) ?? '',
          Section.movie => x?.movieUrl(i.extId, i.ext ?? 'mp4') ?? '',
          _ => '', // Xtream dizisi: bölüm seçilmeden oynatılmaz
        };
    final live = i.section == Section.live;
    return PlayEntry(
      title: i.name,
      url: url,
      item: i,
      live: live,
      progressKey: live ? null : progressKeyFor(i),
      httpHeaders: i.httpHeaders,
      seriesKey: seriesKey,
      episodeId: episodeId,
    );
  }
}

/// Kanal ↑/↓ ya da sonraki bölüm için ileri/geri gezinilebilen oynatma kuyruğu.
abstract class PlayQueue {
  int get length;
  PlayEntry entryAt(int i);
}

class ListQueue implements PlayQueue {
  const ListQueue(this.entries);
  final List<PlayEntry> entries;
  @override
  int get length => entries.length;
  @override
  PlayEntry entryAt(int i) => entries[i];
}

/// Büyük kanal listesi üzerinde, listeyi kopyalamadan gezinir.
class PagedQueue implements PlayQueue {
  const PagedQueue(this.source, this.server, this.liveFormat);
  final PagedSource source;
  final Server server;
  final String liveFormat;
  @override
  int get length => source.total;
  @override
  PlayEntry entryAt(int i) =>
      PlayEntry.fromItem(server, source.at(i)!, liveFmt: liveFormat);
}
