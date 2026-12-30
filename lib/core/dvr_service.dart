import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:sqlite3/sqlite3.dart';

import 'settings.dart';

/// Desteklenen kayıt süreleri (dakika). `0` = Manuel Durdur.
const List<int> dvrDurationOptions = [15, 30, 60, 90, 120, 180, 0];

String dvrDurationLabel(int minutes) =>
    minutes <= 0 ? 'Manuel Durdur' : '$minutes dk';

enum DvrStorageKind { none, safTree, usbApp, localApp }

class DvrStorageTarget {
  const DvrStorageTarget({
    required this.uri,
    required this.label,
    required this.isRemovable,
    required this.freeBytes,
    required this.kind,
  });

  final String uri;
  final String label;
  final bool isRemovable;
  final int freeBytes;
  final DvrStorageKind kind;

  String get freeSpaceLabel {
    if (freeBytes <= 0) return '';
    final gb = freeBytes / (1024 * 1024 * 1024);
    if (gb >= 1) return '${gb.toStringAsFixed(1)} GB boş';
    final mb = freeBytes / (1024 * 1024);
    return '${mb.toStringAsFixed(0)} MB boş';
  }
}

class DvrStorageConfig {
  const DvrStorageConfig({
    this.uri = '',
    this.label = '',
    this.kind = DvrStorageKind.none,
    this.wakeScreen = false,
  });

  final String uri;
  final String label;
  final DvrStorageKind kind;
  final bool wakeScreen;

  bool get isConfigured => uri.isNotEmpty && kind != DvrStorageKind.none;
}

class DvrRecording {
  const DvrRecording({
    required this.id,
    required this.channelName,
    required this.streamUrl,
    required this.fileUri,
    required this.startedTs,
    required this.endedTs,
    required this.plannedMinutes,
    required this.status,
    required this.bytesWritten,
  });

  final String id;
  final String channelName;
  final String streamUrl;
  final String fileUri;
  final int startedTs;
  final int endedTs;
  final int plannedMinutes;
  final String status; // 'recording', 'completed', 'stopped', 'failed'
  final int bytesWritten;

  bool get isActive => status == 'recording';

  factory DvrRecording.fromRow(Row r) => DvrRecording(
        id: r['id'] as String,
        channelName: r['channel_name'] as String,
        streamUrl: r['stream_url'] as String,
        fileUri: r['file_uri'] as String,
        startedTs: r['started_ts'] as int,
        endedTs: (r['ended_ts'] as int?) ?? 0,
        plannedMinutes: (r['planned_minutes'] as int?) ?? 0,
        status: (r['status'] as String?) ?? 'completed',
        bytesWritten: (r['bytes_written'] as int?) ?? 0,
      );
}

class DvrSchedule {
  const DvrSchedule({
    required this.id,
    required this.channelName,
    required this.streamUrl,
    required this.headers,
    required this.startTs,
    required this.durationMinutes,
    required this.wakeScreen,
    required this.status,
  });

  final int id;
  final String channelName;
  final String streamUrl;
  final Map<String, String> headers;
  final int startTs;
  final int durationMinutes;
  final bool wakeScreen;
  final String status; // 'scheduled', 'triggered', 'cancelled'

  factory DvrSchedule.fromRow(Row r) {
    Map<String, String> parsed = const {};
    final raw = r['headers_json'] as String?;
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          parsed = {
            for (final e in decoded.entries)
              if (e.value is String) e.key: e.value as String,
          };
        }
      } catch (_) {}
    }
    return DvrSchedule(
      id: r['id'] as int,
      channelName: r['channel_name'] as String,
      streamUrl: r['stream_url'] as String,
      headers: parsed,
      startTs: r['start_ts'] as int,
      durationMinutes: r['duration_minutes'] as int,
      wakeScreen: (r['wake_screen'] as int?) == 1,
      status: (r['status'] as String?) ?? 'scheduled',
    );
  }
}

/// Bulut DVR depolama uzantı noktası (gelecek sürümlerde OAuth bağlandığında uygulanır).
abstract class CloudDvrTarget {
  String get providerName;
  bool get isConfigured;
}

class DvrException implements Exception {
  const DvrException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Canlı TV kayıt (DVR), timeshift oynatma ve zamanlı kayıt planlama servisi.
class DvrService {
  DvrService({
    required this.db,
    required this.settings,
    MethodChannel? channel,
  }) : _channel = channel ?? const MethodChannel('tamga/dvr');

  final Database db;
  final SettingsStore settings;
  final MethodChannel _channel;
  final Map<String, String> _lastErrors = {};

  String? errorFor(String recordingId) => _lastErrors[recordingId];

