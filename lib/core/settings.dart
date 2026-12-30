import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart' show Database;

import 'models.dart';
import 'playback_engine.dart';
import 'screensaver_controller.dart';
import 'util/controls_hide_timer.dart';

/// Anahtar/değer ayarlar (SQLite `settings` tablosu).
class SettingsStore {
  SettingsStore(this._db);
  final Database _db;

  String? read(String k) {
    final r = _db.select('SELECT value FROM settings WHERE key=?', [k]);
    return r.isEmpty ? null : r.first['value'] as String?;
  }

  void write(String k, String? v) => v == null
      ? _db.execute('DELETE FROM settings WHERE key=?', [k])
      : _db.execute('INSERT OR REPLACE INTO settings(key,value) VALUES(?,?)', [k, v]);

  int _int(String k, int d) => int.tryParse(read(k) ?? '') ?? d;
  bool _bool(String k, bool d) => (read(k) ?? (d ? '1' : '0')) == '1';

  QualityProfile get quality => QualityProfile.values.firstWhere(
      (e) => e.name == read('quality'), orElse: () => QualityProfile.balanced);
  set quality(QualityProfile v) => write('quality', v.name);

  PlaybackEnginePreference get playbackEngine =>
      PlaybackEnginePreference.parse(read('playback_engine'));
  set playbackEngine(PlaybackEnginePreference value) =>
      write('playback_engine', value.name);

  PlaybackEnginePreference playbackEngineFor(String scope) =>
      PlaybackEnginePreference.parse(read('playback_engine_$scope') ?? read('playback_engine'));

  void setPlaybackEngineFor(String scope, PlaybackEnginePreference value) =>
      write('playback_engine_$scope', value.name);

  String? focusedItem(String scope) => read('focus_item_$scope');

  double? scrollOffset(String scope) =>
      double.tryParse(read('scroll_offset_$scope') ?? '');

  void rememberPosition(String scope, {required String itemId, required double offset}) {
    write('focus_item_$scope', itemId);
    write('scroll_offset_$scope', offset.toStringAsFixed(2));
  }

  /// Canlı yayın URL biçimi: 'ts' (daha uyumlu/hafif) veya 'm3u8'.
  String get liveFormat => read('live_format') ?? 'ts';
  set liveFormat(String v) => write('live_format', v);

  /// Tercih edilen görüntü oranı (oynatıcıda hatırlanır).
  AspectMode get aspectMode => AspectMode.values.firstWhere(
        (e) => e.name == read('aspect_mode'),
        orElse: () => AspectMode.fit,
      );
  set aspectMode(AspectMode v) => write('aspect_mode', v.name);

  /// Tüm oynatıcılarda alt kontrol barının otomatik gizlenme süresi (sn).
  int get controlsHideSeconds {
    final raw = int.tryParse(read('controls_hide_seconds') ?? '');
    if (raw != null && kControlsHideSecondsOptions.contains(raw)) return raw;
    return kDefaultControlsHideSeconds;
  }

  set controlsHideSeconds(int seconds) {
    final normalized = kControlsHideSecondsOptions.contains(seconds)
        ? seconds
        : kDefaultControlsHideSeconds;
    write('controls_hide_seconds', '$normalized');
  }

  /// Yayın izlenmiyorken Tamga Cinema Ekran Koruyucusunun devreye girme süresi (dk).
  /// `0` = Kapalı, varsayılan `10` dakika.
  int get screensaverMinutes {
    final raw = int.tryParse(read('screensaver_minutes') ?? '');
    if (raw != null && kScreensaverMinuteOptions.contains(raw)) return raw;
    return kDefaultScreensaverMinutes;
  }

  set screensaverMinutes(int minutes) {
    final normalized = kScreensaverMinuteOptions.contains(minutes)
        ? minutes
        : kDefaultScreensaverMinutes;
    write('screensaver_minutes', '$normalized');
  }

  /// Düşük bellek modu: Xtream içeriğini kategori kategori çeker (tepe RAM düşer, süre uzar).
  bool get lowMemorySync => _bool('low_mem_sync', false);
  set lowMemorySync(bool v) => write('low_mem_sync', v ? '1' : '0');

  SubStyle get subStyle => SubStyle(
        color: _int('sub_color', 0xFFFFFFFF),
        size: _int('sub_size', 32).toDouble(),
        box: _bool('sub_box', false),
        backgroundOpacity:
            (int.tryParse(read('sub_background_opacity') ?? '') ?? 72).clamp(0, 100) / 100,
        outline: _bool('sub_outline', true),
        // Eski kayıtlarda ayrı gölge anahtarı yok: önceki tek anahtarı izler.
        shadow: _bool('sub_shadow', _bool('sub_outline', true)),
        position: _int('sub_position', 0).clamp(0, 2).toInt(),
      );
  set subStyle(SubStyle s) {
    write('sub_color', '${s.color}');
    write('sub_size', '${s.size.round()}');
    write('sub_box', s.box ? '1' : '0');
    write('sub_background_opacity', '${(s.backgroundOpacity.clamp(0, 1) * 100).round()}');
    write('sub_outline', s.outline ? '1' : '0');
    write('sub_shadow', s.shadow ? '1' : '0');
    write('sub_position', '${s.position.clamp(0, 2)}');
  }
}

/// 4 haneli ebeveyn PIN'i. Tuzlu SHA-256 saklar.
/// NOT: 4 hane çevrimdışı kaba kuvvete dayanıklı değildir; bu bir ebeveyn
/// kolaylığıdır, güvenlik sınırı değildir.
class PinService {
  PinService(this._s);
  final SettingsStore _s;
  final _unlocked = <int>{}; // oturum boyunca açılmış kategori id'leri (yalnız RAM)
  int _fails = 0;
  DateTime? _lockedUntil;

  bool get isSet => _s.read('pin_hash') != null;
  bool get isLockedOut =>
      _lockedUntil != null && DateTime.now().isBefore(_lockedUntil!);

  String _hash(String salt, String pin) =>
      sha256.convert(utf8.encode('$salt:$pin')).toString();

  void setPin(String pin) {
    final salt = Random.secure().nextInt(1 << 32).toRadixString(16);
    _s.write('pin_salt', salt);
    _s.write('pin_hash', _hash(salt, pin));
    _unlocked.clear();
  }

  void clear() {
    _s.write('pin_salt', null);
    _s.write('pin_hash', null);
  }

  bool verify(String pin) {
    if (isLockedOut) return false;
    final ok = _hash(_s.read('pin_salt') ?? '', pin) == _s.read('pin_hash');
    if (ok) {
      _fails = 0;
    } else if (++_fails >= 5) {
      // 5 hatalı denemeden sonra 30 sn bekleme
      _lockedUntil = DateTime.now().add(const Duration(seconds: 30));
      _fails = 0;
    }
    return ok;
  }

  bool isUnlocked(int categoryId) => _unlocked.contains(categoryId);
  void markUnlocked(int categoryId) => _unlocked.add(categoryId);
}
