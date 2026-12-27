import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cloud_sync.dart';
import '../../core/models.dart';
import '../../core/playback_engine.dart';
import '../../core/tamga_themes.dart';
import '../player/player_service.dart';
import '../../core/providers.dart';
import '../common/cinema.dart';
import '../common/pin_dialog.dart';
import '../common/widgets.dart';
import 'backup_service.dart';
import 'cloud_sync_page.dart';
import 'family_profiles_page.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});
  @override
  ConsumerState<SettingsPage> createState() => _State();
}

class _State extends ConsumerState<SettingsPage> {
  Future<void> _export() async {
    final json = const JsonEncoder.withIndent('  ').convert(BackupService.export(ref.read(repoProvider)));
    final bytes = Uint8List.fromList(utf8.encode(json));
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Yedeği kaydet',
      fileName: 'iptv_yedek.json',
      bytes: bytes, // mobilde dosyayı bu yazar
    );
    // Masaüstünde saveFile yalnız yol döndürür; dosyayı biz yazarız.
    if (path != null && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      await File(path).writeAsBytes(bytes);
    }
    if (mounted && path != null) snack(context, 'Yedek kaydedildi. Dosyada şifreler açık yazılıdır; paylaşmayın.');
  }

  Future<void> _import() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.any, withData: true);
    final f = r?.files.single;
    if (f == null) return;
    try {
      final bytes = f.bytes ?? await File(f.path!).readAsBytes();
      final n = BackupService.import(
          ref.read(repoProvider), jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>);
      if (mounted) {
        snack(context, 'Geri yüklendi ($n sunucu eklendi). İçeriği görmek için listeyi yenileyin.');
      }
    } catch (e) {
      if (mounted) snack(context, 'Yedek okunamadı: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.read(settingsProvider);
    final pin = ref.read(pinProvider);
    final repo = ref.read(repoProvider);
    final activeProfile = repo.activeProfile();
    final cloudConfig = CloudSyncService(repo: repo, settings: s).loadConfig();
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: const Text('Ayarlar')),
      body: CinemaBackdrop(
       child: SafeArea(
        child: Center(
         child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListView(children: [
          const CinemaSectionTitle('Tamga Family'),
          ListTile(
            leading: Icon(
              activeProfile.kidsRestricted ? Icons.child_care : Icons.groups_outlined,
            ),
            title: const Text('Kullanıcı profilleri'),
            subtitle: Text(
              'Aktif: ${activeProfile.name} (${activeProfile.role.label})',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              await Navigator.push<void>(
                context,
                MaterialPageRoute<void>(builder: (_) => const FamilyProfilesPage()),
              );
              if (mounted) setState(() {});
            },
          ),
          const Divider(),
          const CinemaSectionTitle('Görünüm'),
          ListTile(
            leading: const Icon(Icons.palette_outlined),
            title: const Text('Tema seçimi'),
            subtitle: Text(tamgaPalettes[tamgaThemeIndex.value].name),
            onTap: () async {
              await showDialog<void>(context: context, builder: (dialogContext) =>
                AlertDialog(
                  title: const Text('Tamga Play renk paletleri'),
                  content: SizedBox(width: 430, height: 440, child: ListView.builder(
                    itemCount: tamgaPalettes.length,
                    itemBuilder: (context, i) {
                      final palette = tamgaPalettes[i];
                      return ListTile(
                        autofocus: i == tamgaThemeIndex.value,
                        leading: CircleAvatar(backgroundColor: palette.background,
                          child: Icon(Icons.circle, color: palette.accent)),
                        title: Text(palette.name),
                        trailing: i == tamgaThemeIndex.value ? const Icon(Icons.check) : null,
                        onTap: () {
                          repo.setActiveProfileTheme(i);
                          tamgaThemeIndex.value = i;
                          Navigator.pop(dialogContext);
                        },
                      );
                    },
                  )),
                  actions: [TextButton(onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('Kapat'))],
                ),
              );
              if (mounted) setState(() {});
            },
          ),
          const Divider(),
        const CinemaSectionTitle('Oynatma'),
          ListTile(
            leading: const Icon(Icons.settings_input_component_outlined),
            title: const Text('Oynatma motoru'),
            subtitle: const Text(
              'Otomatik: Android Leanback TV\'lerde Media3, telefonlarda libmpv. '
              'Tercih bu cihazda saklanır.',
            ),
            trailing: DropdownButton<PlaybackEnginePreference>(
              value: s.playbackEngine,
              items: [
                for (final preference in PlaybackEnginePreference.values)
                  DropdownMenuItem(value: preference, child: Text(preference.label)),
              ],
              onChanged: (preference) {
                if (preference == null) return;
                setState(() => s.playbackEngine = preference);
              },
            ),
          ),
        ListTile(
          leading: const Icon(Icons.video_settings_outlined),
          title: const Text('Video çözümleme modu'),
          subtitle: const Text('Yalnızca libmpv motorunda geçerlidir. Media3 çözümlemeyi kendisi seçer.'),
          trailing: DropdownButton<VideoDecoderMode>(
            value: VideoDecoderMode.values.firstWhere(
              (m) => m.name == s.read('video_decoder_mode'),
              orElse: () => VideoDecoderMode.automatic,
            ),
            items: [for (final m in VideoDecoderMode.values)
              DropdownMenuItem(value: m, child: Text(m.label))],
            onChanged: (m) {
              if (m == null) return;
              s.write('video_decoder_mode', m.name);
              setState(() {});
            },
          ),
        ),
        ListTile(
          title: const Text('Görüntü iyileştirme'),
          subtitle: const Text('Yalnızca libmpv motorunda uygulanır; cihaz zorlanırsa kalite düşürülür.'),
          trailing: DropdownButton<QualityProfile>(
            value: s.quality,
            items: [for (final q in QualityProfile.values) DropdownMenuItem(value: q, child: Text(q.label))],
            onChanged: (q) => setState(() => s.quality = q ?? s.quality),
          ),
        ),
        ListTile(
          title: const Text('Canlı yayın biçimi'),
          subtitle: const Text('TS çoğu panelde en uyumlu/hafif seçenektir.'),
          trailing: DropdownButton<String>(
            value: s.liveFormat,
            items: const [
              DropdownMenuItem(value: 'ts', child: Text('TS')),
              DropdownMenuItem(value: 'm3u8', child: Text('M3U8 (HLS)')),
            ],
            onChanged: (v) => setState(() => s.liveFormat = v ?? 'ts'),
          ),
        ),
        SwitchListTile(
          title: const Text('Düşük bellek modu'),
          subtitle: const Text('Büyük Xtream listelerini kategori kategori çeker: daha az RAM, daha uzun süre.'),
          value: s.lowMemorySync,
          onChanged: (v) => setState(() => s.lowMemorySync = v),
        ),
        const Divider(),
        const CinemaSectionTitle('Ebeveyn kontrolü'),
        ListTile(
          leading: const Icon(Icons.lock_outline),
          title: Text(pin.isSet ? 'PIN\'i değiştir' : 'PIN belirle'),
          subtitle: const Text('Kategorileri, kategori düzenleme ekranından kilitleyebilirsiniz.'),
          onTap: () async {
            if (pin.isSet && !await askPin(context, pin, title: 'Mevcut PIN')) return;
            if (!mounted) return;
            await createPin(context, pin);
            if (mounted) setState(() {});
          },
        ),
        if (pin.isSet)
          ListTile(
            leading: const Icon(Icons.lock_open),
            title: const Text('PIN\'i kaldır'),
            onTap: () async {
              if (!await askPin(context, pin, title: 'PIN\'i kaldırmak için girin')) return;
              pin.clear();
              if (mounted) setState(() {});
            },
          ),
        const Divider(),
        const CinemaSectionTitle('Yedekleme ve Bulut'),
        ListTile(
          leading: const Icon(Icons.cloud_sync_outlined),
          title: const Text('Kendi bulut hesabıyla eşitle'),
          subtitle: Text(
            cloudConfig.enabled
                ? '${cloudConfig.provider.label} etkin (IPTV şifreleri gönderilmez)'
                : 'İsteğe bağlı: WebDAV, Google Drive veya Microsoft OneDrive',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            await Navigator.push<void>(
              context,
              MaterialPageRoute<void>(builder: (_) => const CloudSyncPage()),
            );
            if (mounted) setState(() {});
          },
        ),
        ListTile(
          leading: const Icon(Icons.upload_file),
          title: const Text('Ayarları yedekle (JSON)'),
          subtitle: const Text('Sunucu profilleri, favoriler, kategori sırası/gizleme/kilitleri'),
          onTap: _export,
        ),
        ListTile(
          leading: const Icon(Icons.download),
          title: const Text('Yedekten geri yükle'),
          onTap: _import,
        ),
      ]),
         ),
        ),
       ),
      ),
    );
  }
}