  /// Takılı USB bellekler ve cihaz içi depolama dahil doğrudan yazılabilir
  /// kayıt hedeflerini SAF/DocumentsUI gerektirmeden otomatik listeler.
  Future<List<DvrStorageTarget>> listStorageTargets() async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await _channel.invokeListMethod<Object?>('listStorageTargets');
      if (raw == null) return const [];
      final out = <DvrStorageTarget>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final uri = (item['uri'] as String?) ?? '';
        if (uri.isEmpty) continue;
        final label = (item['label'] as String?) ?? 'Depolama';
        final isRemovable = item['isRemovable'] == true;
        final freeBytes = (item['freeBytes'] as num?)?.toInt() ?? 0;
        final kindRaw = (item['kind'] as String?) ?? (isRemovable ? 'usbApp' : 'localApp');
        final kind = DvrStorageKind.values.firstWhere(
          (k) => k.name == kindRaw,
          orElse: () => isRemovable ? DvrStorageKind.usbApp : DvrStorageKind.localApp,
        );
        out.add(DvrStorageTarget(
          uri: uri,
          label: label,
          isRemovable: isRemovable,
          freeBytes: freeBytes,
          kind: kind,
        ));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  DvrStorageConfig selectStorageTarget(DvrStorageTarget target) {
    saveStorageConfig(
      uri: target.uri,
      label: target.label,
      kind: target.kind,
    );
    return loadStorageConfig();
  }

  DvrStorageConfig loadStorageConfig() {
    final uri = settings.read('dvr_storage_uri') ?? '';
    final label = settings.read('dvr_storage_label') ?? '';
    final kindRaw = settings.read('dvr_storage_kind') ?? 'none';
    final kind = DvrStorageKind.values.firstWhere(
      (k) => k.name == kindRaw,
      orElse: () => uri.isEmpty ? DvrStorageKind.none : DvrStorageKind.localApp,
    );
    final wakeScreen = settings.read('dvr_wake_screen') == '1';
    return DvrStorageConfig(
      uri: uri,
      label: label,
      kind: uri.isEmpty ? DvrStorageKind.none : kind,
      wakeScreen: wakeScreen,
    );
  }

  void setWakeScreenOnRecord(bool wake) {
    settings.write('dvr_wake_screen', wake ? '1' : '0');
  }

  void saveStorageConfig({
    required String uri,
    required String label,
    required DvrStorageKind kind,
  }) {
    settings.write('dvr_storage_uri', uri);
    settings.write('dvr_storage_label', label);
    settings.write('dvr_storage_kind', kind.name);
  }

  void clearStorageConfig() {
    settings.write('dvr_storage_uri', null);
    settings.write('dvr_storage_label', null);
    settings.write('dvr_storage_kind', null);
  }

  /// Android SAF (`ACTION_OPEN_DOCUMENT_TREE`) üzerinden harici USB/HDD veya klasör seçer.
  Future<DvrStorageConfig?> pickSafStorageTree() async {
    if (!Platform.isAndroid) {
      throw const DvrException('SAF klasör seçimi yalnızca Android cihazlarda desteklenir.');
    }
    try {
      final result = await _channel.invokeMapMethod<Object?, Object?>('pickStorageTree');
      if (result == null) return null;
      final uri = (result['uri'] as String?) ?? '';
      final label = (result['label'] as String?) ?? 'Harici Depolama (SAF)';
      if (uri.isEmpty) return null;
      saveStorageConfig(uri: uri, label: label, kind: DvrStorageKind.safTree);
      return loadStorageConfig();
    } on MissingPluginException {
      throw const DvrException('Android kayıt depolama köprüsü bu derlemede yok.');
    } on PlatformException catch (e) {
      throw DvrException(e.message ?? 'Depolama klasörü seçilemedi.');
    }
  }

  /// Uygulamanın yerel kayıt klasörünü seçer (USB takılı değilken hızlı kurulum).
  Future<DvrStorageConfig> useLocalStorage() async {
    try {
      final result = await _channel.invokeMapMethod<Object?, Object?>('useLocalStorage');
      final uri = (result?['uri'] as String?) ?? '';
      final label = (result?['label'] as String?) ?? 'Cihaz İçi Kayıt Klasörü';
      if (uri.isEmpty) {
        throw const DvrException('Yerel kayıt klasörü oluşturulamadı.');
      }
      saveStorageConfig(uri: uri, label: label, kind: DvrStorageKind.localApp);
      return loadStorageConfig();
    } on MissingPluginException {
      throw const DvrException('Yerel kayıt köprüsü bu platformda desteklenmiyor.');
    } on PlatformException catch (e) {
      throw DvrException(e.message ?? 'Yerel kayıt klasörü ayarlanamadı.');
    }
  }

