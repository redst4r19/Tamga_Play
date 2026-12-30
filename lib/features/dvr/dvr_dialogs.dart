import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dvr_service.dart';
import '../../core/providers.dart';
import '../../core/tamga_ui_tokens.dart';
import '../common/widgets.dart';

/// Takılı USB bellekler + cihaz içi depolama + destekleyen cihazlarda SAF
/// klasör seçimi sunan ortak TV uyumlu DVR depolama seçici diyaloğu.
Future<DvrStorageConfig?> showDvrStoragePickerDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final dvr = ref.read(dvrProvider);
  final targets = await dvr.listStorageTargets();
  if (!context.mounted) return null;

  final choice = await showDialog<Object?>(
    context: context,
    builder: (dialogContext) => SimpleDialog(
      title: const Text('Kayıt Depolama Seçin'),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        if (targets.isEmpty)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              'Harici USB bellek algılanmadıysa cihaz içi klasörü veya SAF klasör seçiciyi kullanabilirsiniz.',
              style: TextStyle(color: TamgaUiTokens.textSecondary, fontSize: 12),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              targets.any((t) => t.isRemovable)
                  ? 'Takılı USB depolama algılandı — tek tıkla seçebilirsiniz (SAF gerekmez).'
                  : 'Yazılabilir depolama hedefleri (USB takarsanız burada otomatik görünür):',
              style: const TextStyle(color: TamgaUiTokens.textSecondary, fontSize: 12),
            ),
          ),
        for (var i = 0; i < targets.length; i++)
          TamgaFocusableTile(
            autofocus: i == 0,
            leading: Icon(
              targets[i].isRemovable ? Icons.usb : Icons.sd_storage_outlined,
            ),
            title: targets[i].label,
            subtitle: [
              if (targets[i].freeSpaceLabel.isNotEmpty) targets[i].freeSpaceLabel,
              targets[i].isRemovable
                  ? 'Harici USB / HDD • Doğrudan yazılabilir'
                  : 'Cihaz içi kayıt klasörü',
            ].join(' • '),
            onTap: () => Navigator.pop(dialogContext, targets[i]),
          ),
        if (targets.isEmpty)
          TamgaFocusableTile(
            autofocus: true,
            leading: const Icon(Icons.folder_outlined),
            title: 'Cihaz İçi Kayıt Klasörü',
            subtitle: 'Uygulamanın kendi kayıt klasörüne yazar',
            onTap: () => Navigator.pop(dialogContext, 'local'),
          ),
        const Divider(height: 16),
        TamgaFocusableTile(
          leading: const Icon(Icons.drive_folder_upload_outlined),
          title: 'Özel Klasör Seç (Android SAF)',
          subtitle: 'Destekleyen telefon/TV cihazlarda farklı klasör seçer',
          onTap: () => Navigator.pop(dialogContext, 'saf'),
        ),
      ],
    ),
  );

  if (choice == null || !context.mounted) return null;

  try {
    if (choice is DvrStorageTarget) {
      final cfg = dvr.selectStorageTarget(choice);
      if (context.mounted) {
        snack(context, 'Kayıt depolama seçildi: ${cfg.label}');
      }
      return cfg;
    }
    if (choice == 'local') {
      final cfg = await dvr.useLocalStorage();
      if (context.mounted) {
        snack(context, 'Yerel kayıt klasörü ayarlandı: ${cfg.label}');
      }
      return cfg;
    }
    if (choice == 'saf') {
      final picked = await dvr.pickSafStorageTree();
      if (picked == null) {
        if (context.mounted) {
          snack(
            context,
            'Klasör seçilmedi. Mi Box / Android TV cihazda listedeki USB veya cihaz içi seçeneğini kullanın.',
          );
        }
        return null;
      }
      if (context.mounted) {
        snack(context, 'Kayıt depolama seçildi: ${picked.label}');
      }
      return picked;
    }
  } catch (e) {
    if (context.mounted) snack(context, '$e');
  }
  return null;
}

