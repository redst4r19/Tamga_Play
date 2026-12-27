import os
import re
import shutil
import xml.etree.ElementTree as ET
from pathlib import Path

# Expose Android's real Leanback feature flag and KeyStore-backed secure storage
# for optional user-owned cloud sync tokens to Flutter.
main_activities = list(Path('android/app/src/main/kotlin').rglob('MainActivity.kt'))
if len(main_activities) != 1:
    raise RuntimeError(f'Expected one generated MainActivity.kt, found {len(main_activities)}')
main_activity = main_activities[0]
source = main_activity.read_text()
if 'tamga/device' not in source:
    class_pattern = r'class MainActivity\s*:\s*FlutterActivity\(\)\s*(?:\{\s*\})?'
    replacement = '''class MainActivity : FlutterActivity() {
    private var lastBackAcceptedMs: Long = 0L
    private var suppressNextBackUp: Boolean = false

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.keyCode == KeyEvent.KEYCODE_BACK || event.keyCode == KeyEvent.KEYCODE_ESCAPE) {
            if (event.repeatCount > 0) return true
            if (event.action == KeyEvent.ACTION_DOWN) {
                val now = android.os.SystemClock.elapsedRealtime()
                if (now - lastBackAcceptedMs < 650L) {
                    suppressNextBackUp = true
                    return true
                }
                lastBackAcceptedMs = now
                suppressNextBackUp = false
            } else if (event.action == KeyEvent.ACTION_UP && suppressNextBackUp) {
                suppressNextBackUp = false
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tamga/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAndroidTv" -> result.success(
                        packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
                    )
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tamga/secure_storage")
            .setMethodCallHandler { call, result ->
                val key = call.argument<String>("key")
                if (key.isNullOrEmpty()) {
                    result.error("INVALID_ARG", "Missing key", null)
                    return@setMethodCallHandler
                }
                try {
                    when (call.method) {
                        "read" -> result.success(readSecureValue(key))
                        "write" -> {
                            val value = call.argument<String>("value") ?: ""
                            writeSecureValue(key, value)
                            result.success(null)
                        }
                        "delete" -> {
                            getSharedPreferences("tamga_secure_prefs", MODE_PRIVATE)
                                .edit().remove(key).apply()
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("SECURE_STORAGE_ERROR", e.message, null)
                }
            }
    }

    private fun getOrCreateSecretKey(): SecretKey {
        val alias = "tamga_cloud_sync_aes_key"
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = keyStore.getKey(alias, null) as? SecretKey
        if (existing != null) return existing
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            throw IllegalStateException("Android KeyStore AES-GCM requires Android 6.0+")
        }
        val keyGenerator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }

    private fun writeSecureValue(key: String, value: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateSecretKey())
        val iv = cipher.iv
        val encrypted = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val combined = ByteArray(1 + iv.size + encrypted.size)
        combined[0] = iv.size.toByte()
        System.arraycopy(iv, 0, combined, 1, iv.size)
        System.arraycopy(encrypted, 0, combined, 1 + iv.size, encrypted.size)
        val encoded = Base64.encodeToString(combined, Base64.NO_WRAP)
        getSharedPreferences("tamga_secure_prefs", MODE_PRIVATE)
            .edit().putString(key, encoded).apply()
    }

    private fun readSecureValue(key: String): String? {
        val encoded = getSharedPreferences("tamga_secure_prefs", MODE_PRIVATE)
            .getString(key, null) ?: return null
        val combined = Base64.decode(encoded, Base64.NO_WRAP)
        if (combined.size < 2) return null
        val ivLen = combined[0].toInt() and 0xFF
        if (combined.size <= 1 + ivLen) return null
        val iv = combined.copyOfRange(1, 1 + ivLen)
        val encrypted = combined.copyOfRange(1 + ivLen, combined.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateSecretKey(), GCMParameterSpec(128, iv))
        return String(cipher.doFinal(encrypted), Charsets.UTF_8)
    }
}'''
    source, count = re.subn(class_pattern, replacement, source, count=1)
    if count != 1:
        raise RuntimeError(f'Could not configure Leanback/SecureStorage in {main_activity}')
    package_end = source.find('\n')
    source = source[:package_end + 1] + '''

import android.content.pm.PackageManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.view.KeyEvent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
''' + source[package_end + 1:]
    main_activity.write_text(source)

