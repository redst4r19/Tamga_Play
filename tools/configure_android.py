import os
import re
import shutil
import xml.etree.ElementTree as ET
from pathlib import Path

# Locate generated MainActivity.kt and package name.
main_activities = list(Path('android/app/src/main/kotlin').rglob('MainActivity.kt'))
if len(main_activities) != 1:
    raise RuntimeError(f'Expected one generated MainActivity.kt, found {len(main_activities)}')
main_activity = main_activities[0]
kotlin_dir = main_activity.parent
source = main_activity.read_text(encoding='utf-8')
pkg_match = re.search(r'^package\s+([A-Za-z0-9_.]+)', source, re.MULTILINE)
if not pkg_match:
    raise RuntimeError(f'Could not find package declaration in {main_activity}')
pkg_name = pkg_match.group(1)

# 1. Write TamgaRecordingService.kt (Foreground Service for HTTP/TS & HLS DVR + Timeshift,
#    cross-protocol HTTP<->HTTPS redirects, and explicit error diagnostics).
recording_service_kt = f'''package {pkg_name}

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.provider.DocumentsContract
import androidx.core.app.NotificationCompat
import java.io.BufferedOutputStream
import java.io.BufferedReader
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStreamReader
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.LinkedHashSet
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

class TamgaRecordingService : Service() {{

    data class RecordingState(
        val id: String,
        val channelName: String,
        val streamUrl: String,
        val fileUri: String,
        val startedTs: Long,
        val plannedMinutes: Int,
        val bytesWritten: AtomicLong = AtomicLong(0L),
        val active: AtomicBoolean = AtomicBoolean(true),
        val stopRequested: AtomicBoolean = AtomicBoolean(false),
        val status: AtomicReference<String> = AtomicReference("recording"),
        val lastError: AtomicReference<String?> = AtomicReference(null),
    )

    companion object {{
        const val ACTION_START = "com.tamga.dvr.ACTION_START"
        const val ACTION_STOP = "com.tamga.dvr.ACTION_STOP"
        const val CHANNEL_ID = "tamga_dvr_channel"
        const val NOTIFICATION_ID = 4101

        private val jobs = ConcurrentHashMap<String, RecordingState>()

        fun stopRecording(context: Context, id: String): Long {{
            val state = jobs[id]
            if (state != null) {{
                state.stopRequested.set(true)
                if (state.status.get() == "recording") {{
                    state.status.set("stopped")
                }}
            }}
            return state?.bytesWritten?.get() ?: 0L
        }}

        fun snapshotList(): List<Map<String, Any>> {{
            return jobs.values.map {{ s ->
                val map = mutableMapOf<String, Any>(
                    "id" to s.id,
                    "channelName" to s.channelName,
                    "streamUrl" to s.streamUrl,
                    "fileUri" to s.fileUri,
                    "startedTs" to s.startedTs,
                    "plannedMinutes" to s.plannedMinutes,
                    "bytesWritten" to s.bytesWritten.get(),
                    "active" to s.active.get(),
                    "status" to s.status.get(),
                )
                val err = s.lastError.get()
                if (!err.isNullOrEmpty()) {{
                    map["error"] = err
                }}
                map
            }}
        }}

        fun createTargetFileUri(context: Context, storageUri: String, channelName: String): String {{
            val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
            val safeName = channelName
                .replace(Regex("[^A-Za-z0-9_ -]"), "")
                .trim()
                .replace(Regex("\\\\s+"), "_")
                .ifEmpty {{ "Kanal" }}
                .take(40)
            val fileName = "Tamga_${{safeName}}_${{stamp}}.ts"
            if (storageUri.startsWith("content://")) {{
                val treeUri = Uri.parse(storageUri)
                val parentDocId = DocumentsContract.getTreeDocumentId(treeUri)
                val parentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, parentDocId)
                val created = DocumentsContract.createDocument(
                    context.contentResolver,
                    parentUri,
                    "video/mp2t",
                    fileName,
                ) ?: throw IllegalStateException("SAF klasorunde kayit dosyasi olusturulamadi.")
                return created.toString()
            }} else {{
                val dir = if (storageUri.isNotEmpty()) File(storageUri)
                else File(context.getExternalFilesDir(null) ?: context.filesDir, "TamgaRecordings")
                if (!dir.exists() && !dir.mkdirs()) {{
                    throw IllegalStateException("Kayit klasoru olusturulamadi: ${{dir.absolutePath}}")
                }}
                val outFile = File(dir, fileName)
                try {{
                    FileOutputStream(outFile).close()
                }} catch (e: Exception) {{
                    throw IllegalStateException("Secilen depolamaya yazma izni yok: ${{e.message}}")
                }}
                return outFile.absolutePath
            }}
        }}
    }}

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {{
        if (intent == null) return START_NOT_STICKY
        when (intent.action) {{
            ACTION_STOP -> {{
                val id = intent.getStringExtra("id") ?: return START_NOT_STICKY
                jobs[id]?.stopRequested?.set(true)
                return START_NOT_STICKY
            }}
            ACTION_START -> {{
                val id = intent.getStringExtra("id") ?: "rec_${{System.currentTimeMillis()}}"
                val channelName = intent.getStringExtra("channelName") ?: "Canli TV"
                val streamUrl = intent.getStringExtra("streamUrl") ?: ""
                val storageUri = intent.getStringExtra("storageUri") ?: ""
                val durationMinutes = intent.getIntExtra("durationMinutes", 60)
                val wakeScreen = intent.getBooleanExtra("wakeScreen", false)
                val headersRaw = intent.getStringExtra("headersJson") ?: ""
                val preCreatedFileUri = intent.getStringExtra("fileUri") ?: ""

                if (streamUrl.isEmpty()) return START_NOT_STICKY

                ensureForeground(channelName)
                acquireWakeLock(wakeScreen)

                val fileUri = if (preCreatedFileUri.isNotEmpty()) {{
                    preCreatedFileUri
                }} else {{
                    try {{
                        createTargetFileUri(this, storageUri, channelName)
                    }} catch (e: Exception) {{
                        val failedState = RecordingState(
                            id = id,
                            channelName = channelName,
                            streamUrl = streamUrl,
                            fileUri = "",
                            startedTs = System.currentTimeMillis(),
                            plannedMinutes = durationMinutes,
                        )
                        failedState.active.set(false)
                        failedState.status.set("failed")
                        failedState.lastError.set(e.message ?: "Kayit dosyasi olusturulamadi")
                        jobs[id] = failedState
                        stopIfIdle()
                        return START_NOT_STICKY
                    }}
                }}

                val state = RecordingState(
                    id = id,
                    channelName = channelName,
                    streamUrl = streamUrl,
                    fileUri = fileUri,
                    startedTs = System.currentTimeMillis(),
                    plannedMinutes = durationMinutes,
                )
                jobs[id] = state

                val headers = parseHeaders(headersRaw)
                val thread = Thread {{
                    try {{
                        runRecordingLoop(state, headers)
                        if (state.bytesWritten.get() <= 0L && !state.stopRequested.get()) {{
                            state.status.set("failed")
                            if (state.lastError.get().isNullOrEmpty()) {{
                                state.lastError.set("Yayin sunucusundan veri alinamadi (0 bayt). Tek baglanti siniri veya yayin hatasi olabilir.")
                            }}
                        }} else if (state.status.get() == "recording") {{
                            state.status.set("completed")
                        }}
                    }} catch (e: Exception) {{
                        state.status.set("failed")
                        state.lastError.set(e.message ?: e.javaClass.simpleName)
                    }} finally {{
                        state.active.set(false)
                        stopIfIdle()
                    }}
                }}
                thread.name = "tamga-dvr-$id"
                thread.start()
            }}
        }}
        return START_NOT_STICKY
    }}

    private fun ensureForeground(channelName: String) {{
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {{
            val ch = NotificationChannel(
                CHANNEL_ID,
                "Tamga Player DVR Kaydi",
                NotificationManager.IMPORTANCE_LOW,
            )
            nm.createNotificationChannel(ch)
        }}
        val notification: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Tamga Player • Kayit aktif")
            .setContentText("$channelName kaydediliyor")
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {{
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        }} else {{
            startForeground(NOTIFICATION_ID, notification)
        }}
    }}

    @Suppress("DEPRECATION")
    private fun acquireWakeLock(wakeScreen: Boolean) {{
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        if (wakeLock == null || wakeLock?.isHeld != true) {{
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "tamga:dvr_recording").apply {{
                setReferenceCounted(false)
                acquire(4L * 60L * 60L * 1000L)
            }}
        }}
        if (wakeScreen) {{
            try {{
                val screenLock = pm.newWakeLock(
                    PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
                    "tamga:dvr_wake_screen",
                )
                screenLock.acquire(15_000L)
            }} catch (_: Exception) {{}}
        }}
    }}

    private fun releaseWakeLock() {{
        try {{
            wakeLock?.let {{
                if (it.isHeld) it.release()
            }}
        }} catch (_: Exception) {{}}
        wakeLock = null
    }}

    private fun stopIfIdle() {{
        val anyActive = jobs.values.any {{ it.active.get() }}
        if (!anyActive) {{
            releaseWakeLock()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }}
    }}

    private fun openOutput(fileUri: String): OutputStream {{
        val raw = if (fileUri.startsWith("content://")) {{
            contentResolver.openOutputStream(Uri.parse(fileUri), "w")
                ?: throw IllegalStateException("SAF cikis akisi acilamadi")
        }} else {{
            val f = File(fileUri)
            f.parentFile?.mkdirs()
            FileOutputStream(f)
        }}
        return BufferedOutputStream(raw, 64 * 1024)
    }}

    /**
     * HTTP <-> HTTPS capraz protokol yonlendirmelerini (301/302/303/307/308) de
     * izleyerek IPTV sunucusuna baglanir.
     */
    private fun openConnection(urlStr: String, headers: Map<String, String>): HttpURLConnection {{
        var current = urlStr
        for (hop in 0 until 6) {{
            val conn = (URL(current).openConnection() as HttpURLConnection).apply {{
                connectTimeout = 15_000
                readTimeout = 20_000
                instanceFollowRedirects = false
                setRequestProperty("User-Agent", headers["User-Agent"] ?: "TamgaPlayer/1.03")
                for ((k, v) in headers) {{
                    setRequestProperty(k, v)
                }}
            }}
            conn.connect()
            val code = conn.responseCode
            if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {{
                val location = conn.getHeaderField("Location")
                conn.disconnect()
                if (location.isNullOrBlank()) {{
                    throw IOException("Sunucu yonlendirme adresi bos (HTTP $code)")
                }}
                current = resolveUrl(current, location)
                continue
            }}
            if (code < 200 || code >= 300) {{
                conn.disconnect()
                throw IOException("Yayin sunucusu HTTP $code dondurdu")
            }}
            return conn
        }}
        throw IOException("Cok fazla yonlendirme")
    }}

    private fun runRecordingLoop(state: RecordingState, headers: Map<String, String>) {{
        val deadlineMs = if (state.plannedMinutes > 0) {{
            state.startedTs + state.plannedMinutes * 60_000L
        }} else {{
            Long.MAX_VALUE
        }}
        openOutput(state.fileUri).use {{ out ->
            val lower = state.streamUrl.lowercase(Locale.US)
            if (lower.contains(".m3u8")) {{
                recordHls(state, headers, out, deadlineMs)
            }} else {{
                recordDirectStream(state, headers, out, deadlineMs)
            }}
            out.flush()
        }}
    }}

    private fun recordDirectStream(
        state: RecordingState,
        headers: Map<String, String>,
        out: OutputStream,
        deadlineMs: Long,
    ) {{
        var retries = 0
        val buf = ByteArray(16 * 1024)
        var sinceFlush = 0
        while (!state.stopRequested.get() && System.currentTimeMillis() < deadlineMs && retries < 6) {{
            var conn: HttpURLConnection? = null
            try {{
                conn = openConnection(state.streamUrl, headers)
                val ctype = (conn.contentType ?: "").lowercase(Locale.US)
                if (ctype.contains("mpegurl") || ctype.contains("m3u8")) {{
                    val resolvedUrl = conn.url.toString()
                    conn.disconnect()
                    recordHls(state, headers, out, deadlineMs, initialPlaylistUrl = resolvedUrl)
                    return
                }}
                conn.inputStream.use {{ input ->
                    retries = 0
                    while (!state.stopRequested.get() && System.currentTimeMillis() < deadlineMs) {{
                        val n = input.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                        state.bytesWritten.addAndGet(n.toLong())
                        sinceFlush += n
                        if (sinceFlush >= 128 * 1024) {{
                            out.flush()
                            sinceFlush = 0
                        }}
                    }}
                }}
            }} catch (e: Exception) {{
                state.lastError.set(e.message ?: e.javaClass.simpleName)
                retries++
                try {{
                    Thread.sleep(1500L)
                }} catch (_: InterruptedException) {{
                    break
                }}
            }} finally {{
                conn?.disconnect()
            }}
        }}
    }}

    private fun recordHls(
        state: RecordingState,
        headers: Map<String, String>,
        out: OutputStream,
        deadlineMs: Long,
        initialPlaylistUrl: String? = null,
    ) {{
        var playlistUrl = initialPlaylistUrl ?: state.streamUrl
        val seen = LinkedHashSet<String>()
        val buf = ByteArray(16 * 1024)
        var consecutiveErrors = 0

        while (!state.stopRequested.get() && System.currentTimeMillis() < deadlineMs && consecutiveErrors < 8) {{
            try {{
                val lines = fetchTextLines(playlistUrl, headers)
                consecutiveErrors = 0
                val variant = findVariantUrl(playlistUrl, lines)
                if (variant != null) {{
                    playlistUrl = variant
                    continue
                }}
                var wroteAny = false
                for (raw in lines) {{
                    if (state.stopRequested.get() || System.currentTimeMillis() >= deadlineMs) break
                    val line = raw.trim()
                    if (line.isEmpty() || line.startsWith("#")) continue
                    val segUrl = resolveUrl(playlistUrl, line)
                    if (!seen.add(segUrl)) continue
                    if (seen.size > 400) {{
                        val first = seen.iterator().next()
                        seen.remove(first)
                    }}
                    var segConn: HttpURLConnection? = null
                    try {{
                        segConn = openConnection(segUrl, headers)
                        segConn.inputStream.use {{ input ->
                            while (!state.stopRequested.get() && System.currentTimeMillis() < deadlineMs) {{
                                val n = input.read(buf)
                                if (n <= 0) break
                                out.write(buf, 0, n)
                                state.bytesWritten.addAndGet(n.toLong())
                            }}
                        }}
                        out.flush()
                        wroteAny = true
                    }} catch (e: Exception) {{
                        state.lastError.set(e.message ?: e.javaClass.simpleName)
                    }} finally {{
                        segConn?.disconnect()
                    }}
                }}
                if (!wroteAny) {{
                    Thread.sleep(2000L)
                }}
            }} catch (e: Exception) {{
                state.lastError.set(e.message ?: e.javaClass.simpleName)
                consecutiveErrors++
                try {{
                    Thread.sleep(2000L)
                }} catch (_: InterruptedException) {{
                    break
                }}
            }}
        }}
    }}

    private fun fetchTextLines(urlStr: String, headers: Map<String, String>): List<String> {{
        val conn = openConnection(urlStr, headers)
        try {{
            return BufferedReader(InputStreamReader(conn.inputStream, Charsets.UTF_8)).useLines {{
                it.toList()
            }}
        }} finally {{
            conn.disconnect()
        }}
    }}

    private fun findVariantUrl(baseUrl: String, lines: List<String>): String? {{
        var expectUri = false
        for (raw in lines) {{
            val line = raw.trim()
            if (line.startsWith("#EXT-X-STREAM-INF")) {{
                expectUri = true
                continue
            }}
            if (expectUri && line.isNotEmpty() && !line.startsWith("#")) {{
                return resolveUrl(baseUrl, line)
            }}
        }}
        return null
    }}

    private fun resolveUrl(baseUrl: String, relative: String): String {{
        return try {{
            URL(URL(baseUrl), relative).toString()
        }} catch (_: Exception) {{
            relative
        }}
    }}

    private fun parseHeaders(raw: String): Map<String, String> {{
        if (raw.isBlank()) return emptyMap()
        val out = mutableMapOf<String, String>()
        try {{
            val obj = org.json.JSONObject(raw)
            val keys = obj.keys()
            while (keys.hasNext()) {{
                val k = keys.next()
                val v = obj.optString(k, "")
                if (v.isNotEmpty()) out[k] = v
            }}
        }} catch (_: Exception) {{}}
        return out
    }}

    override fun onDestroy() {{
        for (j in jobs.values) {{
            j.stopRequested.set(true)
        }}
        releaseWakeLock()
        super.onDestroy()
    }}
}}
'''
(kotlin_dir / 'TamgaRecordingService.kt').write_text(recording_service_kt, encoding='utf-8')

