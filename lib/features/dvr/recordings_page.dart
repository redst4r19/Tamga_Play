import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dvr_service.dart';
import '../../core/providers.dart';
import '../../core/tamga_ui_tokens.dart';
import '../common/cinema.dart';
import '../common/widgets.dart';
import '../player/launch.dart';
import '../player/play_queue.dart';
import 'dvr_dialogs.dart';

/// Kayıtlar ve Zamanlı Kayıt Planları ekranı.
/// Kayıt devam ederken veya tamamlandığında oynatılarak ileri-geri sarma (timeshift) yapılabilir.
class RecordingsPage extends ConsumerStatefulWidget {
  const RecordingsPage({super.key});

  @override
  ConsumerState<RecordingsPage> createState() => _RecordingsPageState();
}

class _RecordingsPageState extends ConsumerState<RecordingsPage> {
  int _tab = 0; // 0 = Kayıtlar, 1 = Zamanlı Planlar
  Timer? _pollTimer;

  DvrService get _dvr => ref.read(dvrProvider);

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _pollTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      unawaited(_refresh());
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    await _dvr.refreshStatuses();
    if (mounted) setState(() {});
  }

  String _fmtDateTime(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)}.${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  String _fmtBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    final mb = bytes / (1024 * 1024);
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
    return '${mb.toStringAsFixed(1)} MB';
  }

  Future<void> _playRecording(DvrRecording rec) async {
    if (rec.fileUri.isEmpty) {
      snack(context, 'Kayıt dosyası henüz hazır değil.');
      return;
    }
    final entry = PlayEntry(
      title: rec.channelName,
      epTitle: rec.isActive ? 'Kaydediliyor • Timeshift' : 'Kayıt',
      url: rec.fileUri,
      live: false, // Kayıtlı dosya: ileri-geri sarma açık!
    );
    await launchPlayer(context, ref.read(repoProvider), ListQueue([entry]), 0);
    if (mounted) unawaited(_refresh());
  }

  Future<void> _pickStorage() async {
    await showDvrStoragePickerDialog(context, ref);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final storage = _dvr.loadStorageConfig();
    final recs = _dvr.recordings();
    final scheds = _dvr.schedules();

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: const Text('Kayıtlar (DVR)'),
        actions: [
          IconButton(
            tooltip: 'Yenile',
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
          IconButton(
            tooltip: 'Kayıt klasörü seç (USB / SAF)',
            icon: const Icon(Icons.usb),
            onPressed: _pickStorage,
          ),
        ],
      ),
      body: CinemaBackdrop(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 920),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: () => setState(() => _tab = 0),
                          icon: const Icon(Icons.video_library_outlined),
                          label: Text('Kayıtlar (${recs.length})'),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: () => setState(() => _tab = 1),
                          icon: const Icon(Icons.schedule),
                          label: Text('Zamanlı Planlar (${scheds.length})'),
                        ),
                        Text(
                          storage.isConfigured
                              ? 'Depolama: ${storage.label}'
                              : 'Depolama seçilmedi (Ayarlar > Kayıt Depolama)',
                          style: const TextStyle(
                            color: TamgaUiTokens.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: _tab == 0
                        ? (recs.isEmpty
                            ? const Center(
                                child: Text(
                                  'Henüz kayıt yok. Canlı TV izlerken "Kaydet" ile kayıt başlatabilirsiniz.',
                                ),
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
                                itemCount: recs.length,
                                itemBuilder: (context, i) {
                                  final r = recs[i];
                                  final err = _dvr.errorFor(r.id);
                                  final statusTag = r.isActive
                                      ? ' • Kaydediliyor'
                                      : r.status == 'failed'
                                          ? ' • Başarısız${err != null ? ' ($err)' : ''}'
                                          : '';
                                  return TamgaFocusableTile(
                                    autofocus: i == 0,
                                    leading: Icon(
                                      r.isActive
                                          ? Icons.fiber_manual_record
                                          : r.status == 'failed'
                                              ? Icons.error_outline
                                              : Icons.movie_outlined,
                                      color: (r.isActive || r.status == 'failed')
                                          ? TamgaUiTokens.liveRed
                                          : null,
                                    ),
                                    title: r.channelName,
                                    subtitle:
                                        '${_fmtDateTime(r.startedTs)} • ${dvrDurationLabel(r.plannedMinutes)} • ${_fmtBytes(r.bytesWritten)}'
                                        '$statusTag',
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          tooltip: 'Oynat / İleri-Geri Sar',
                                          icon: const Icon(Icons.play_arrow),
                                          onPressed: () => _playRecording(r),
                                        ),
                                        if (r.isActive)
                                          IconButton(
                                            tooltip: 'Kaydı durdur',
                                            icon: const Icon(Icons.stop_circle_outlined),
                                            onPressed: () async {
                                              await _dvr.stopRecording(r.id);
                                              if (mounted) setState(() {});
                                            },
                                          ),
                                        IconButton(
                                          tooltip: 'Sil',
                                          icon: const Icon(Icons.delete_outline),
                                          onPressed: () async {
                                            if (!await confirm(
                                              context,
                                              '"${r.channelName}" kaydı silinsin mi?',
                                            )) {
                                              return;
                                            }
                                            await _dvr.deleteRecording(r);
                                            if (mounted) setState(() {});
                                          },
                                        ),
                                      ],
                                    ),
                                    onTap: () => _playRecording(r),
                                  );
                                },
                              ))
                        : (scheds.isEmpty
                            ? const Center(
                                child: Text(
                                  'Planlanmış kayıt yok. Canlı TV\'de "Kaydet > Zamanlı Kayıt Planla" ile ekleyebilirsiniz.',
                                ),
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
                                itemCount: scheds.length,
                                itemBuilder: (context, i) {
                                  final s = scheds[i];
                                  return TamgaFocusableTile(
                                    autofocus: i == 0,
                                    leading: const Icon(Icons.alarm),
                                    title: s.channelName,
                                    subtitle:
                                        'Başlangıç: ${_fmtDateTime(s.startTs)} • Süre: ${s.durationMinutes} dk'
                                        ' • ${s.wakeScreen ? 'Ekranı uyandır' : 'Arka planda sessiz'}',
                                    trailing: IconButton(
                                      tooltip: 'Planı iptal et',
                                      icon: const Icon(Icons.cancel_outlined),
                                      onPressed: () async {
                                        await _dvr.cancelSchedule(s.id);
                                        if (mounted) setState(() {});
                                        if (context.mounted) {
                                          snack(context, 'Zamanlı kayıt iptal edildi.');
                                        }
                                      },
                                    ),
                                  );
                                },
                              )),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