# Configure permanent release signing when upload keystore environment variables are supplied.
diagnostics_dir = Path('diagnostics')
diagnostics_dir.mkdir(parents=True, exist_ok=True)
keystore_path = os.environ.get('TAMGA_KEYSTORE_PATH', '').strip()
keystore_password = os.environ.get('TAMGA_KEYSTORE_PASSWORD', '').strip()
key_alias = os.environ.get('TAMGA_KEY_ALIAS', '').strip()
key_password = os.environ.get('TAMGA_KEY_PASSWORD', '').strip()

if keystore_path and keystore_password and key_alias and key_password and Path(keystore_path).is_file():
    gradle_kts = Path('android/app/build.gradle.kts')
    if gradle_kts.is_file():
        gradle_text = gradle_kts.read_text()
        if 'signingConfigs {' not in gradle_text and 'signingConfigs{' not in gradle_text:
            signing_block = '''
    signingConfigs {
        create("release") {
            storeFile = file(System.getenv("TAMGA_KEYSTORE_PATH"))
            storePassword = System.getenv("TAMGA_KEYSTORE_PASSWORD")
            keyAlias = System.getenv("TAMGA_KEY_ALIAS")
            keyPassword = System.getenv("TAMGA_KEY_PASSWORD")
        }
    }

    buildTypes {'''
            gradle_text, n = re.subn(r'\n\s*buildTypes\s*\{', signing_block, gradle_text, count=1)
            if n != 1:
                raise RuntimeError('Could not locate buildTypes block in android/app/build.gradle.kts')
            gradle_text = gradle_text.replace(
                'signingConfig = signingConfigs.getByName("debug")',
                'signingConfig = signingConfigs.getByName("release")',
                1,
            )
            gradle_kts.write_text(gradle_text)
    (diagnostics_dir / 'signing-mode.txt').write_text('release-keystore\n', encoding='utf-8')
    print('Configured permanent Android release upload keystore signing')
else:
    (diagnostics_dir / 'signing-mode.txt').write_text(
        'debug-fallback (Google Play upload requires permanent TAMGA_UPLOAD_KEYSTORE secrets)\n',
        encoding='utf-8',
    )
    print('Release keystore secrets not set; using debug signing fallback')

p = Path('android/app/src/main/AndroidManifest.xml')
ns = 'http://schemas.android.com/apk/res/android'
A = lambda name: '{' + ns + '}' + name
ET.register_namespace('android', ns)
tree = ET.parse(p)
root = tree.getroot()
app = root.find('application')
assert app is not None
app.set(A('label'), 'Tamga Play')
app.set(A('banner'), '@drawable/tamga_tv_banner')
app.set(A('usesCleartextTraffic'), 'true')  # preserve HTTP IPTV compatibility
if not any(e.get(A('name')) == 'android.permission.INTERNET' for e in root.findall('uses-permission')):
    root.insert(0, ET.Element('uses-permission', {A('name'): 'android.permission.INTERNET'}))
for name in ('android.hardware.touchscreen', 'android.software.leanback'):
    el = next((e for e in root.findall('uses-feature') if e.get(A('name')) == name), None)
    if el is None:
        el = ET.SubElement(root, 'uses-feature')
    el.set(A('name'), name)
    el.set(A('required'), 'false')
activities = app.findall('activity')
activity = next((a for a in activities if any(
    any(c.get(A('name')) == 'android.intent.category.LAUNCHER' for c in f.findall('category'))
    for f in a.findall('intent-filter'))), None)
if activity is None:
    raise RuntimeError('Phone launcher activity not found')
if not any(any(c.get(A('name')) == 'android.intent.category.LEANBACK_LAUNCHER' for c in f.findall('category')) for f in activity.findall('intent-filter')):
    f = ET.SubElement(activity, 'intent-filter')
    ET.SubElement(f, 'action', {A('name'): 'android.intent.action.MAIN'})
    ET.SubElement(f, 'category', {A('name'): 'android.intent.category.LEANBACK_LAUNCHER'})
res = Path('android/app/src/main/res/drawable-nodpi')
res.mkdir(parents=True, exist_ok=True)
shutil.copyfile('tv_assets/tamga_tv_banner.png', res / 'tamga_tv_banner.png')
for path in Path('launcher_icons').glob('mipmap-*/ic_launcher.png'):
    dest = Path('android/app/src/main/res') / path.parent.name / 'ic_launcher.png'
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(path, dest)
tree.write(p, encoding='utf-8', xml_declaration=True)
print('Configured TV and phone launcher, label, icons and banner')
