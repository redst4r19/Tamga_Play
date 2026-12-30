import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app.dart';
import '../../core/app_updater.dart';
import '../../core/cloud_sync.dart';
import '../../core/models.dart';
import '../../core/playback_engine.dart';
import '../../core/providers.dart';
import '../../core/screensaver_controller.dart';
import '../../core/tamga_themes.dart';
import '../../core/tamga_ui_tokens.dart';
import '../../core/util/controls_hide_timer.dart';
import '../common/cinema.dart';
import '../common/pin_dialog.dart';
import '../common/widgets.dart';
import '../dvr/dvr_dialogs.dart';
import '../dvr/recordings_page.dart';
import '../player/player_service.dart';
import 'backup_service.dart';
import 'cloud_sync_page.dart';
import 'family_profiles_page.dart';
import 'theme_selector_page.dart';
import 'update_page.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});
  @override
  ConsumerState<SettingsPage> createState() => _State();
}

class _State extends ConsumerState<SettingsPage> {
  Future<void> _export() async {
    final json = const JsonEncoder.withIndent('  ')
        .convert(BackupService.export(ref.read(repoProvider)));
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
    if (mounted && path != null) {
      snack(context, 'Yedek kaydedildi. Dosyada şifreler açık yazılıdır; paylaşmayın.');
    }
  }