# 2. Write TamgaRecordingReceiver.kt (AlarmManager receiver for scheduled recording).
recording_receiver_kt = f'''package {pkg_name}

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.PowerManager
import androidx.core.content.ContextCompat

class TamgaRecordingReceiver : BroadcastReceiver() {{
    override fun onReceive(context: Context, intent: Intent) {{
        val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        val lock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "tamga:dvr_alarm_boot")
        lock.acquire(10_000L)
        try {{
            val serviceIntent = Intent(context, TamgaRecordingService::class.java).apply {{
                action = TamgaRecordingService.ACTION_START
                putExtra("id", "sched_${{intent.getIntExtra("scheduleId", 0)}}_${{System.currentTimeMillis()}}")
                putExtra("channelName", intent.getStringExtra("channelName") ?: "Zamanli Kayit")
                putExtra("streamUrl", intent.getStringExtra("streamUrl") ?: "")
                putExtra("headersJson", intent.getStringExtra("headersJson") ?: "")
                putExtra("storageUri", intent.getStringExtra("storageUri") ?: "")
                putExtra("durationMinutes", intent.getIntExtra("durationMinutes", 60))
                putExtra("wakeScreen", intent.getBooleanExtra("wakeScreen", false))
            }}
            ContextCompat.startForegroundService(context, serviceIntent)
        }} finally {{
            if (lock.isHeld) lock.release()
        }}
    }}
}}
'''
(kotlin_dir / 'TamgaRecordingReceiver.kt').write_text(recording_receiver_kt, encoding='utf-8')

