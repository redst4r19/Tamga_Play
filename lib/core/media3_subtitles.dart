import 'package:flutter/services.dart';

class Media3SubtitleTrack {
  const Media3SubtitleTrack({
    required this.groupIndex,
    required this.trackIndex,
    required this.label,
    required this.language,
    required this.mimeType,
    required this.selected,
  });

  factory Media3SubtitleTrack.fromMap(Map<Object?, Object?> map) {
    final groupIndex = map['groupIndex'];
    final trackIndex = map['trackIndex'];
    final mimeType = map['mimeType'];
    final selected = map['selected'];
    if (groupIndex is! int ||
        trackIndex is! int ||
        mimeType is! String ||
        selected is! bool) {
      throw const FormatException('Invalid Media3 subtitle track metadata');
    }
    return Media3SubtitleTrack(
      groupIndex: groupIndex,
      trackIndex: trackIndex,
      label: map['label'] as String?,
      language: map['language'] as String?,
      mimeType: mimeType,
      selected: selected,
    );
  }

  final int groupIndex;
  final int trackIndex;
  final String? label;
  final String? language;
  final String mimeType;
  final bool selected;

  String get id => '$groupIndex:$trackIndex';
  bool get isTurkish {
    final languageCode = (language ?? '').toLowerCase().split(RegExp('[-_]')).first;
    return languageCode == 'tr' || languageCode == 'tur';
  }

  String get displayName {
    final parts = [
      if (label?.isNotEmpty ?? false) label!,
      if (language?.isNotEmpty ?? false) language!,
    ];
    return parts.isEmpty ? 'Parça ${groupIndex + 1}.${trackIndex + 1}' : parts.join(' • ');
  }

  Media3SubtitleTrack copyWith({required bool selected}) => Media3SubtitleTrack(
        groupIndex: groupIndex,
        trackIndex: trackIndex,
        label: label,
        language: language,
        mimeType: mimeType,
        selected: selected,
      );
}

int compareMedia3SubtitleTracks(Media3SubtitleTrack a, Media3SubtitleTrack b) {
  final aPriority = a.isTurkish ? 0 : (a.selected ? 1 : 2);
  final bPriority = b.isTurkish ? 0 : (b.selected ? 1 : 2);
  if (aPriority != bPriority) return aPriority.compareTo(bPriority);
  return a.displayName.compareTo(b.displayName);
}

class Media3SubtitleBridge {
  static const _methods = MethodChannel('com.tamga.play/media3_subtitles');
  static const _events = 'com.tamga.play/media3_subtitle_cues';

  Future<List<Media3SubtitleTrack>> tracks(int playerId) async {
    final data = await _methods.invokeListMethod<Object?>(
      'getTracks',
      {'playerId': playerId},
    );
    if (data == null) return const [];
    return data.map((item) {
      if (item is! Map) {
        throw const FormatException('Invalid Media3 subtitle track response');
      }
      return Media3SubtitleTrack.fromMap(Map<Object?, Object?>.from(item));
    }).toList(growable: false);
  }

  Future<void> selectTrack(int playerId, Media3SubtitleTrack track) async {
    await _methods.invokeMethod<void>('selectTrack', {
      'playerId': playerId,
      'groupIndex': track.groupIndex,
      'trackIndex': track.trackIndex,
    });
  }

  Future<void> disableTracks(int playerId) async {
    await _methods.invokeMethod<void>('disableTracks', {'playerId': playerId});
  }

  Future<void> preferTurkish(int playerId) async {
    await _methods.invokeMethod<void>('preferLanguage', {
      'playerId': playerId,
      'language': 'tr',
    });
  }

  Stream<List<String>> cues(int playerId) => EventChannel('$_events/$playerId')
      .receiveBroadcastStream()
      .map((event) {
        if (event is! List) {
          throw const FormatException('Invalid Media3 subtitle cue response');
        }
        return event.map((cue) {
          if (cue is! String) {
            throw const FormatException('Invalid Media3 subtitle cue text');
          }
          return cue;
        }).toList(growable: false);
      });
}
