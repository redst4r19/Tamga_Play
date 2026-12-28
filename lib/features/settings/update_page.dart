import 'package:flutter/material.dart';

import '../../core/app_updater.dart';
import '../../core/tamga_ui_tokens.dart';
import '../common/cinema.dart';
import '../common/widgets.dart';

/// Ayarlar > Güncelleme: GitHub Releases üzerinden yeni sürümü kontrol edip
/// mevcut uygulamayı silmeden (aynı release imzasıyla) üzerine günceller.
class UpdatePage extends StatefulWidget {
  const UpdatePage({super.key});

  @override
  State<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends State<UpdatePage> {
  final _updater = AppUpdaterService();
  bool _checking = false;
  bool _downloading = false;
  double _progress = 0;
  String? _status;
  AppReleaseInfo? _release;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _status = 'GitHub Releases kontrol ediliyor…';
    });
    try {
      final info = await _updater.checkForUpdate();
      if (!mounted) return;
      setState(() {
        _release = info;
        if (info == null) {
          _status = 'Henüz yayınlanmış bir GitHub Release APK\'sı bulunamadı.';
        } else if (info.isNewer) {
          _status = 'Yeni sürüm hazır: ${info.releaseName} (${info.tagName})';
        } else {
          _status = 'Uygulamanız güncel (V$kTamgaVersionName • Derleme $kTamgaVersionCode).';
        }
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'Kontrol edilemedi: $e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _downloadAndInstall() async {
    final info = _release;
    if (info == null) return;
    final permitted = await _updater.canInstallPackages();
    if (!permitted) {
      if (mounted) {
        setState(() {
          _status = 'Üzerine güncelleme için "Bilinmeyen uygulamaları yükle" iznini açın.';
        });
        snack(context, 'Lütfen açılan ekrandan Tamga Player için yükleme iznini verin.');
      }
      await _updater.openInstallPermissionSettings();
      return;
    }

    setState(() {
      _downloading = true;
      _progress = 0;
      _status = 'İndiriliyor: ${info.apkFileName}…';
    });
    try {
      final file = await _updater.downloadApk(
        info,
        onProgress: (p, received, total) {
          if (mounted) {
            setState(() {
              _progress = p;
              final mb = (received / (1024 * 1024)).toStringAsFixed(1);
              final totalMb = (total / (1024 * 1024)).toStringAsFixed(1);
              _status = 'İndiriliyor: $mb / $totalMb MB (%${(p * 100).round()})';
            });
          }
        },
      );
      if (!mounted) return;
      setState(() => _status = 'Kurulum ekranı açılıyor (verileriniz silinmez)…');
      await _updater.installApk(file.path);
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'Güncelleme başarısız: $e');
        snack(context, '$e');
      }
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final release = _release;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: const Text('Uygulama Güncelleme')),
      body: CinemaBackdrop(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.system_update_outlined),
                      title: const Text('Tamga Player V$kTamgaVersionName'),
                      subtitle: const Text(
                        'Sürüm kodu: $kTamgaVersionCode • Kalıcı release imzası ile '
                        'uygulamayı silmeden üzerine güncelleme desteklenir.',
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (_status != null)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _status!,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                color: TamgaUiTokens.textPrimary,
                              ),
                            ),
                            if (_checking || _downloading) ...[
                              const SizedBox(height: 10),
                              LinearProgressIndicator(
                                value: _downloading && _progress > 0 ? _progress : null,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  if (release != null && release.notes.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Sürüm Notları (${release.tagName})',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 6),
                            Text(release.notes),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      FilledButton.icon(
                        autofocus: true,
                        onPressed: (_checking || _downloading) ? null : _check,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Güncellemeleri kontrol et'),
                      ),
                      if (release != null && release.isNewer)
                        FilledButton.icon(
                          onPressed: _downloading ? null : _downloadAndInstall,
                          icon: const Icon(Icons.download_for_offline_outlined),
                          label: Text('İndir ve Güncelle (${release.tagName})'),
                        ),
                    ],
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
