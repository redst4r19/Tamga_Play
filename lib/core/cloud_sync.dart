import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../data/content_repository.dart';
import 'models.dart';
import 'settings.dart';

enum CloudProviderType {
  webdav,
  googleDrive,
  oneDrive;

  String get label => switch (this) {
        CloudProviderType.webdav => 'WebDAV',
        CloudProviderType.googleDrive => 'Google Drive',
        CloudProviderType.oneDrive => 'Microsoft OneDrive',
      };

  String get subtitle => switch (this) {
        CloudProviderType.webdav =>
          'Nextcloud, OwnCloud, Synology veya kişisel WebDAV sunucusu',
        CloudProviderType.googleDrive =>
          'Kişisel Google Drive (appDataFolder • OAuth erişim belirteci)',
        CloudProviderType.oneDrive =>
          'Kişisel Microsoft OneDrive (AppRoot • OAuth erişim belirteci)',
      };

  static CloudProviderType parse(String? raw) => CloudProviderType.values.firstWhere(
        (e) => e.name == raw,
        orElse: () => CloudProviderType.webdav,
      );
}

/// Bulut erişim belirteçlerini / WebDAV parolalarını şifreli saklama arayüzü.
abstract class CloudCredentialStore {
  Future<String?> readSecret(String key);
  Future<void> writeSecret(String key, String? value);
}

/// Android KeyStore (AES-256-GCM) destekli MethodChannel deposu.
class PlatformCloudCredentialStore implements CloudCredentialStore {
  const PlatformCloudCredentialStore();

  static const _channel = MethodChannel('tamga/secure_storage');

