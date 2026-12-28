import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cloud_sync.dart';
import '../../core/providers.dart';
import '../../core/tamga_themes.dart';
import '../common/cinema.dart';
import '../common/widgets.dart';

/// Kullanıcının kendi bulut hesabı (WebDAV / Google Drive / Microsoft OneDrive)
/// üzerinden isteğe bağlı veri eşitleme ekranı.
class CloudSyncPage extends ConsumerStatefulWidget {
  const CloudSyncPage({super.key});

  @override
  ConsumerState<CloudSyncPage> createState() => _CloudSyncPageState();
}

class _CloudSyncPageState extends ConsumerState<CloudSyncPage> {
  late final CloudSyncService _sync = CloudSyncService(
    repo: ref.read(repoProvider),
    settings: ref.read(settingsProvider),
  );

  late CloudSyncConfig _config;
  late final TextEditingController _endpointCtrl;
  late final TextEditingController _pathCtrl;
  late final TextEditingController _usernameCtrl;
  final TextEditingController _secretCtrl = TextEditingController();

  bool _hasSavedSecret = false;
  bool _busy = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _config = _sync.loadConfig();
    _endpointCtrl = TextEditingController(text: _config.endpointUrl);
    _pathCtrl = TextEditingController(text: _config.remotePath);
    _usernameCtrl = TextEditingController(text: _config.username);
    _checkSecret();
  }

  Future<void> _checkSecret() async {
    final hasSecret = await _sync.hasStoredSecret();
    if (mounted) setState(() => _hasSavedSecret = hasSecret);
  }

  @override
  void dispose() {
    _endpointCtrl.dispose();
    _pathCtrl.dispose();
    _usernameCtrl.dispose();
    _secretCtrl.dispose();
    super.dispose();
  }

  CloudSyncConfig _currentFormConfig() => _config.copyWith(
        endpointUrl: _endpointCtrl.text.trim(),
        remotePath: _pathCtrl.text.trim().isEmpty
            ? 'tamga-play-sync.json'
            : _pathCtrl.text.trim(),
        username: _usernameCtrl.text.trim(),
      );

  Future<void> _saveSettings() async {
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    try {
      final updated = _currentFormConfig();
      await _sync.saveConfig(
        updated,
        secret: _secretCtrl.text.trim().isEmpty ? null : _secretCtrl.text.trim(),
      );
      _secretCtrl.clear();
      _config = _sync.loadConfig();
      _hasSavedSecret = await _sync.hasStoredSecret();
      if (mounted) {
        setState(() => _statusMessage = 'Bulut eşitleme ayarları kaydedildi.');
        snack(context, 'Bulut ayarları kaydedildi.');
      }
    } catch (e) {
      if (mounted) setState(() => _statusMessage = 'Kaydedilemedi: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runAction(Future<String> Function() action) async {
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    try {
      final updated = _currentFormConfig();
      await _sync.saveConfig(
        updated,
        secret: _secretCtrl.text.trim().isEmpty ? null : _secretCtrl.text.trim(),
      );
      _secretCtrl.clear();
      final msg = await action();
      _config = _sync.loadConfig();
      _hasSavedSecret = await _sync.hasStoredSecret();
      if (mounted) {
        setState(() => _statusMessage = msg);
        snack(context, msg);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _statusMessage = 'Hata: $e');
        snack(context, '$e');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    await _sync.disconnect();
    _endpointCtrl.clear();
    _usernameCtrl.clear();
    _secretCtrl.clear();
    if (!mounted) return;
    setState(() {
      _config = _sync.loadConfig();
      _hasSavedSecret = false;
      _statusMessage = 'Bulut bağlantısı kaldırıldı. Yerel veriler korundu.';
    });
  }

  String _formatLastSync(int ts) {
    if (ts <= 0) return 'Henüz eşitlenmedi';
    final dt = DateTime.fromMillisecondsSinceEpoch(ts);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.day)}.${two(dt.month)}.${dt.year} ${two(dt.hour)}:${two(dt.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final isWebDav = _config.provider == CloudProviderType.webdav;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: const Text('Bulut Eşitleme')),
      body: CinemaBackdrop(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  const Card(
                    child: ListTile(
                      leading: Icon(Icons.verified_user_outlined),
                      title: Text('Kendi bulut hesabınız — şifreler paylaşılmaz'),
                      subtitle: Text(
                        'Tamga Player kendi bulut depolama hizmetini çalıştırmaz. '
                        'Yalnızca favoriler, izleme ilerlemesi, tema tercihleri, profiller '
                        've uygulama ayarları eşitlenir; IPTV sağlayıcı şifreleri buluta gönderilmez.',
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    title: const Text('İsteğe bağlı bulut eşitlemeyi etkinleştir'),
                    subtitle: Text('Son eşitleme: ${_formatLastSync(_config.lastSyncTs)}'),
                    value: _config.enabled,
                    onChanged: _busy
                        ? null
                        : (v) => setState(() => _config = _config.copyWith(enabled: v)),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<CloudProviderType>(
                    value: _config.provider,
                    decoration: const InputDecoration(
                      labelText: 'Bulut sağlayıcı',
                    ),
                    items: [
                      for (final provider in CloudProviderType.values)
                        DropdownMenuItem(
                          value: provider,
                          child: Text(provider.label),
                        ),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) {
                            if (value == null) return;
                            setState(
                              () => _config = _config.copyWith(provider: value),
                            );
                          },
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _config.provider.subtitle,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  if (isWebDav) ...[
                    TextField(
                      controller: _endpointCtrl,
                      decoration: const InputDecoration(
                        labelText: 'WebDAV klasör URL (HTTPS önerilir)',
                        hintText: 'https://bulut.ornek.com/remote.php/dav/files/kullanici/',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _usernameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'WebDAV kullanıcı adı',
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextField(
                    controller: _pathCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Uzak eşitleme dosya adı',
                      hintText: 'tamga-play-sync.json',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _secretCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: isWebDav
                          ? 'WebDAV uygulama parolası'
                          : '${_config.provider.label} OAuth erişim belirteci',
                      helperText: _hasSavedSecret
                          ? 'Cihazda şifreli kimlik bilgisi kayıtlı (değiştirmek için yeni değer girin).'
                          : 'Android KeyStore ile cihazda şifreli saklanır.',
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      FilledButton.icon(
                        onPressed: _busy ? null : _saveSettings,
                        icon: const Icon(Icons.save_outlined),
                        label: const Text('Kaydet'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => _runAction(() => _sync.testConnection()),
                        icon: const Icon(Icons.wifi_tethering),
                        label: const Text('Bağlantıyı test et'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => _runAction(() async {
                                  await _sync.push();
                                  return 'Veriler buluta başarıyla yüklendi.';
                                }),
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: const Text('Buluta yükle'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => _runAction(() async {
                                  final report = await _sync.pull();
                                  final active = ref.read(repoProvider).activeProfile();
                                  tamgaActiveProfileId.value = active.id;
                                  tamgaThemeIndex.value = active.themeIndex
                                      .clamp(0, tamgaPalettes.length - 1)
                                      .toInt();
                                  return 'Birleştirildi: ${report.profilesMerged} profil, '
                                      '${report.favoritesMerged} favori, '
                                      '${report.progressMerged} ilerleme, '
                                      '${report.watchedMerged} izlenen bölüm.';
                                }),
                        icon: const Icon(Icons.cloud_download_outlined),
                        label: const Text('Buluttan al'),
                      ),
                      TextButton.icon(
                        onPressed: _busy ? null : _disconnect,
                        icon: const Icon(Icons.link_off),
                        label: const Text('Bağlantıyı kaldır'),
                      ),
                    ],
                  ),
                  if (_busy) ...[
                    const SizedBox(height: 16),
                    const LinearProgressIndicator(),
                  ],
                  if (_statusMessage != null) ...[
                    const SizedBox(height: 16),
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.info_outline),
                        title: Text(_statusMessage!),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
