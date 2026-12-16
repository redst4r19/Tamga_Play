import 'package:flutter/material.dart';

import '../../core/media3_subtitles.dart';

/// Pops a command string: `track:<id>`, `disableNative`, `refreshTracks`,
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
        for (final track in tracks)
          ListTile(
            autofocus: track.id == selectedTrackId,
            leading: Icon(selectedTrackId == track.id
                ? Icons.radio_button_checked
                : Icons.radio_button_unchecked),
            title: Text(displayNames[track.id] ?? track.displayName),
            subtitle: Text(track.mimeType),
            onTap: () => Navigator.pop(context, 'track:${track.id}'),
          ),
        ListTile(
          leading: const Icon(Icons.subtitles_off_outlined),
          title: const Text('Gömülü/HLS altyazıyı kapat'),
          onTap: () => Navigator.pop(context, 'disableNative'),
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