  @override
  Future<String?> readSecret(String key) async {
    try {
      return await _channel.invokeMethod<String>('read', {'key': key});
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> writeSecret(String key, String? value) async {
    try {
      if (value == null || value.isEmpty) {
        await _channel.invokeMethod<void>('delete', {'key': key});
      } else {
        await _channel.invokeMethod<void>('write', {'key': key, 'value': value});
      }
    } on MissingPluginException {
      throw StateError(
        'Güvenli anahtar deposu bu platformda kullanılabilir değil.',
      );
    }
  }
}

/// Testler için bellek içi kimlik bilgisi deposu.
class InMemoryCloudCredentialStore implements CloudCredentialStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> readSecret(String key) async => _values[key];

  @override
  Future<void> writeSecret(String key, String? value) async {
    if (value == null || value.isEmpty) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

class CloudSyncConfig {
  const CloudSyncConfig({
    this.enabled = false,
    this.provider = CloudProviderType.webdav,
    this.endpointUrl = '',
    this.remotePath = 'tamga-play-sync.json',
    this.username = '',
    this.lastSyncTs = 0,
  });

  final bool enabled;
  final CloudProviderType provider;
  final String endpointUrl;
  final String remotePath;
  final String username;
  final int lastSyncTs;

  CloudSyncConfig copyWith({
    bool? enabled,
    CloudProviderType? provider,
    String? endpointUrl,
    String? remotePath,
    String? username,
    int? lastSyncTs,
  }) =>
      CloudSyncConfig(
        enabled: enabled ?? this.enabled,
        provider: provider ?? this.provider,
        endpointUrl: endpointUrl ?? this.endpointUrl,
        remotePath: remotePath ?? this.remotePath,
        username: username ?? this.username,
        lastSyncTs: lastSyncTs ?? this.lastSyncTs,
      );
}

class CloudSyncMergeReport {
  const CloudSyncMergeReport({
    required this.profilesMerged,
    required this.favoritesMerged,
    required this.progressMerged,
    required this.watchedMerged,
    required this.settingsMerged,
    required this.unmatchedServers,
  });

  final int profilesMerged;
  final int favoritesMerged;
  final int progressMerged;
  final int watchedMerged;
  final int settingsMerged;
  final int unmatchedServers;
}

class CloudSyncException implements Exception {
  const CloudSyncException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Kullanıcının kendi bulut hesabı üzerinden isteğe bağlı veri eşitleme.
///
/// ÖNEMLİ:
/// - Tamga Player kendi bulut depolama sunucusunu barındırmaz.
/// - IPTV sağlayıcı şifreleri varsayılan olarak ASLA buluta gönderilmez.
/// - Bulut bağlantısı olmasa bile uygulama tamamen çalışır.
class CloudSyncService {
  CloudSyncService({
    required this.repo,
    required this.settings,
    CloudCredentialStore? credentials,
    http.Client? client,
  })  : _credentials = credentials ?? const PlatformCloudCredentialStore(),
        _client = client ?? http.Client();

  final ContentRepo repo;
  final SettingsStore settings;
  final CloudCredentialStore _credentials;
  final http.Client _client;

  static const int schemaVersion = 2;
  static const String _secretKey = 'cloud_sync_secret';

  /// Buluta yalnızca güvenli kullanıcı tercihleri yazılır; PIN hash/salt,
  /// bulut erişim belirteçleri ve IPTV şifreleri kesinlikle hariç tutulur.
  static const Set<String> syncableSettingKeys = {
    'theme_index',
    'quality',
    'live_format',
    'low_mem_sync',
    'playback_engine',
    'video_decoder_mode',
    'sub_color',
    'sub_size',
    'sub_box',
    'sub_background_opacity',
    'sub_outline',
    'sub_shadow',
    'sub_position',
  };

  /// IPTV şifresi OLMADAN sağlayıcıyı cihazlar arasında eşleştirmek için tek yönlü parmak izi.
  static String serverFingerprint(Server server) {
    final normalized =
        '${server.type.name}|${(server.url ?? '').trim().toLowerCase()}|${(server.username ?? '').trim().toLowerCase()}';
    return sha256.convert(utf8.encode(normalized)).toString().substring(0, 24);
  }

  CloudSyncConfig loadConfig() => CloudSyncConfig(
        enabled: settings.read('cloud_sync_enabled') == '1',
        provider: CloudProviderType.parse(settings.read('cloud_sync_provider')),
        endpointUrl: settings.read('cloud_sync_endpoint') ?? '',
        remotePath: settings.read('cloud_sync_path') ?? 'tamga-play-sync.json',
        username: settings.read('cloud_sync_username') ?? '',
        lastSyncTs: int.tryParse(settings.read('cloud_sync_last_ts') ?? '') ?? 0,
      );

  Future<void> saveConfig(CloudSyncConfig config, {String? secret}) async {
    settings.write('cloud_sync_enabled', config.enabled ? '1' : '0');
    settings.write('cloud_sync_provider', config.provider.name);
    settings.write('cloud_sync_endpoint', config.endpointUrl.trim());
    settings.write(
      'cloud_sync_path',
      config.remotePath.trim().isEmpty
          ? 'tamga-play-sync.json'
          : config.remotePath.trim(),
    );
    settings.write('cloud_sync_username', config.username.trim());
    if (config.lastSyncTs > 0) {
      settings.write('cloud_sync_last_ts', '${config.lastSyncTs}');
    }
    if (secret != null) {
      await _credentials.writeSecret(_secretKey, secret.trim());
    }
  }

  Future<bool> hasStoredSecret() async {
    final secret = await _credentials.readSecret(_secretKey);
    return secret != null && secret.isNotEmpty;
  }

  Future<void> disconnect() async {
    settings.write('cloud_sync_enabled', '0');
    settings.write('cloud_sync_endpoint', null);
    settings.write('cloud_sync_username', null);
    settings.write('cloud_sync_last_ts', null);
    try {
      await _credentials.writeSecret(_secretKey, null);
    } catch (_) {
      // Platform desteği olmayan ortamlarda sessizce temizlik tamamlanır.
    }
  }

  /// Şifresiz, cihazlar arası taşınabilir bulut eşitleme paketi oluşturur.
  Map<String, Object?> buildSnapshot() {
    final servers = repo.servers().where((s) => s.id > 0).toList();
    final serverFp = <int, String>{
      for (final s in servers) s.id: serverFingerprint(s),
    };
    final profiles = repo.profiles();
    final profileById = <int, UserProfile>{for (final p in profiles) p.id: p};

    final safeSettings = <String, String>{};
    for (final key in syncableSettingKeys) {
      final value = settings.read(key);
      if (value != null) safeSettings[key] = value;
    }

    final favorites = <Map<String, Object?>>[];
    for (final row in repo.allFavorites()) {
      final fp = serverFp[row['server_id'] as int];
      final profile = profileById[(row['profile_id'] as int?) ?? 1];
      if (fp == null || profile == null) continue;
      favorites.add({
        'profileName': profile.name,
        'profileRole': profile.role.name,
        'serverFingerprint': fp,
        'section': row['section'],
        'extId': row['ext_id'],
        'addedTs': row['added_ts'],
      });
    }

    final progressList = <Map<String, Object?>>[];
    for (final row in repo.allProgress()) {
      final key = row['key'] as String;
      final parts = key.split('|');
      if (parts.length < 3) continue;
      final serverId = int.tryParse(parts[0]);
      final fp = serverId == null ? null : serverFp[serverId];
      final profile = profileById[(row['profile_id'] as int?) ?? 1];
      if (fp == null || profile == null) continue;
      progressList.add({
        'profileName': profile.name,
        'profileRole': profile.role.name,
        'serverFingerprint': fp,
        'section': parts[1],
        'extId': parts[2],
        if (parts.length > 3) 'episodeId': parts.sublist(3).join('|'),
        'positionMs': row['position_ms'],
        'durationMs': row['duration_ms'],
        'updated': row['updated'],
      });
    }

    final watchedEpisodes = <Map<String, Object?>>[];
    for (final row in repo.allWatchedEpisodes()) {
      final fp = serverFp[row['server_id'] as int];
      final profile = profileById[(row['profile_id'] as int?) ?? 1];
      if (fp == null || profile == null) continue;
      watchedEpisodes.add({
        'profileName': profile.name,
        'profileRole': profile.role.name,
        'serverFingerprint': fp,
        'seriesKey': row['series_key'],
        'episodeId': row['episode_id'],
        'watchedTs': row['watched_ts'],
      });
    }

    final categoryPrefs = <Map<String, Object?>>[];
    for (final row in repo.allPrefs()) {
      final fp = serverFp[row['server_id'] as int];
      if (fp == null) continue;
      categoryPrefs.add({
        'serverFingerprint': fp,
        'section': row['section'],
        'extId': row['ext_id'],
        'sortOrder': row['sort_order'],
        'hidden': row['hidden'],
        'locked': row['locked'],
      });
    }

    return {
      'schemaVersion': schemaVersion,
      'app': 'Tamga Player',
      'includesProviderPasswords': false,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'profiles': [
        for (final p in profiles)
          {
            'name': p.name,
            'role': p.role.name,
            'themeIndex': p.themeIndex,
            'kidsRestricted': p.kidsRestricted,
          },
      ],
      'settings': safeSettings,
      'favorites': favorites,
      'progress': progressList,
      'watchedEpisodes': watchedEpisodes,
      'categoryPrefs': categoryPrefs,
    };
  }

  /// Bulut paketini mevcut yerel verilerle kayıpsız biçimde birleştirir.
  CloudSyncMergeReport applySnapshot(Map<String, dynamic> snapshot) {
    final fpToServerId = <String, int>{
      for (final s in repo.servers().where((s) => s.id > 0))
        serverFingerprint(s): s.id,
    };
    final unmatched = <String>{};

    var profilesMerged = 0;
    final existingProfiles = repo.profiles();
    int resolveProfileId(String? name, String? roleRaw) {
      final role = ProfileRole.parse(roleRaw);
      if (role == ProfileRole.primary) return 1;
      final normalized = (name ?? '').trim().toLowerCase();
      for (final p in existingProfiles) {
        if (p.role == role && p.name.toLowerCase() == normalized) return p.id;
      }
      return 1;
    }

    for (final raw in (snapshot['profiles'] as List? ?? const [])) {
      if (raw is! Map<String, dynamic>) continue;
      final name = (raw['name'] as String?)?.trim() ?? '';
      if (name.isEmpty) continue;
      final role = ProfileRole.parse(raw['role'] as String?);
      final themeIndex = (raw['themeIndex'] as int?) ?? 0;
      final kidsRestricted =
          (raw['kidsRestricted'] as bool?) ?? (role == ProfileRole.kids);
      if (role == ProfileRole.primary) {
        final primary = existingProfiles.firstWhere(
          (p) => p.id == 1,
          orElse: () => const UserProfile(id: 1, name: 'Ana Profil', role: ProfileRole.primary),
        );
        repo.saveProfile(primary.copyWith(name: name, themeIndex: themeIndex));
        profilesMerged++;
        continue;
      }
      final existingMatch = existingProfiles.where(
        (p) => p.role == role && p.name.toLowerCase() == name.toLowerCase(),
      );
      if (existingMatch.isNotEmpty) {
        repo.saveProfile(existingMatch.first.copyWith(
          themeIndex: themeIndex,
          kidsRestricted: kidsRestricted,
        ));
        profilesMerged++;
      } else if (existingProfiles.length < ContentRepo.maxProfiles) {
        final created = repo.saveProfile(UserProfile(
          id: 0,
          name: name,
          role: role,
          themeIndex: themeIndex,
          kidsRestricted: kidsRestricted,
        ));
        existingProfiles.add(created);
        profilesMerged++;
      }
    }

    var settingsMerged = 0;
    final incomingSettings = snapshot['settings'];
    if (incomingSettings is Map<String, dynamic>) {
      for (final entry in incomingSettings.entries) {
        if (!syncableSettingKeys.contains(entry.key)) continue;
        if (entry.value is String) {
          settings.write(entry.key, entry.value as String);
          settingsMerged++;
        }
      }
    }

    var favoritesMerged = 0;
    var progressMerged = 0;
    var watchedMerged = 0;

    repo.db.execute('BEGIN');
    try {
      for (final raw in (snapshot['favorites'] as List? ?? const [])) {
        if (raw is! Map<String, dynamic>) continue;
        final fp = raw['serverFingerprint'] as String?;
        final serverId = fp == null ? null : fpToServerId[fp];
        if (serverId == null) {
          if (fp != null) unmatched.add(fp);
          continue;
        }
        final pid = resolveProfileId(
          raw['profileName'] as String?,
          raw['profileRole'] as String?,
        );
        repo.db.execute(
          'INSERT OR IGNORE INTO favorites(profile_id,server_id,section,ext_id,added_ts) VALUES(?,?,?,?,?)',
          [pid, serverId, raw['section'], raw['extId'], raw['addedTs'] ?? 0],
        );
        favoritesMerged++;
      }

      for (final raw in (snapshot['progress'] as List? ?? const [])) {
        if (raw is! Map<String, dynamic>) continue;
        final fp = raw['serverFingerprint'] as String?;
        final serverId = fp == null ? null : fpToServerId[fp];
        if (serverId == null) {
          if (fp != null) unmatched.add(fp);
          continue;
        }
        final pid = resolveProfileId(
          raw['profileName'] as String?,
          raw['profileRole'] as String?,
        );
        final section = raw['section'] as String?;
        final extId = raw['extId'] as String?;
        if (section == null || extId == null) continue;
        final episodeId = raw['episodeId'] as String?;
        final key =
            '$serverId|$section|$extId${episodeId == null || episodeId.isEmpty ? '' : '|$episodeId'}';
        final incomingUpdated = (raw['updated'] as int?) ?? 0;
        final existing = repo.db.select(
          'SELECT updated FROM progress WHERE profile_id=? AND key=?',
          [pid, key],
        );
        if (existing.isEmpty ||
            incomingUpdated >= ((existing.first['updated'] as int?) ?? 0)) {
          repo.db.execute(
            'INSERT OR REPLACE INTO progress(profile_id,key,position_ms,duration_ms,updated) VALUES(?,?,?,?,?)',
            [
              pid,
              key,
              raw['positionMs'] ?? 0,
              raw['durationMs'] ?? 0,
              incomingUpdated,
            ],
          );
          progressMerged++;
        }
      }

      for (final raw in (snapshot['watchedEpisodes'] as List? ?? const [])) {
        if (raw is! Map<String, dynamic>) continue;
        final fp = raw['serverFingerprint'] as String?;
        final serverId = fp == null ? null : fpToServerId[fp];
        if (serverId == null) {
          if (fp != null) unmatched.add(fp);
          continue;
        }
        final pid = resolveProfileId(
          raw['profileName'] as String?,
          raw['profileRole'] as String?,
        );
        repo.db.execute(
          'INSERT INTO watched_episodes(profile_id,server_id,series_key,episode_id,watched_ts) VALUES(?,?,?,?,?) '
          'ON CONFLICT(profile_id,server_id,series_key,episode_id) DO UPDATE SET watched_ts=MAX(watched_ts, excluded.watched_ts)',
          [
            pid,
            serverId,
            raw['seriesKey'],
            raw['episodeId'],
            raw['watchedTs'] ?? 0,
          ],
        );
        watchedMerged++;
      }

      for (final raw in (snapshot['categoryPrefs'] as List? ?? const [])) {
        if (raw is! Map<String, dynamic>) continue;
        final fp = raw['serverFingerprint'] as String?;
        final serverId = fp == null ? null : fpToServerId[fp];
        if (serverId == null) {
          if (fp != null) unmatched.add(fp);
          continue;
        }
        repo.db.execute(
          'INSERT OR REPLACE INTO category_prefs(server_id,section,ext_id,sort_order,hidden,locked) '
          'VALUES(?,?,?,?,?,?)',
          [
            serverId,
            raw['section'],
            raw['extId'],
            raw['sortOrder'],
            raw['hidden'] ?? 0,
            raw['locked'] ?? 0,
          ],
        );
      }

      repo.db.execute('COMMIT');
    } catch (_) {
      repo.db.execute('ROLLBACK');
      rethrow;
    }

    return CloudSyncMergeReport(
      profilesMerged: profilesMerged,
      favoritesMerged: favoritesMerged,
      progressMerged: progressMerged,
      watchedMerged: watchedMerged,
      settingsMerged: settingsMerged,
      unmatchedServers: unmatched.length,
    );
  }

  Uri _webdavTargetUri(CloudSyncConfig config) {
    final base = config.endpointUrl.trim();
    if (base.isEmpty) {
      throw const CloudSyncException('WebDAV sunucu adresi girilmelidir.');
    }
    final parsed = Uri.tryParse(base);
    if (parsed == null || !parsed.hasScheme || !parsed.hasAuthority) {
      throw const CloudSyncException('Geçerli bir WebDAV URL adresi girin.');
    }
    final normalizedBase = base.endsWith('/') ? base : '$base/';
    final rel = config.remotePath.trim().replaceFirst(RegExp(r'^/+'), '');
    return Uri.parse('$normalizedBase${rel.isEmpty ? 'tamga-play-sync.json' : rel}');
  }

  Map<String, String> _webdavHeaders(CloudSyncConfig config, String? secret) {
    final headers = <String, String>{};
    if (config.username.trim().isNotEmpty && secret != null && secret.isNotEmpty) {
      final token = base64Encode(utf8.encode('${config.username.trim()}:$secret'));
      headers['Authorization'] = 'Basic $token';
    } else if (secret != null && secret.isNotEmpty) {
      headers['Authorization'] = 'Bearer $secret';
    }
    return headers;
  }

  Future<String> _requireOAuthToken(CloudProviderType provider) async {
    final token = await _credentials.readSecret(_secretKey);
    if (token == null || token.trim().isEmpty) {
      throw CloudSyncException(
        '${provider.label} için OAuth erişim belirteci girilmedi.',
      );
    }
    return token.trim();
  }

  /// Seçili bulut sağlayıcı bağlantısını doğrular.
  Future<String> testConnection({CloudSyncConfig? overrideConfig}) async {
    final config = overrideConfig ?? loadConfig();
    switch (config.provider) {
      case CloudProviderType.webdav:
        final secret = await _credentials.readSecret(_secretKey);
        final uri = _webdavTargetUri(config);
        final headers = _webdavHeaders(config, secret);
        final res = await _client.head(uri, headers: headers);
        if (res.statusCode == 401 || res.statusCode == 403) {
          throw CloudSyncException(
            'WebDAV kimlik doğrulaması reddedildi (HTTP ${res.statusCode}).',
          );
        }
        if (res.statusCode == 404 || (res.statusCode >= 200 && res.statusCode < 300)) {
          return res.statusCode == 404
              ? 'WebDAV bağlantısı başarılı (uzak yedek dosyası henüz oluşturulmadı).'
              : 'WebDAV bağlantısı doğrulandı ve mevcut yedek dosyası bulundu.';
        }
        throw CloudSyncException('WebDAV yanıtı beklenmedik: HTTP ${res.statusCode}');

      case CloudProviderType.googleDrive:
        final token = await _requireOAuthToken(config.provider);
        final res = await _client.get(
          Uri.parse('https://www.googleapis.com/drive/v3/about?fields=user'),
          headers: {'Authorization': 'Bearer $token'},
        );
        if (res.statusCode >= 200 && res.statusCode < 300) {
          return 'Google Drive bağlantısı doğrulandı.';
        }
        throw CloudSyncException(
          'Google Drive doğrulaması başarısız (HTTP ${res.statusCode}).',
        );

      case CloudProviderType.oneDrive:
        final token = await _requireOAuthToken(config.provider);
        final res = await _client.get(
          Uri.parse('https://graph.microsoft.com/v1.0/me/drive/special/approot'),
          headers: {'Authorization': 'Bearer $token'},
        );
        if (res.statusCode >= 200 && res.statusCode < 300) {
          return 'Microsoft OneDrive AppRoot bağlantısı doğrulandı.';
        }
        throw CloudSyncException(
          'Microsoft OneDrive doğrulaması başarısız (HTTP ${res.statusCode}).',
        );
    }
  }

  /// Yerel profil, favori, ilerleme ve güvenli ayarları kullanıcının bulut hesabına yükler.
  Future<int> push({CloudSyncConfig? overrideConfig}) async {
    final config = overrideConfig ?? loadConfig();
    final payload = jsonEncode(buildSnapshot());
    final bytes = utf8.encode(payload);

    switch (config.provider) {
      case CloudProviderType.webdav:
        final secret = await _credentials.readSecret(_secretKey);
        final uri = _webdavTargetUri(config);
        final res = await _client.put(
          uri,
          headers: {
            ..._webdavHeaders(config, secret),
            'Content-Type': 'application/json; charset=utf-8',
          },
          body: bytes,
        );
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw CloudSyncException(
            'WebDAV yükleme başarısız (HTTP ${res.statusCode}).',
          );
        }

      case CloudProviderType.googleDrive:
        final token = await _requireOAuthToken(config.provider);
        final fileName = config.remotePath.trim().isEmpty
            ? 'tamga-play-sync.json'
            : config.remotePath.trim();
        final existingId = await _findGoogleDriveFileId(token, fileName);
        if (existingId != null) {
          final res = await _client.patch(
            Uri.parse(
              'https://www.googleapis.com/upload/drive/v3/files/$existingId?uploadType=media',
            ),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json; charset=utf-8',
            },
            body: bytes,
          );
          if (res.statusCode < 200 || res.statusCode >= 300) {
            throw CloudSyncException(
              'Google Drive güncelleme başarısız (HTTP ${res.statusCode}).',
            );
          }
        } else {
          const boundary = 'tamga_play_sync_boundary';
          final metadata = jsonEncode({
            'name': fileName,
            'parents': ['appDataFolder'],
          });
          final multipartBody = '--$boundary\r\n'
              'Content-Type: application/json; charset=UTF-8\r\n\r\n'
              '$metadata\r\n'
              '--$boundary\r\n'
              'Content-Type: application/json; charset=UTF-8\r\n\r\n'
              '$payload\r\n'
              '--$boundary--';
          final res = await _client.post(
            Uri.parse(
              'https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart',
            ),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'multipart/related; boundary=$boundary',
            },
            body: utf8.encode(multipartBody),
          );
          if (res.statusCode < 200 || res.statusCode >= 300) {
            throw CloudSyncException(
              'Google Drive yükleme başarısız (HTTP ${res.statusCode}).',
            );
          }
        }

      case CloudProviderType.oneDrive:
        final token = await _requireOAuthToken(config.provider);
        final fileName = Uri.encodeComponent(
          config.remotePath.trim().isEmpty
              ? 'tamga-play-sync.json'
              : config.remotePath.trim(),
        );
        final res = await _client.put(
          Uri.parse(
            'https://graph.microsoft.com/v1.0/me/drive/special/approot:/$fileName:/content',
          ),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json; charset=utf-8',
          },
          body: bytes,
        );
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw CloudSyncException(
            'Microsoft OneDrive yükleme başarısız (HTTP ${res.statusCode}).',
          );
        }
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    settings.write('cloud_sync_last_ts', '$now');
    return now;
  }

