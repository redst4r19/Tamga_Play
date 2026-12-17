import 'package:flutter/material.dart';

import '../../core/media3_subtitles.dart';

/// True when neither a native track nor an external file is displayed.
bool subtitlesAreOff({
  required String? selectedTrackId,
  required bool hasExternal,
  required bool subtitlesEnabled,
}) =>
    !subtitlesEnabled || (selectedTrackId == null && !hasExternal);

/// Pops a command string: `track:<id>`, `off`, `refreshTracks`,
/// `file`, `toggle`, `clear` or `style`.
class SubtitleStudioDialog extends StatelessWidget {
  const SubtitleStudioDialog({
    super.key,
    required this.tracks,
    required this.displayNames,
    required this.selectedTrackId,
    required this.bridgeError,
    required this.hasExternal,
    required this.subtitlesEnabled,
  });

  final List<Media3SubtitleTrack> tracks;
  final Map<String, String> displayNames;
  final String? selectedTrackId;
  final String? bridgeError;
  final bool hasExternal;
  final bool subtitlesEnabled;

  @override
  Widget build(BuildContext context) {
    final off = subtitlesAreOff(
      selectedTrackId: selectedTrackId,
      hasExternal: hasExternal,
      subtitlesEnabled: subtitlesEnabled,
    );
    return SimpleDialog(
      title: const Text('Altyazı Stüdyosu'),
      children: [
        if (tracks.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: Text(
              bridgeError ??
                  'Bu akışta seçilebilir yazı altyazısı bulunamadı. '
                      'Görüntü tabanlı (bitmap) parçalar bu oynatıcıda listelenmez.',
            ),
          ),
        ListTile(
          key: const ValueKey('subtitle-off'),
          autofocus: off,
          leading: Icon(off
              ? Icons.radio_button_checked
              : Icons.radio_button_unchecked),
          title: const Text('Altyazı kapalı'),
          subtitle: const Text('Gömülü ve harici altyazıyı kapatır'),
          onTap: () => Navigator.pop(context, 'off'),
        ),
        for (final track in tracks)
          ListTile(
            autofocus: !off && track.id == selectedTrackId,
            leading: Icon(!off && selectedTrackId == track.id
                ? Icons.radio_button_checked
                : Icons.radio_button_unchecked),
            title: Text(displayNames[track.id] ?? track.displayName),
            subtitle: Text(track.mimeType),
            onTap: () => Navigator.pop(context, 'track:${track.id}'),
          ),
        ListTile(
          leading: const Icon(Icons.refresh),
          title: const Text('Altyazı parçalarını yenile'),
          onTap: () => Navigator.pop(context, 'refreshTracks'),
        ),
        ListTile(
          leading: const Icon(Icons.file_open_outlined),
          title: const Text('Harici SRT/VTT yükle…'),
          onTap: () => Navigator.pop(context, 'file'),
        ),
        if (hasExternal || selectedTrackId != null)
          ListTile(
            leading: Icon(subtitlesEnabled
                ? Icons.visibility_off_outlined
                : Icons.visibility_outlined),
            title: Text(subtitlesEnabled ? 'Altyazıyı gizle' : 'Altyazıyı göster'),
            onTap: () => Navigator.pop(context, 'toggle'),
          ),
        if (hasExternal)
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: const Text('Harici altyazıyı kaldır'),
            onTap: () => Navigator.pop(context, 'clear'),
          ),
        ListTile(
          leading: const Icon(Icons.format_size),
          title: const Text('Altyazı görünümü…'),
          onTap: () => Navigator.pop(context, 'style'),
        ),
      ],
    );
  }
}
