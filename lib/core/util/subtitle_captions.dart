class SubtitleCue {
  const SubtitleCue({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;
}

/// Parses the timed text supported by the Media3 player UI: SRT and WebVTT.
List<SubtitleCue> parseSubtitleCues(String source) {
  final lines = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final cues = <SubtitleCue>[];
  var index = 0;
  while (index < lines.length) {
    final timingIndex = lines.indexWhere((line) => line.contains('-->'), index);
    if (timingIndex < 0) break;
    final timing = lines[timingIndex].split('-->');
    if (timing.length != 2) {
      index = timingIndex + 1;
      continue;
    }
    final start = _parseTimestamp(timing[0]);
    final end = _parseTimestamp(timing[1].trim().split(RegExp(r'\s+')).first);
    var cursor = timingIndex + 1;
    final text = <String>[];
    while (cursor < lines.length && lines[cursor].trim().isNotEmpty) {
      text.add(lines[cursor].replaceAll(RegExp(r'<[^>]*>'), '').trim());
      cursor++;
    }
    final cueText = text.where((line) => line.isNotEmpty).join('\n');
    if (start != null && end != null && end > start && cueText.isNotEmpty) {
      cues.add(SubtitleCue(
        start: start,
        end: end,
        text: cueText,
      ));
    }
    index = cursor + 1;
  }
  cues.sort((a, b) => a.start.compareTo(b.start));
  return List.unmodifiable(cues);
}

Duration? _parseTimestamp(String source) {
  final timestamp = source.trim().replaceAll(',', '.');
  final dot = timestamp.indexOf('.');
  if (dot <= 0 || dot == timestamp.length - 1) return null;
  final clock = timestamp.substring(0, dot).split(':');
  final fraction = timestamp.substring(dot + 1);
  if ((clock.length != 2 && clock.length != 3) ||
      fraction.isEmpty ||
      !fraction.contains(RegExp(r'^\d{1,3}$'))) {
    return null;
  }
  final values = clock.map(int.tryParse).toList();
  final millis = int.tryParse(fraction.padRight(3, '0').substring(0, 3));
  if (values.any((value) => value == null) || millis == null) return null;
  final hours = clock.length == 3 ? values[0]! : 0;
  final minutes = clock.length == 3 ? values[1]! : values[0]!;
  final seconds = clock.length == 3 ? values[2]! : values[1]!;
  if (hours < 0 || minutes < 0 || seconds < 0 || minutes > 59 || seconds > 59) {
    return null;
  }
  return Duration(
    hours: hours,
    minutes: minutes,
    seconds: seconds,
    milliseconds: millis,
  );
}