  /// Kullanıcının bulut hesabından eşitleme paketini indirip yerel verilerle birleştirir.
  Future<CloudSyncMergeReport> pull({CloudSyncConfig? overrideConfig}) async {
    final config = overrideConfig ?? loadConfig();
    String body;

    switch (config.provider) {
      case CloudProviderType.webdav:
        final secret = await _credentials.readSecret(_secretKey);
        final uri = _webdavTargetUri(config);
        final res = await _client.get(uri, headers: _webdavHeaders(config, secret));
        if (res.statusCode == 404) {
          throw const CloudSyncException(
            'Bulutta henüz eşitleme dosyası bulunamadı. Önce "Buluta yükle" çalıştırın.',
          );
        }
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw CloudSyncException(
            'WebDAV indirme başarısız (HTTP ${res.statusCode}).',
          );
        }
        body = utf8.decode(res.bodyBytes);

      case CloudProviderType.googleDrive:
        final token = await _requireOAuthToken(config.provider);
        final fileName = config.remotePath.trim().isEmpty
            ? 'tamga-play-sync.json'
            : config.remotePath.trim();
        final fileId = await _findGoogleDriveFileId(token, fileName);
        if (fileId == null) {
          throw const CloudSyncException(
            'Google Drive appDataFolder içinde eşitleme dosyası bulunamadı.',
          );
        }
        final res = await _client.get(
          Uri.parse('https://www.googleapis.com/drive/v3/files/$fileId?alt=media'),
          headers: {'Authorization': 'Bearer $token'},
        );
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw CloudSyncException(
            'Google Drive indirme başarısız (HTTP ${res.statusCode}).',
          );
        }
        body = utf8.decode(res.bodyBytes);

