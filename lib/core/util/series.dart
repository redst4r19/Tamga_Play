import 'text.dart';

class SeriesIdentity {
  const SeriesIdentity(this.title, this.key, this.season, this.episode);
  final String title, key;
  final int season, episode;
}

/// Only group names containing an explicit season/episode marker.
/// Other series records remain independent, preventing false merges.
SeriesIdentity? parseSeriesIdentity(String raw) {
  final m = RegExp(r'(?:\bS\s*(\d{1,2})\s*[. _-]*E\s*(\d{1,3})\b|\b(\d{1,2})\s*x\s*(\d{1,3})\b|\bSEZON\s*(\d{1,2})\s*B[ÖO]L[ÜU]M\s*(\d{1,3})\b)', caseSensitive: false).firstMatch(raw);
  if (m == null) return null;
  final season = int.parse(m[1] ?? m[3] ?? m[5]!);
  final episode = int.parse(m[2] ?? m[4] ?? m[6]!);
  var title = raw.substring(0, m.start).trim();
  title = title.replaceFirst(RegExp(r'[\s|/\-:]+$'), '').trim();
  // Provider markers after the title are metadata, not part of the series name.
  title = title.replaceFirst(RegExp(r'\s*[|/]\s*(?:TR[- /]*)?(?:HBO|BLUE|NETFLIX|DISNEY|PRIME|MAX|EXXEN|GAIN|BLUTV|TOD)[^|]*$', caseSensitive: false), '').trim();
  if (title.isEmpty) return null;
  return SeriesIdentity(title, fold(title).replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim(), season, episode);
}