# 3. Rewrite MainActivity.kt cleanly:
#    - Back fix: NEVER drop non-repeat KEYCODE_BACK in dispatchKeyEvent (so Flutter's
#      KeyboardManager.redispatch reaches Activity.onBackPressed() on Mi Box & Android TV!).
#      Debounce double-back safely in onBackPressed() and block held-key repeats (repeatCount > 0).
#    - Volume fix: set volumeControlStream = AudioManager.STREAM_MUSIC and adjust STREAM_MUSIC
#      explicitly on KEYCODE_VOLUME_UP/DOWN/MUTE so Mi Box volume buttons work with HUD.
#    - USB DVR auto-detection: listStorageTargets enumerates plugged-in USB/external volumes via
#      getExternalFilesDirs(null) + StorageManager without needing DocumentsUI/SAF.
main_activity_kt = f'''package {pkg_name}

import android.app.Activity
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.StatFs
import android.os.SystemClock
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.view.KeyEvent
import android.view.WindowManager
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {{
    companion object {{
        private const val REQ_PICK_DVR_TREE = 4109
    }}

    private var lastBackPressedMs: Long = 0L
    private var pendingTreeResult: MethodChannel.Result? = null
    private var keepScreenOnRequested: Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {{
        super.onCreate(savedInstanceState)
        volumeControlStream = AudioManager.STREAM_MUSIC
    }}

    override fun onResume() {{
        super.onResume()
        if (keepScreenOnRequested) {{
            applyKeepScreenOn(true)
        }}
    }}

    private fun applyKeepScreenOn(enabled: Boolean) {{
        keepScreenOnRequested = enabled
        runOnUiThread {{
            try {{
                if (enabled) {{
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    window.decorView.keepScreenOn = true
                }} else {{
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    window.decorView.keepScreenOn = false
                }}
            }} catch (_: Exception) {{}}
        }}
    }}

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {{
        // Basili tutulan Geri tusunun art arda ekran kapatmasini onle, ancak
        // tekil KEYCODE_BACK (repeatCount == 0) ve Flutter redispatch olaylarina
        // KESINLIKLE dokunma ki Mi Box / Android TV'de onBackPressed() calissin.
        if ((event.keyCode == KeyEvent.KEYCODE_BACK || event.keyCode == KeyEvent.KEYCODE_ESCAPE)
            && event.repeatCount > 0
        ) {{
            return true
        }}

        // Mi Box ve harici Android TV Box'larda kumanda ses tuslarinin dogrudan
        // STREAM_MUSIC sesini degistirip sistem ses cubugunu gostermesini sagla.
        when (event.keyCode) {{
            KeyEvent.KEYCODE_VOLUME_UP -> {{
                if (event.action == KeyEvent.ACTION_DOWN) {{
                    adjustMediaVolume(AudioManager.ADJUST_RAISE)
                }}
                return true
            }}
            KeyEvent.KEYCODE_VOLUME_DOWN -> {{
                if (event.action == KeyEvent.ACTION_DOWN) {{
                    adjustMediaVolume(AudioManager.ADJUST_LOWER)
                }}
                return true
            }}
            KeyEvent.KEYCODE_VOLUME_MUTE -> {{
                if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {{
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {{
                        adjustMediaVolume(AudioManager.ADJUST_TOGGLE_MUTE)
                    }} else {{
                        adjustMediaVolume(AudioManager.ADJUST_LOWER)
                    }}
                }}
                return true
            }}
        }}

        return super.dispatchKeyEvent(event)
    }}

    private fun adjustMediaVolume(direction: Int) {{
        try {{
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            am.adjustStreamVolume(
                AudioManager.STREAM_MUSIC,
                direction,
                AudioManager.FLAG_SHOW_UI or AudioManager.FLAG_PLAY_SOUND,
            )
        }} catch (_: Exception) {{}}
    }}

    @Suppress("DEPRECATION")
    override fun onBackPressed() {{
        val now = SystemClock.elapsedRealtime()
        if (now - lastBackPressedMs < 220L) {{
            return
        }}
        lastBackPressedMs = now
        super.onBackPressed()
    }}

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {{
        if (requestCode == REQ_PICK_DVR_TREE) {{
            val pending = pendingTreeResult
            pendingTreeResult = null
            if (pending == null) return
            if (resultCode != Activity.RESULT_OK || data?.data == null) {{
                pending.success(null)
                return
            }}
            val uri = data.data!!
            try {{
                val takeFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                contentResolver.takePersistableUriPermission(uri, takeFlags)
            }} catch (_: Exception) {{}}
            val label = uri.lastPathSegment?.substringAfterLast('/')?.ifEmpty {{ null }}
                ?: "Harici Depolama (SAF)"
            pending.success(mapOf("uri" to uri.toString(), "label" to label))
            return
        }}
        super.onActivityResult(requestCode, resultCode, data)
    }}

    /**
     * Takili USB bellek / harici diskleri ve cihaz ici depolamayi Android'in
     * uygulama-ozel yazilabilir dizinleri (getExternalFilesDirs) uzerinden
     * SAF/DocumentsUI gerektirmeden otomatik algilar.
     */
    private fun listWritableStorageTargets(): List<Map<String, Any>> {{
        val out = mutableListOf<Map<String, Any>>()
        val seenPaths = HashSet<String>()
        val sm = getSystemService(Context.STORAGE_SERVICE) as? StorageManager

        val candidates = mutableListOf<File>()
        try {{
            val dirs = getExternalFilesDirs(null)
            for (d in dirs) {{
                if (d != null) candidates.add(d)
            }}
        }} catch (_: Exception) {{}}
        candidates.add(filesDir)

        for ((idx, root) in candidates.withIndex()) {{
            try {{
                val state = try {{
                    Environment.getExternalStorageState(root)
                }} catch (_: Exception) {{
                    Environment.MEDIA_MOUNTED
                }}
                if (root != filesDir && state != Environment.MEDIA_MOUNTED) continue

                val recDir = File(root, "TamgaRecordings")
                if (!recDir.exists()) recDir.mkdirs()
                if (!recDir.exists() || !recDir.canWrite()) continue
                val canonical = recDir.absolutePath
                if (!seenPaths.add(canonical)) continue

                var isRemovable = idx > 0 && root != filesDir
                var volumeLabel = if (isRemovable) "USB Depolama" else "Cihaz Ici Depolama"
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && sm != null) {{
                    try {{
                        val vol = sm.getStorageVolume(root)
                        if (vol != null) {{
                            isRemovable = vol.isRemovable
                            val desc = vol.getDescription(this)
                            if (!desc.isNullOrBlank()) {{
                                volumeLabel = if (isRemovable) "USB: $desc" else "Cihaz Ici ($desc)"
                            }}
                        }}
                    }} catch (_: Exception) {{}}
                }}

                val freeBytes = try {{
                    StatFs(canonical).availableBytes
                }} catch (_: Exception) {{
                    0L
                }}

                out.add(
                    mapOf(
                        "uri" to canonical,
                        "label" to volumeLabel,
                        "isRemovable" to isRemovable,
                        "freeBytes" to freeBytes,
                        "kind" to if (isRemovable) "usbApp" else "localApp",
                    )
                )
            }} catch (_: Exception) {{}}
        }}

        // Harici USB diskleri en ustte goster.
        out.sortByDescending {{ (it["isRemovable"] as? Boolean) == true }}
        return out
    }}

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {{
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tamga/device")
            .setMethodCallHandler {{ call, result ->
                when (call.method) {{
                    "isAndroidTv" -> result.success(
                        packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
                    )
                    "setKeepScreenOn" -> {{
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        applyKeepScreenOn(enabled)
                        result.success(null)
                    }}
                    else -> result.notImplemented()
                }}
            }}

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tamga/secure_storage")
            .setMethodCallHandler {{ call, result ->
                val key = call.argument<String>("key")
                if (key.isNullOrEmpty()) {{
                    result.error("INVALID_ARG", "Missing key", null)
                    return@setMethodCallHandler
                }}
                try {{
                    when (call.method) {{
                        "read" -> result.success(readSecureValue(key))
                        "write" -> {{
                            val value = call.argument<String>("value") ?: ""
                            writeSecureValue(key, value)
                            result.success(null)
                        }}
                        "delete" -> {{
                            getSharedPreferences("tamga_secure_prefs", MODE_PRIVATE)
                                .edit().remove(key).apply()
                            result.success(null)
                        }}
                        else -> result.notImplemented()
                    }}
                }} catch (e: Exception) {{
                    result.error("SECURE_STORAGE_ERROR", e.message, null)
                }}
            }}

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tamga/updater")
            .setMethodCallHandler {{ call, result ->
                try {{
                    when (call.method) {{
                        "canInstallPackages" -> {{
                            val allowed = Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                                packageManager.canRequestPackageInstalls()
                            result.success(allowed)
                        }}
                        "openInstallPermissionSettings" -> {{
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {{
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName"),
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(intent)
                            }}
                            result.success(null)
                        }}
                        "installApk" -> {{
                            val path = call.argument<String>("path")
                            if (path.isNullOrEmpty()) {{
                                result.error("INVALID_ARG", "APK yolu bos.", null)
                                return@setMethodCallHandler
                            }}
                            val file = File(path)
                            if (!file.exists()) {{
                                result.error("NOT_FOUND", "APK dosyasi bulunamadi.", null)
                                return@setMethodCallHandler
                            }}
                            val uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                file,
                            )
                            val intent = Intent(Intent.ACTION_VIEW).apply {{
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }}
                            startActivity(intent)
                            result.success(null)
                        }}
                        else -> result.notImplemented()
                    }}
                }} catch (e: Exception) {{
                    result.error("UPDATER_ERROR", e.message, null)
                }}
            }}

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tamga/dvr")
            .setMethodCallHandler {{ call, result ->
                try {{
                    when (call.method) {{
                        "listStorageTargets" -> {{
                            result.success(listWritableStorageTargets())
                        }}
                        "pickStorageTree" -> {{
                            if (pendingTreeResult != null) {{
                                result.error("BUSY", "Klasor secici zaten acik.", null)
                                return@setMethodCallHandler
                            }}
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {{
                                addFlags(
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                                        Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
                                )
                            }}
                            if (intent.resolveActivity(packageManager) == null) {{
                                result.error(
                                    "SAF_UNAVAILABLE",
                                    "Bu Android TV cihazda sistem klasor secici (SAF) yok. Takili USB diski dogrudan listeden secebilirsiniz.",
                                    null,
                                )
                                return@setMethodCallHandler
                            }}
                            pendingTreeResult = result
                            try {{
                                @Suppress("DEPRECATION")
                                startActivityForResult(intent, REQ_PICK_DVR_TREE)
                            }} catch (_: ActivityNotFoundException) {{
                                pendingTreeResult = null
                                result.error(
                                    "SAF_UNAVAILABLE",
                                    "Bu cihazda sistem klasor secici (SAF) acilamadi. Takili USB diski dogrudan listeden secebilirsiniz.",
                                    null,
                                )
                            }}
                        }}
                        "useLocalStorage" -> {{
                            val targets = listWritableStorageTargets()
                            val chosen = targets.firstOrNull {{ (it["isRemovable"] as? Boolean) != true }}
                                ?: targets.firstOrNull()
                            if (chosen != null) {{
                                result.success(chosen)
                            }} else {{
                                val dir = File(
                                    getExternalFilesDir(null) ?: filesDir,
                                    "TamgaRecordings",
                                )
                                dir.mkdirs()
                                result.success(
                                    mapOf(
                                        "uri" to dir.absolutePath,
                                        "label" to "Cihaz Ici (TamgaRecordings)",
                                    )
                                )
                            }}
                        }}
                        "startRecording" -> {{
                            val id = call.argument<String>("id") ?: "rec_${{System.currentTimeMillis()}}"
                            val channelName = call.argument<String>("channelName") ?: "Canli TV"
                            val streamUrl = call.argument<String>("streamUrl") ?: ""
                            val storageUri = call.argument<String>("storageUri") ?: ""
                            val durationMinutes = call.argument<Int>("durationMinutes") ?: 60
                            val wakeScreen = call.argument<Boolean>("wakeScreen") ?: false
                            val headersMap = call.argument<Map<String, String>>("headers") ?: emptyMap()

                            val fileUri = TamgaRecordingService.createTargetFileUri(
                                this,
                                storageUri,
                                channelName,
                            )
                            val intent = Intent(this, TamgaRecordingService::class.java).apply {{
                                action = TamgaRecordingService.ACTION_START
                                putExtra("id", id)
                                putExtra("channelName", channelName)
                                putExtra("streamUrl", streamUrl)
                                putExtra("headersJson", JSONObject(headersMap).toString())
                                putExtra("storageUri", storageUri)
                                putExtra("fileUri", fileUri)
                                putExtra("durationMinutes", durationMinutes)
                                putExtra("wakeScreen", wakeScreen)
                            }}
                            ContextCompat.startForegroundService(this, intent)
                            result.success(mapOf("fileUri" to fileUri))
                        }}
                        "stopRecording" -> {{
                            val id = call.argument<String>("id") ?: ""
                            val bytes = TamgaRecordingService.stopRecording(this, id)
                            result.success(mapOf("bytesWritten" to bytes))
                        }}
                        "getActiveRecordings" -> {{
                            result.success(TamgaRecordingService.snapshotList())
                        }}
                        "scheduleRecording" -> {{
                            val scheduleId = call.argument<Int>("scheduleId") ?: 1
                            val channelName = call.argument<String>("channelName") ?: "Zamanli Kayit"
                            val streamUrl = call.argument<String>("streamUrl") ?: ""
                            val storageUri = call.argument<String>("storageUri") ?: ""
                            val startTs = (call.argument<Number>("startTs") ?: 0L).toLong()
                            val durationMinutes = call.argument<Int>("durationMinutes") ?: 60
                            val wakeScreen = call.argument<Boolean>("wakeScreen") ?: false
                            val headersMap = call.argument<Map<String, String>>("headers") ?: emptyMap()

                            val intent = Intent(this, TamgaRecordingReceiver::class.java).apply {{
                                putExtra("scheduleId", scheduleId)
                                putExtra("channelName", channelName)
                                putExtra("streamUrl", streamUrl)
                                putExtra("headersJson", JSONObject(headersMap).toString())
                                putExtra("storageUri", storageUri)
                                putExtra("durationMinutes", durationMinutes)
                                putExtra("wakeScreen", wakeScreen)
                            }}
                            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                            val pi = PendingIntent.getBroadcast(this, scheduleId, intent, flags)
                            val am = getSystemService(Context.ALARM_SERVICE) as AlarmManager
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {{
                                if (am.canScheduleExactAlarms()) {{
                                    am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, startTs, pi)
                                }} else {{
                                    am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, startTs, pi)
                                }}
                            }} else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {{
                                am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, startTs, pi)
                            }} else {{
                                am.setExact(AlarmManager.RTC_WAKEUP, startTs, pi)
                            }}
                            result.success(null)
                        }}
                        "cancelScheduledRecording" -> {{
                            val scheduleId = call.argument<Int>("scheduleId") ?: 1
                            val intent = Intent(this, TamgaRecordingReceiver::class.java)
                            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                            val pi = PendingIntent.getBroadcast(this, scheduleId, intent, flags)
                            val am = getSystemService(Context.ALARM_SERVICE) as AlarmManager
                            am.cancel(pi)
                            result.success(null)
                        }}
                        "deleteRecordingFile" -> {{
                            val fileUri = call.argument<String>("fileUri") ?: ""
                            if (fileUri.startsWith("content://")) {{
                                try {{
                                    DocumentsContract.deleteDocument(contentResolver, Uri.parse(fileUri))
                                }} catch (_: Exception) {{}}
                            }} else if (fileUri.isNotEmpty()) {{
                                try {{
                                    File(fileUri).delete()
                                }} catch (_: Exception) {{}}
                            }}
                            result.success(null)
                        }}
                        else -> result.notImplemented()
                    }}
                }} catch (e: Exception) {{
                    result.error("DVR_ERROR", e.message, null)
                }}
            }}
    }}

    private fun getOrCreateSecretKey(): SecretKey {{
        val alias = "tamga_cloud_sync_aes_key"
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply {{ load(null) }}
        val existing = keyStore.getKey(alias, null) as? SecretKey
        if (existing != null) return existing
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {{
            throw IllegalStateException("Android KeyStore AES-GCM requires Android 6.0+")
        }}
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
    }}

    private fun writeSecureValue(key: String, value: String) {{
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
    }}

    private fun readSecureValue(key: String): String? {{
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
    }}
}}
'''
main_activity.write_text(main_activity_kt, encoding='utf-8')