      case CloudProviderType.oneDrive:
        final token = await _requireOAuthToken(config.provider);
        final fileName = Uri.encodeComponent(
          config.remotePath.trim().isEmpty
              ? 'tamga-play-sync.json'
              : config.remotePath.trim(),
        );
        final res = await _client.get(
          Uri.parse(
            'https://graph.microsoft.com/v1.0/me/drive/special/approot:/$fileName:/content',
          ),
          headers: {'Authorization': 'Bearer $token'},
        );
        if (res.statusCode == 404) {
          throw const CloudSyncException(
            'Microsoft OneDrive içinde eşitleme dosyası bulunamadı.',
          );
        }
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw CloudSyncException(
            'Microsoft OneDrive indirme başarısız (HTTP ${res.statusCode}).',
          );
        }
        body = utf8.decode(res.bodyBytes);
    }

    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const CloudSyncException('Bulut eşitleme dosyası geçersiz JSON biçiminde.');
    }
    final report = applySnapshot(decoded);
    settings.write('cloud_sync_last_ts', '${DateTime.now().millisecondsSinceEpoch}');
    return report;
  }

  Future<String?> _findGoogleDriveFileId(String token, String fileName) async {
    final query = Uri.encodeQueryComponent("name = '$fileName' and trashed = false");
    final res = await _client.get(
      Uri.parse(
        'https://www.googleapis.com/drive/v3/files?spaces=appDataFolder&fields=files(id,name)&q=$query',
      ),
      headers: {'Authorization': 'Bearer $token'},
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw CloudSyncException(
        'Google Drive dosya listesi alınamadı (HTTP ${res.statusCode}).',
      );
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    if (decoded is! Map<String, dynamic>) return null;
    final files = decoded['files'];
    if (files is! List || files.isEmpty) return null;
    final first = files.first;
    return first is Map<String, dynamic> ? first['id'] as String? : null;
  }
}
