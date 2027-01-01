import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const String kTamgaVersionName = '1.04';
const int kTamgaVersionCode = 25;
const String kGitHubOwner = 'redst4r19';
const String kGitHubRepo = 'Tamga_Play';

class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.versionLabel,
    required this.releaseName,
    required this.notes,
    required this.apkUrl,
    required this.apkFileName,
    required this.apkSizeBytes,
    required this.htmlUrl,
    required this.isNewer,
  });

  final String tagName;
  final String versionLabel;
  final String releaseName;
  final String notes;
  final String apkUrl;
  final String apkFileName;
  final int apkSizeBytes;
  final String htmlUrl;
  final bool isNewer;
}

class AppUpdaterException implements Exception {
  const AppUpdaterException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// GitHub Releases üzerinden yeni sürümü kontrol edip APK indirerek Android
/// FileProvider + REQUEST_INSTALL_PACKAGES ile mevcut uygulamanın üzerine
/// (verileri silmeden) güncelleyen servis.
class AppUpdaterService {
  AppUpdaterService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const _channel = MethodChannel('tamga/updater');

  /// Sürüm metinlerini sayısal olarak karşılaştırır (örn. "v1.02" > "1.01").
  static int compareVersions(String a, String b) {
    List<int> parse(String raw) {
      final clean = raw.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
      final nums = RegExp(r'\d+')
          .allMatches(clean)
          .map((m) => int.tryParse(m.group(0) ?? '0') ?? 0)
          .toList();
      return nums.isEmpty ? [0] : nums;
    }

    final pa = parse(a);
    final pb = parse(b);
    final len = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < len; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  Future<AppReleaseInfo?> checkForUpdate({
    String currentVersion = kTamgaVersionName,
    String owner = kGitHubOwner,
    String repo = kGitHubRepo,
  }) async {
    final headers = const {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'TamgaPlayer/$kTamgaVersionName',
    };
    http.Response res = await _client.get(
      Uri.parse('https://api.github.com/repos/$owner/$repo/releases/latest'),
      headers: headers,
    );
    Map<String, dynamic>? release;
    if (res.statusCode == 200) {
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is Map<String, dynamic>) release = decoded;
    } else if (res.statusCode == 404) {
      // Yalnızca pre-release varsa releases listesinden en yenisini al.
      res = await _client.get(
        Uri.parse('https://api.github.com/repos/$owner/$repo/releases?per_page=5'),
        headers: headers,
      );
      if (res.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(res.bodyBytes));
        if (decoded is List && decoded.isNotEmpty && decoded.first is Map<String, dynamic>) {
          release = decoded.first as Map<String, dynamic>;
        }
      } else {
        throw AppUpdaterException('Güncelleme kontrol edilemedi (HTTP ${res.statusCode}).');
      }
    } else {
      throw AppUpdaterException('GitHub Releases yanıt vermedi (HTTP ${res.statusCode}).');
    }

    if (release == null) return null;

    final tag = (release['tag_name'] as String?)?.trim() ?? '';
    final name = (release['name'] as String?)?.trim() ?? tag;
    final notes = (release['body'] as String?)?.trim() ?? '';
    final htmlUrl = (release['html_url'] as String?) ?? '';
    final assets = release['assets'] as List? ?? const [];

    Map<String, dynamic>? apkAsset;
    for (final raw in assets) {
      if (raw is! Map<String, dynamic>) continue;
      final fileName = (raw['name'] as String? ?? '').toLowerCase();
      if (fileName.endsWith('.apk')) {
        apkAsset = raw;
        break;
      }
    }
    if (apkAsset == null) return null;

    final apkUrl = (apkAsset['browser_download_url'] as String?) ?? '';
    if (apkUrl.isEmpty) return null;

    final versionLabel = tag.replaceFirst(RegExp(r'^[vV]'), '');
    final isNewer = compareVersions(versionLabel, currentVersion) > 0;

    return AppReleaseInfo(
      tagName: tag,
      versionLabel: versionLabel,
      releaseName: name.isEmpty ? tag : name,
      notes: notes,
      apkUrl: apkUrl,
      apkFileName: (apkAsset['name'] as String?) ?? 'Tamga-Player-Update.apk',
      apkSizeBytes: (apkAsset['size'] as int?) ?? 0,
      htmlUrl: htmlUrl,
      isNewer: isNewer,
    );
  }

  /// APK dosyasını uygulama önbelleğine indirir ve ilerlemeyi [0..1] olarak bildirir.
  Future<File> downloadApk(
    AppReleaseInfo info, {
    void Function(double progress, int received, int total)? onProgress,
    Directory? targetDirectory,
  }) async {
    final dir = targetDirectory ?? await getApplicationSupportDirectory();
    final updatesDir = Directory(p.join(dir.path, 'updates'));
    await updatesDir.create(recursive: true);
    final safeName = info.apkFileName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final outFile = File(p.join(updatesDir.path, safeName));

    final request = http.Request('GET', Uri.parse(info.apkUrl))
      ..headers['User-Agent'] = 'TamgaPlayer/$kTamgaVersionName';
    final streamed = await _client.send(request);
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      throw AppUpdaterException('APK indirilemedi (HTTP ${streamed.statusCode}).');
    }

    final total = streamed.contentLength ?? info.apkSizeBytes;
    var received = 0;
    final sink = outFile.openWrite();
    try {
      await for (final chunk in streamed.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (onProgress != null && total > 0) {
          onProgress((received / total).clamp(0.0, 1.0).toDouble(), received, total);
        }
      }
      await sink.flush();
    } catch (_) {
      await sink.close();
      if (await outFile.exists()) await outFile.delete();
      rethrow;
    }
    await sink.close();
    return outFile;
  }

  Future<bool> canInstallPackages() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('canInstallPackages') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> openInstallPermissionSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('openInstallPermissionSettings');
    } on MissingPluginException {
      // Desteklenmeyen platformda sessizce geç.
    }
  }

  Future<void> installApk(String apkPath) async {
    if (!Platform.isAndroid) {
      throw const AppUpdaterException('APK kurulumu yalnızca Android cihazlarda desteklenir.');
    }
    try {
      await _channel.invokeMethod<void>('installApk', {'path': apkPath});
    } on MissingPluginException {
      throw const AppUpdaterException('Android kurulum köprüsü bu derlemede bulunamadı.');
    } on PlatformException catch (e) {
      throw AppUpdaterException(e.message ?? 'APK kurulumu başlatılamadı.');
    }
  }
}
