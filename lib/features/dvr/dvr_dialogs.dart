import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dvr_service.dart';
import '../../core/providers.dart';
import '../../core/tamga_ui_tokens.dart';
import '../common/widgets.dart';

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
    final setup = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Kayıt Depolama Seçilmedi'),
        content: const Text(
          'Canlı TV kaydı için önce harici USB/HDD klasörü (SAF) veya cihaz içi '
          'kayıt klasörü seçin.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Vazgeç'),
          ),
          OutlinedButton.icon(
            onPressed: () => Navigator.pop(dialogContext, 'local'),
            icon: const Icon(Icons.folder_outlined),
            label: const Text('Cihaz İçi Klasör'),
          ),
          FilledButton.icon(
            autofocus: true,
            onPressed: () => Navigator.pop(dialogContext, 'saf'),
            icon: const Icon(Icons.usb),
            label: const Text('USB / Klasör Seç (SAF)'),
          ),
        ],
      ),
    );
    if (setup == null || !context.mounted) return null;
    try {
      if (setup == 'saf') {
        final picked = await dvr.pickSafStorageTree();
        if (picked == null) return null;
        storage = picked;
      } else {
        storage = await dvr.useLocalStorage();
      }
    } catch (e) {
      if (context.mounted) snack(context, '$e');
      return null;
    }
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
          leading: const Icon(Icons.schedule),
          title: 'Zamanlı Kayıt Planla…',
          subtitle: 'Tarih, saat ve süre belirleyerek arka planda kaydet',
          onTap: () => Navigator.pop(dialogContext, 'schedule'),
        ),
      ],
    ),
  );

  if (action == null || !context.mounted) return null;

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
    try {
      final rec = await dvr.startRecording(
        channelName: channelName,
        streamUrl: streamUrl,
        headers: headers,
        durationMinutes: action,
      );
      if (context.mounted) {
        snack(
          context,
          'Kayıt başladı: $channelName (${dvrDurationLabel(action)}). Kayıtlar ekranından izleyip sarabilirsiniz.',
        );
      }
      return rec;
    } catch (e) {
      if (context.mounted) snack(context, '$e');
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