# 4. Write FileProvider path configuration for in-app APK updater.
xml_dir = Path('android/app/src/main/res/xml')
xml_dir.mkdir(parents=True, exist_ok=True)
(xml_dir / 'tamga_file_paths.xml').write_text(
    '''<?xml version="1.0" encoding="utf-8"?>
<paths xmlns:android="http://schemas.android.com/apk/res/android">
    <cache-path name="updates_cache" path="." />
    <external-files-path name="external_files" path="." />
    <files-path name="internal_files" path="." />
</paths>
''',
    encoding='utf-8',
)

# 5. Configure permanent release signing when upload keystore environment variables are supplied.
diagnostics_dir = Path('diagnostics')
diagnostics_dir.mkdir(parents=True, exist_ok=True)
keystore_path = os.environ.get('TAMGA_KEYSTORE_PATH', '').strip()
keystore_password = os.environ.get('TAMGA_KEYSTORE_PASSWORD', '').strip()
key_alias = os.environ.get('TAMGA_KEY_ALIAS', '').strip()
key_password = os.environ.get('TAMGA_KEY_PASSWORD', '').strip()

if keystore_path and keystore_password and key_alias and key_password and Path(keystore_path).is_file():
    gradle_kts = Path('android/app/build.gradle.kts')
    if gradle_kts.is_file():
        gradle_text = gradle_kts.read_text(encoding='utf-8')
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
            gradle_kts.write_text(gradle_text, encoding='utf-8')
    (diagnostics_dir / 'signing-mode.txt').write_text('release-keystore\n', encoding='utf-8')
    print('Configured permanent Android release upload keystore signing')