  Future<void> _import() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.any, withData: true);
    final f = r?.files.single;
    if (f == null) return;
    try {
      final bytes = f.bytes ?? await File(f.path!).readAsBytes();
      final n = BackupService.import(
        ref.read(repoProvider),
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
      );
      if (mounted) {
        snack(context, 'Geri yüklendi ($n sunucu eklendi). İçeriği görmek için listeyi yenileyin.');
      }
    } catch (e) {
      if (mounted) snack(context, 'Yedek okunamadı: $e');
    }
  }

  Future<void> _pickDvrStorage() async {
    await showDvrStoragePickerDialog(context, ref);
    if (mounted) setState(() {});
  }

  Future<void> _useLocalDvrStorage() async {
    try {
      final cfg = await ref.read(dvrProvider).useLocalStorage();
      if (mounted) {
        setState(() {});
        snack(context, 'Yerel kayıt klasörü ayarlandı: ${cfg.label}');
      }
    } catch (e) {
      if (mounted) snack(context, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.read(settingsProvider);
    final pin = ref.read(pinProvider);
    final repo = ref.read(repoProvider);
    final dvr = ref.read(dvrProvider);
    final activeProfile = repo.activeProfile();
    final cloudConfig = CloudSyncService(repo: repo, settings: s).loadConfig();
    final dvrStorage = dvr.loadStorageConfig();

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: const Text('Ayarlar')),
      body: CinemaBackdrop(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 920),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
                children: [
                  const CinemaSectionTitle('Tamga Family'),
                  TamgaFocusableTile(
                    autofocus: true,
                    leading: Icon(
                      activeProfile.kidsRestricted
                          ? Icons.child_care
                          : Icons.groups_outlined,
                    ),
                    title: 'Kullanıcı profilleri',
                    subtitle: 'Aktif: ${activeProfile.name} (${activeProfile.role.label})',
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      await Navigator.push<void>(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const FamilyProfilesPage(),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                  const Divider(),
                  const CinemaSectionTitle('Görünüm'),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.palette_outlined),
                    title: 'Tema seçimi',
                    subtitle: '${currentTamgaPalette().name}'
                        '${currentTamgaPalette().isPremiumCollection ? ' • Özel Koleksiyon' : ''}',
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      await Navigator.push<void>(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const ThemeSelectorPage(),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                  _FocusableSettingsFrame(
                    child: ListTile(
                      leading: const Icon(Icons.slideshow_outlined),
                      title: const Text('TR Sinema Ekran Koruyucusu'),
                      subtitle: const Text(
                        'Yayın izlenmiyorken boşta kalınca TR film/dizi vitrini açılır; yayın izlerken ekran asla kararmaz.',
                      ),
                      trailing: DropdownButton<int>(
                        value: s.screensaverMinutes,
                        items: [
                          for (final min in kScreensaverMinuteOptions)
                            DropdownMenuItem(
                              value: min,
                              child: Text(min == 0 ? 'Kapalı' : '$min dk'),
                            ),
                        ],
                        onChanged: (min) {
                          if (min == null) return;
                          setState(() => s.screensaverMinutes = min);
                          tamgaRefreshScreensaverTimer?.call();
                        },
                      ),
                    ),
                  ),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.play_lesson_outlined),
                    title: 'Ekran koruyucuyu şimdi önizle',
                    subtitle: 'TR film ve dizi tanıtım ekran koruyucusunu hemen başlat',
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => launchTamgaScreensaverPreview(context, ref),
                  ),
                  const Divider(),
                  const CinemaSectionTitle('Canlı TV Kayıt (DVR) ve Depolama'),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.usb),
                    title: 'Kayıt Depolama Seç (USB / HDD / Cihaz)',
                    subtitle: dvrStorage.isConfigured
                        ? 'Aktif: ${dvrStorage.label}'
                        : 'Seçilmedi — takılı USB bellek, harici disk veya cihaz klasörü seçin',
                    trailing: const Icon(Icons.folder_open),
                    onTap: _pickDvrStorage,
                  ),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.sd_storage_outlined),
                    title: 'Cihaz içi kayıt klasörünü kullan',
                    subtitle: 'USB takılı değilse uygulamanın yerel kayıt klasörünü kullanır',
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _useLocalDvrStorage,
                  ),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.cloud_queue_outlined),
                    title: 'Bulut DVR Depolama (Google Drive / WebDAV)',
                    subtitle:
                        'Mimari uzantı hazır; OAuth bağlantısı eklenmeden buluta yazılmaz (yerel/USB kayıt aktiftir)',
                    trailing: const Icon(Icons.info_outline),
                    onTap: () => snack(
                      context,
                      'Bulut DVR uzantısı gelecek sürümde OAuth bağlandığında açılacaktır. Şu an USB/HDD ve yerel kayıt tam aktiftir.',
                    ),
                  ),
                  _FocusableSettingsFrame(
                    child: SwitchListTile(
                      secondary: const Icon(Icons.alarm_on_outlined),
                      title: const Text('Kayıtta ekranı uyandır / Arka planda sessiz kaydet'),
                      subtitle: const Text(
                        'Açık: zamanlı kayıtta ekranı uyandırır. Kapalı: arka planda sessiz kaydeder. '
                        'Not: Android 12+ cihazlarda "Tam zamanlı alarm" izni kapalıysa sistem esnek zamanlamaya düşer; fiziksel TV panelini kapatmak OEM izni gerektirdiğinden süre bitince yalnızca WakeLock bırakılır.',
                      ),
                      value: dvrStorage.wakeScreen,
                      onChanged: (v) {
                        dvr.setWakeScreenOnRecord(v);
                        setState(() {});
                      },
                    ),
                  ),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.video_library_outlined),
                    title: 'Kayıtlar ve Zamanlı Planlar',
                    subtitle: 'Devam eden veya biten kayıtları oynatıp ileri-geri sarın',
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push<void>(
                      context,
                      MaterialPageRoute<void>(builder: (_) => const RecordingsPage()),
                    ),
                  ),
                  const Divider(),
                  const CinemaSectionTitle('Oynatma'),
                  _FocusableSettingsFrame(
                    child: ListTile(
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
                            DropdownMenuItem(
                              value: preference,
                              child: Text(preference.label),
                            ),
                        ],
                        onChanged: (preference) {
                          if (preference == null) return;
                          setState(() => s.playbackEngine = preference);
                        },
                      ),
                    ),
                  ),
                  _FocusableSettingsFrame(
                    child: ListTile(
                      leading: const Icon(Icons.video_settings_outlined),
                      title: const Text('Video çözümleme modu'),
                      subtitle: const Text(
                        'Yalnızca libmpv motorunda geçerlidir. Uyumluluk/Yazılım modu TCL siyah ekranını önlemek için yazılım yüzeyini kullanır.',
                      ),
                      trailing: DropdownButton<VideoDecoderMode>(
                        value: VideoDecoderMode.values.firstWhere(
                          (m) => m.name == s.read('video_decoder_mode'),
                          orElse: () => VideoDecoderMode.automatic,
                        ),
                        items: [
                          for (final m in VideoDecoderMode.values)
                            DropdownMenuItem(value: m, child: Text(m.label)),
                        ],
                        onChanged: (m) {
                          if (m == null) return;
                          s.write('video_decoder_mode', m.name);
                          setState(() {});
                        },
                      ),
                    ),
                  ),
                  _FocusableSettingsFrame(
                    child: ListTile(
                      title: const Text('Görüntü iyileştirme'),
                      subtitle: const Text(
                        'Yalnızca libmpv motorunda uygulanır; cihaz zorlanırsa kalite düşürülür.',
                      ),
                      trailing: DropdownButton<QualityProfile>(
                        value: s.quality,
                        items: [
                          for (final q in QualityProfile.values)
                            DropdownMenuItem(value: q, child: Text(q.label)),
                        ],
                        onChanged: (q) => setState(() => s.quality = q ?? s.quality),
                      ),
                    ),
                  ),
                  _FocusableSettingsFrame(
                    child: ListTile(
                      leading: const Icon(Icons.timer_outlined),
                      title: const Text('Alt kontrol barı bekleme süresi'),
                      subtitle: const Text(
                        'Canlı TV, film ve dizilerde kontrol barının ekranda kalma süresi (varsayılan 5 sn).',
                      ),
                      trailing: DropdownButton<int>(
                        value: s.controlsHideSeconds,
                        items: [
                          for (final sec in kControlsHideSecondsOptions)
                            DropdownMenuItem(value: sec, child: Text('$sec sn')),
                        ],
                        onChanged: (sec) {
                          if (sec == null) return;
                          setState(() => s.controlsHideSeconds = sec);
                        },
                      ),
                    ),
                  ),
                  _FocusableSettingsFrame(
                    child: ListTile(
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
                  ),
                  _FocusableSettingsFrame(
                    child: SwitchListTile(
                      title: const Text('Düşük bellek modu'),
                      subtitle: const Text(
                        'Büyük Xtream listelerini kategori kategori çeker: daha az RAM, daha uzun süre.',
                      ),
                      value: s.lowMemorySync,
                      onChanged: (v) => setState(() => s.lowMemorySync = v),
                    ),
                  ),
                  const Divider(),
                  const CinemaSectionTitle('Ebeveyn kontrolü'),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.lock_outline),
                    title: pin.isSet ? 'PIN\'i değiştir' : 'PIN belirle',
                    subtitle: 'Kategorileri, kategori düzenleme ekranından kilitleyebilirsiniz.',
                    onTap: () async {
                      if (pin.isSet &&
                          !await askPin(context, pin, title: 'Mevcut PIN')) {
                        return;
                      }
                      if (!mounted) return;
                      await createPin(context, pin);
                      if (mounted) setState(() {});
                    },
                  ),
                  if (pin.isSet)
                    TamgaFocusableTile(
                      leading: const Icon(Icons.lock_open),
                      title: 'PIN\'i kaldır',
                      onTap: () async {
                        if (!await askPin(context, pin,
                            title: 'PIN\'i kaldırmak için girin')) {
                          return;
                        }
                        pin.clear();
                        if (mounted) setState(() {});
                      },
                    ),
                  const Divider(),
                  const CinemaSectionTitle('Yedekleme, Bulut ve Güncelleme'),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.system_update_outlined),
                    title: 'Güncelleme (V$kTamgaVersionName)',
                    subtitle:
                        'GitHub Releases üzerinden yeni sürümü kontrol et ve silmeden güncelle',
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push<void>(
                      context,
                      MaterialPageRoute<void>(builder: (_) => const UpdatePage()),
                    ),
                  ),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.cloud_sync_outlined),
                    title: 'Kendi bulut hesabıyla eşitle',
                    subtitle: cloudConfig.enabled
                        ? '${cloudConfig.provider.label} etkin (IPTV şifreleri gönderilmez)'
                        : 'İsteğe bağlı: WebDAV, Google Drive veya Microsoft OneDrive',
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      await Navigator.push<void>(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const CloudSyncPage(),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.upload_file),
                    title: 'Ayarları yedekle (JSON)',
                    subtitle:
                        'Sunucu profilleri, favoriler, kategori sırası/gizleme/kilitleri',
                    onTap: _export,
                  ),
                  TamgaFocusableTile(
                    leading: const Icon(Icons.download),
                    title: 'Yedekten geri yükle',
                    onTap: _import,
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

/// Dropdown ve Switch satırlarının da TV kumandasında odaklanınca belirgin
/// kehribar çerçeveyle görünmesini sağlar.
class _FocusableSettingsFrame extends StatefulWidget {
  const _FocusableSettingsFrame({required this.child});
  final Widget child;

  @override
  State<_FocusableSettingsFrame> createState() => _FocusableSettingsFrameState();
}

class _FocusableSettingsFrameState extends State<_FocusableSettingsFrame> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (focused) {
          if (mounted) setState(() => _focused = focused);
        },
        child: AnimatedContainer(
          duration: TamgaUiTokens.focusAnimation,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: _focused
                ? TamgaUiTokens.focusAmber.withValues(alpha: .20)
                : Theme.of(context).cardTheme.color ??
                    TamgaUiTokens.glassSurfaceFor(context),
            border: Border.all(
              color: _focused
                  ? TamgaUiTokens.focusAmber
                  : accent.withValues(alpha: .24),
              width: _focused ? 2.6 : 1.0,
            ),
            boxShadow: _focused
                ? [
                    BoxShadow(
                      color: TamgaUiTokens.focusAmber.withValues(alpha: .32),
                      blurRadius: 12,
                    ),
                  ]
                : null,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