  List<DvrRecording> recordings() => db
      .select('SELECT * FROM dvr_recordings ORDER BY started_ts DESC')
      .map(DvrRecording.fromRow)
      .toList();

  List<DvrSchedule> schedules() => db
      .select("SELECT * FROM dvr_schedules WHERE status='scheduled' ORDER BY start_ts ASC")
      .map(DvrSchedule.fromRow)
      .toList();

  /// Canlı akışı Android Foreground Service ile kaydetmeye başlar.
  Future<DvrRecording> startRecording({
    required String channelName,
    required String streamUrl,
    Map<String, String> headers = const {},
    required int durationMinutes,
  }) async {
    final storage = loadStorageConfig();
    if (!storage.isConfigured) {
      throw const DvrException('Önce Ayarlar > Kayıt Depolama bölümünden klasör seçin.');
    }
    if (streamUrl.trim().isEmpty) {
      throw const DvrException('Bu kanalın geçerli bir yayın adresi yok.');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = 'rec_$now';
    try {
      final res = await _channel.invokeMapMethod<Object?, Object?>('startRecording', {
        'id': id,
        'channelName': channelName,
        'streamUrl': streamUrl,
        'headers': headers,
        'storageUri': storage.uri,
        'durationMinutes': durationMinutes,
        'wakeScreen': storage.wakeScreen,
      });
      final fileUri = (res?['fileUri'] as String?) ?? '';
      db.execute(
        'INSERT OR REPLACE INTO dvr_recordings(id,channel_name,stream_url,file_uri,started_ts,ended_ts,planned_minutes,status,bytes_written) '
        'VALUES(?,?,?,?,?,0,?,?,0)',
        [id, channelName, streamUrl, fileUri, now, durationMinutes, 'recording'],
      );
      return DvrRecording(
        id: id,
        channelName: channelName,
        streamUrl: streamUrl,
        fileUri: fileUri,
        startedTs: now,
        endedTs: 0,
        plannedMinutes: durationMinutes,
        status: 'recording',
        bytesWritten: 0,
      );
    } on MissingPluginException {
      throw const DvrException('Android kayıt servisi bu platformda kullanılamıyor.');
    } on PlatformException catch (e) {
      throw DvrException(e.message ?? 'Kayıt başlatılamadı.');
    }
  }

  Future<void> stopRecording(String id) async {
    try {
      final res = await _channel.invokeMapMethod<Object?, Object?>('stopRecording', {'id': id});
      final bytes = (res?['bytesWritten'] as num?)?.toInt();
      final now = DateTime.now().millisecondsSinceEpoch;
      db.execute(
        'UPDATE dvr_recordings SET status=?, ended_ts=?, bytes_written=COALESCE(?, bytes_written) WHERE id=?',
        ['completed', now, bytes, id],
      );
    } on MissingPluginException {
      db.execute(
        'UPDATE dvr_recordings SET status=?, ended_ts=? WHERE id=?',
        ['stopped', DateTime.now().millisecondsSinceEpoch, id],
      );
    }
  }

  /// Çalışan Android Foreground Service'ten canlı bayt/durum bilgilerini eşzamanlar.
  Future<void> refreshStatuses() async {
    if (!Platform.isAndroid) return;
    try {
      final list = await _channel.invokeListMethod<Object?>('getActiveRecordings');
      if (list == null) return;
      final activeIds = <String>{};
      for (final item in list) {
        if (item is! Map) continue;
        final id = item['id'] as String?;
        if (id == null) continue;
        final active = item['active'] == true;
        final bytes = (item['bytesWritten'] as num?)?.toInt() ?? 0;
        final fileUri = item['fileUri'] as String?;
        final channelName = item['channelName'] as String?;
        final streamUrl = item['streamUrl'] as String?;
        final startedTs = (item['startedTs'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch;
        final planned = (item['plannedMinutes'] as num?)?.toInt() ?? 0;
        final nativeStatus = (item['status'] as String?) ?? (active ? 'recording' : 'completed');
        final nativeError = item['error'] as String?;
        if (nativeError != null && nativeError.isNotEmpty) {
          _lastErrors[id] = nativeError;
        } else if (active && bytes > 0) {
          _lastErrors.remove(id);
        }
        if (active) activeIds.add(id);
        final resolvedStatus = active
            ? 'recording'
            : (nativeStatus == 'failed' || nativeStatus == 'stopped'
                ? nativeStatus
                : 'completed');
        final exists = db.select('SELECT 1 FROM dvr_recordings WHERE id=?', [id]).isNotEmpty;
        if (exists) {
          db.execute(
            'UPDATE dvr_recordings SET status=?, bytes_written=?, file_uri=COALESCE(NULLIF(?,\'\'), file_uri), '
            'ended_ts=CASE WHEN ?=0 AND ended_ts=0 THEN ? ELSE ended_ts END WHERE id=?',
            [
              resolvedStatus,
              bytes,
              fileUri ?? '',
              active ? 1 : 0,
              DateTime.now().millisecondsSinceEpoch,
              id,
            ],
          );
        } else if (channelName != null && fileUri != null && fileUri.isNotEmpty) {
          // Zamanlı kayıt arka planda başladıysa veritabanına da yansıt.
          db.execute(
            'INSERT OR IGNORE INTO dvr_recordings(id,channel_name,stream_url,file_uri,started_ts,ended_ts,planned_minutes,status,bytes_written) '
            'VALUES(?,?,?,?,?,?,?,?,?)',
            [
              id,
              channelName,
              streamUrl ?? '',
              fileUri,
              startedTs,
              active ? 0 : DateTime.now().millisecondsSinceEpoch,
              planned,
              resolvedStatus,
              bytes,
            ],
          );
        }
      }
      // Artık serviste aktif olmayan eski 'recording' kayıtlarını tamamlandı işaretle.
      for (final row in db.select("SELECT id FROM dvr_recordings WHERE status='recording'")) {
        final id = row['id'] as String;
        if (!activeIds.contains(id)) {
          db.execute(
            "UPDATE dvr_recordings SET status='completed', ended_ts=? WHERE id=?",
            [DateTime.now().millisecondsSinceEpoch, id],
          );
        }
      }
    } catch (_) {}
  }

  Future<void> deleteRecording(DvrRecording rec) async {
    if (rec.isActive) await stopRecording(rec.id);
    if (Platform.isAndroid && rec.fileUri.isNotEmpty) {
      try {
        await _channel.invokeMethod<void>('deleteRecordingFile', {'fileUri': rec.fileUri});
      } catch (_) {}
    } else if (rec.fileUri.isNotEmpty) {
      final f = File(rec.fileUri);
      if (await f.exists()) await f.delete();
    }
    db.execute('DELETE FROM dvr_recordings WHERE id=?', [rec.id]);
  }

  /// Zamanlı kayıt planlar ve Android AlarmManager'a kaydeder.
  Future<DvrSchedule> scheduleRecording({
    required String channelName,
    required String streamUrl,
    Map<String, String> headers = const {},
    required DateTime startTime,
    required int durationMinutes,
  }) async {
    final storage = loadStorageConfig();
    if (!storage.isConfigured) {
      throw const DvrException('Önce Ayarlar > Kayıt Depolama bölümünden klasör seçin.');
    }
    if (durationMinutes < 15 || durationMinutes > 180) {
      throw const DvrException('Zamanlı kayıt süresi 15 ile 180 dakika arasında olmalıdır.');
    }
    final startTs = startTime.millisecondsSinceEpoch;
    if (startTs <= DateTime.now().millisecondsSinceEpoch) {
      throw const DvrException('Başlangıç zamanı gelecekte olmalıdır.');
    }
    db.execute(
      'INSERT INTO dvr_schedules(channel_name,stream_url,headers_json,start_ts,duration_minutes,wake_screen,status) '
      'VALUES(?,?,?,?,?,?,?)',
      [
        channelName,
        streamUrl,
        headers.isEmpty ? null : jsonEncode(headers),
        startTs,
        durationMinutes,
        storage.wakeScreen ? 1 : 0,
        'scheduled',
      ],
    );
    final scheduleId = db.lastInsertRowId;
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<void>('scheduleRecording', {
          'scheduleId': scheduleId,
          'channelName': channelName,
          'streamUrl': streamUrl,
          'headers': headers,
          'storageUri': storage.uri,
          'startTs': startTs,
          'durationMinutes': durationMinutes,
          'wakeScreen': storage.wakeScreen,
        });
      } on PlatformException catch (e) {
        db.execute('DELETE FROM dvr_schedules WHERE id=?', [scheduleId]);
        throw DvrException(e.message ?? 'Zamanlı kayıt planlanamadı.');
      } on MissingPluginException {
        // Test ortamı / Android dışı.
      }
    }
    return DvrSchedule(
      id: scheduleId,
      channelName: channelName,
      streamUrl: streamUrl,
      headers: headers,
      startTs: startTs,
      durationMinutes: durationMinutes,
      wakeScreen: storage.wakeScreen,
      status: 'scheduled',
    );
  }

  Future<void> cancelSchedule(int scheduleId) async {
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<void>(
          'cancelScheduledRecording',
          {'scheduleId': scheduleId},
        );
      } catch (_) {}
    }
    db.execute("UPDATE dvr_schedules SET status='cancelled' WHERE id=?", [scheduleId]);
  }
}