else:
    (diagnostics_dir / 'signing-mode.txt').write_text(
        'debug-fallback (Google Play upload requires permanent TAMGA_KEYSTORE secrets)\n',
        encoding='utf-8',
    )
    print('Release keystore secrets not set; using debug signing fallback')

# 6. Configure AndroidManifest.xml (TV launcher, label, icons, banner, updater FileProvider, DVR Service/Receiver).
p = Path('android/app/src/main/AndroidManifest.xml')
ns = 'http://schemas.android.com/apk/res/android'
A = lambda name: '{' + ns + '}' + name
ET.register_namespace('android', ns)
tree = ET.parse(p)
root = tree.getroot()
app = root.find('application')
assert app is not None
app.set(A('label'), 'Tamga Player')
app.set(A('banner'), '@drawable/tamga_tv_banner')
app.set(A('usesCleartextTraffic'), 'true')  # preserve HTTP IPTV compatibility

required_permissions = (
    'android.permission.INTERNET',
    'android.permission.REQUEST_INSTALL_PACKAGES',
    'android.permission.FOREGROUND_SERVICE',
    'android.permission.FOREGROUND_SERVICE_DATA_SYNC',
    'android.permission.WAKE_LOCK',
    'android.permission.SCHEDULE_EXACT_ALARM',
    'android.permission.POST_NOTIFICATIONS',
)
existing_perms = {e.get(A('name')) for e in root.findall('uses-permission')}
for perm in required_permissions:
    if perm not in existing_perms:
        root.insert(0, ET.Element('uses-permission', {A('name'): perm}))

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