/// Canlı TV oynatıcı veya listeden "Kaydet" seçildiğinde açılan
/// anında kayıt süresi (`15 dk..180 dk`, `Manuel Durdur`) ve zamanlı kayıt diyaloğu.
Future<DvrRecording?> showDvrRecordDialog(
  BuildContext context,
  WidgetRef ref, {
  required String channelName,
  required String streamUrl,
  Map<String, String> headers = const {},
}) async {
  final dvr = ref.read(dvrProvider);
  var storage = dvr.loadStorageConfig();

  if (!storage.isConfigured) {
    final picked = await showDvrStoragePickerDialog(context, ref);
    if (picked == null || !context.mounted) return null;
    storage = picked;
  }

  if (!context.mounted) return null;

  final action = await showDialog<Object?>(
    context: context,
    builder: (dialogContext) => SimpleDialog(
      title: Text('Kaydet • $channelName'),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            'Depolama: ${storage.label}',
            style: const TextStyle(color: TamgaUiTokens.textSecondary, fontSize: 12),
          ),
        ),
        for (var i = 0; i < dvrDurationOptions.length; i++)
          TamgaFocusableTile(
            autofocus: i == 2, // 60 dk varsayılan odak
            leading: Icon(
              dvrDurationOptions[i] == 0
                  ? Icons.fiber_manual_record
                  : Icons.timer_outlined,
            ),
            title: dvrDurationLabel(dvrDurationOptions[i]),
            subtitle: dvrDurationOptions[i] == 0
                ? 'Siz durdurana kadar kaydeder'
                : '${dvrDurationOptions[i]} dakika kaydedip otomatik durur',
            onTap: () => Navigator.pop(dialogContext, dvrDurationOptions[i]),
          ),
        const Divider(height: 16),
        TamgaFocusableTile(
          leading: const Icon(Icons.usb),
          title: 'Kayıt Depolamayı Değiştir…',
          subtitle: 'Mevcut: ${storage.label}',
          onTap: () => Navigator.pop(dialogContext, 'change_storage'),
        ),
        TamgaFocusableTile(
          leading: const Icon(Icons.schedule),
          title: 'Zamanlı Kayıt Planla…',
          subtitle: 'Tarih, saat ve süre belirleyerek arka planda kaydet',
          onTap: () => Navigator.pop(dialogContext, 'schedule'),
        ),
      ],
    ),
  );

  if (action == null || !context.mounted) return null;

  if (action == 'change_storage') {
    final changed = await showDvrStoragePickerDialog(context, ref);
    if (changed != null && context.mounted) {
      return showDvrRecordDialog(
        context,
        ref,
        channelName: channelName,
        streamUrl: streamUrl,
        headers: headers,
      );
    }
    return null;
  }

  if (action == 'schedule') {
    await showScheduleRecordingDialog(
      context,
      ref,
      channelName: channelName,
      streamUrl: streamUrl,
      headers: headers,
    );
    return null;
  }

  if (action is int) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final rec = await dvr.startRecording(
        channelName: channelName,
        streamUrl: streamUrl,
        headers: headers,
        durationMinutes: action,
      );
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            'Kayıt başlatıldı: $channelName (${dvrDurationLabel(action)} → ${storage.label})',
          ),
        ),
      );
      // 3 saniye sonra gerçek veri akışı / hata durumunu kontrol et.
      unawaited(Future<void>.delayed(const Duration(seconds: 3), () async {
        await dvr.refreshStatuses();
        final err = dvr.errorFor(rec.id);
        final matches = dvr.recordings().where((r) => r.id == rec.id).toList();
        final latest = matches.isEmpty ? null : matches.first;
        if (latest != null && latest.status == 'failed') {
          messenger?.showSnackBar(
            SnackBar(
              duration: const Duration(seconds: 6),
              content: Text(
                'Kayıt başarısız: ${err ?? "Yayın akışından veri alınamadı (sunucu tek bağlantı sınırı veya dosya yazma hatası)."}',
              ),
            ),
          );
        }
      }));
      return rec;
    } catch (e) {
      if (context.mounted) snack(context, 'Kayıt başlatılamadı: $e');
    }
  }
  return null;
}

/// Tarih, başlangıç saati ve 15–180 dk süre ile zamanlı kayıt planlayıcı diyaloğu.
Future<DvrSchedule?> showScheduleRecordingDialog(
  BuildContext context,
  WidgetRef ref, {
  required String channelName,
  required String streamUrl,
  Map<String, String> headers = const {},
}) async {
  final dvr = ref.read(dvrProvider);
  var startDate = DateTime.now().add(const Duration(minutes: 10));
  var duration = 60;
  const scheduledDurations = [15, 30, 60, 90, 120, 180];

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) {
        String two(int n) => n.toString().padLeft(2, '0');
        final dateLabel =
            '${two(startDate.day)}.${two(startDate.month)}.${startDate.year}';
        final timeLabel = '${two(startDate.hour)}:${two(startDate.minute)}';
        return AlertDialog(
          title: Text('Zamanlı Kayıt • $channelName'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TamgaFocusableTile(
                    autofocus: true,
                    leading: const Icon(Icons.calendar_today_outlined),
                    title: 'Tarih: $dateLabel',
                    subtitle: 'Tarih seçmek için tıklayın',
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: startDate,
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 30)),
                      );
                      if (picked != null) {
                        setDialogState(() {
                          startDate = DateTime(
                            picked.year,
                            picked.month,
                            picked.day,
                            startDate.hour,
                            startDate.minute,
                          );
                        });
                      }
                    },
                  ),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.access_time),
                    title: 'Başlangıç Saati: $timeLabel',
                    subtitle: 'Saat seçmek için tıklayın',
                    onTap: () async {
                      final picked = await showTimePicker(
                        context: context,
                        initialTime: TimeOfDay.fromDateTime(startDate),
                      );
                      if (picked != null) {
                        setDialogState(() {
                          startDate = DateTime(
                            startDate.year,
                            startDate.month,
                            startDate.day,
                            picked.hour,
                            picked.minute,
                          );
                        });
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<int>(
                    value: duration,
                    decoration: const InputDecoration(labelText: 'Kayıt süresi'),
                    items: [
                      for (final m in scheduledDurations)
                        DropdownMenuItem(value: m, child: Text('$m dakika')),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => duration = v);
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Vazgeç'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(dialogContext, true),
              icon: const Icon(Icons.alarm_add),
              label: const Text('Planla'),
            ),
          ],
        );
      },
    ),
  );

  if (confirmed != true || !context.mounted) return null;
  try {
    final sched = await dvr.scheduleRecording(
      channelName: channelName,
      streamUrl: streamUrl,
      headers: headers,
      startTime: startDate,
      durationMinutes: duration,
    );
    if (context.mounted) {
      snack(context, 'Zamanlı kayıt planlandı: $channelName ($duration dk).');
    }
    return sched;
  } catch (e) {
    if (context.mounted) snack(context, '$e');
    return null;
  }
}