# FileProvider for in-place APK updates
if not any(pr.get(A('name')) == 'androidx.core.content.FileProvider' for pr in app.findall('provider')):
    provider = ET.SubElement(app, 'provider', {
        A('name'): 'androidx.core.content.FileProvider',
        A('authorities'): '${applicationId}.fileprovider',
        A('exported'): 'false',
        A('grantUriPermissions'): 'true',
    })
    ET.SubElement(provider, 'meta-data', {
        A('name'): 'android.support.FILE_PROVIDER_PATHS',
        A('resource'): '@xml/tamga_file_paths',
    })

# DVR Foreground Service
if not any(s.get(A('name')) == '.TamgaRecordingService' for s in app.findall('service')):
    ET.SubElement(app, 'service', {
        A('name'): '.TamgaRecordingService',
        A('exported'): 'false',
        A('foregroundServiceType'): 'dataSync',
    })

# DVR AlarmManager BroadcastReceiver
if not any(r.get(A('name')) == '.TamgaRecordingReceiver' for r in app.findall('receiver')):
    ET.SubElement(app, 'receiver', {
        A('name'): '.TamgaRecordingReceiver',
        A('exported'): 'false',
    })

res = Path('android/app/src/main/res/drawable-nodpi')
res.mkdir(parents=True, exist_ok=True)
shutil.copyfile('tv_assets/tamga_tv_banner.png', res / 'tamga_tv_banner.png')
for path in Path('launcher_icons').glob('mipmap-*/ic_launcher.png'):
    dest = Path('android/app/src/main/res') / path.parent.name / 'ic_launcher.png'
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(path, dest)
tree.write(p, encoding='utf-8', xml_declaration=True)
print('Configured TV and phone launcher, label, icons, banner, FileProvider updater, and DVR service')
