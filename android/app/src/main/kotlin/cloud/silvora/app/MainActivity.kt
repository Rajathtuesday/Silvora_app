package cloud.silvora.app

import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.os.SystemClock
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

class MainActivity : FlutterActivity() {
    private val channelName = "silvora/mediastore"
    private val securityChannelName = "silvora/device_security"
    private val sessionLockChannelName = "silvora/session_lock"

    // The vault locks when the screen turns off (lib/main.dart). Android
    // gives an app no lifecycle event that tells "screen off" apart from
    // "pressed Home", so this listens for the system's own screen-off
    // broadcast, for as long as the activity lives (also while Silvora is
    // in the background). screenWentOff is the same news kept for the next
    // resume, in case Dart was not listening yet when it came.
    private var sessionLockChannel: MethodChannel? = null
    private var screenWentOff = false
    private val screenOffReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != Intent.ACTION_SCREEN_OFF) return
            screenWentOff = true
            sessionLockChannel?.invokeMethod("screenOff", null)
        }
    }
    private var screenOffRegistered = false

    override fun onCreate(savedInstanceState: Bundle?) {
        // Explicit edge-to-edge opt-in for Android 15+ (targetSdk 36 here).
        // Without this, the window falls back to the deprecated non-edge-to-edge
        // fitting path that Play Console's pre-launch report flags. Every screen
        // already wraps its content in SafeArea, so this is safe to enable app-wide.
        WindowCompat.setDecorFitsSystemWindows(window, false)

        // FLAG_SECURE keeps decrypted vault content out of screenshots, screen
        // recordings, and the app-switcher / recents thumbnail. Essential for an
        // end-to-end-encrypted vault: nothing sensitive leaks via the OS.
        // Debug-only exception: gated to release builds so Play Store listing
        // screenshots can actually be taken (a debug build, e.g. via
        // `flutter run` or a debug APK install) -- real users only ever get a
        // release build, which always has this on.
        if (!BuildConfig.DEBUG) {
            window.setFlags(
                WindowManager.LayoutParams.FLAG_SECURE,
                WindowManager.LayoutParams.FLAG_SECURE,
            )
        }
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveToDownloads" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        val filename = call.argument<String>("filename")
                        val mime = call.argument<String>("mime") ?: "application/octet-stream"
                        if (bytes == null || filename.isNullOrBlank()) {
                            result.error("BAD_ARGS", "bytes and filename are required", null)
                            return@setMethodCallHandler
                        }
                        try {
                            result.success(saveToDownloads(bytes, filename, mime))
                        } catch (e: Exception) {
                            result.error("SAVE_FAILED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, securityChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "checkDeviceSecurity" -> result.success(
                        mapOf(
                            "isRooted" to isDeviceRooted(),
                            "developerModeEnabled" to isDeveloperModeEnabled(),
                        )
                    )
                    else -> result.notImplemented()
                }
            }

        sessionLockChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, sessionLockChannelName)
            .apply {
                setMethodCallHandler { call, result ->
                    when (call.method) {
                        // Milliseconds since boot, deep sleep included, and not
                        // settable by the user. Dart's Stopwatch stops while the
                        // phone sleeps (CLOCK_MONOTONIC), so a phone locked for
                        // an hour measured as seconds away and never locked.
                        "elapsedRealtime" -> result.success(SystemClock.elapsedRealtime())
                        // Whether the screen went off since the last ask; asking clears it.
                        "takeScreenOff" -> {
                            result.success(screenWentOff)
                            screenWentOff = false
                        }
                        else -> result.notImplemented()
                    }
                }
            }
        if (!screenOffRegistered) {
            // A system broadcast still reaches a receiver that is not exported.
            ContextCompat.registerReceiver(
                this, screenOffReceiver, IntentFilter(Intent.ACTION_SCREEN_OFF),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            screenOffRegistered = true
        }
    }

    override fun onDestroy() {
        if (screenOffRegistered) {
            unregisterReceiver(screenOffReceiver)
            screenOffRegistered = false
        }
        sessionLockChannel?.setMethodCallHandler(null)
        sessionLockChannel = null
        super.onDestroy()
    }

    /**
     * Heuristic root detection -- not foolproof (a sufficiently determined
     * root can hide itself from all of these), but catches the overwhelming
     * majority of real rooted devices without needing a third-party library
     * or its own maintenance burden. Defense in depth: this is a warning
     * gate, not the only thing standing between an attacker and the vault --
     * the actual encryption never assumes the OS itself is trustworthy.
     */
    private fun isDeviceRooted(): Boolean {
        val buildTagsSuspicious = Build.TAGS?.contains("test-keys") == true

        val suspiciousPaths = arrayOf(
            "/system/app/Superuser.apk",
            "/sbin/su",
            "/system/bin/su",
            "/system/xbin/su",
            "/data/local/xbin/su",
            "/data/local/bin/su",
            "/system/sd/xbin/su",
            "/system/bin/failsafe/su",
            "/data/local/su",
            "/su/bin/su",
            "/system/xbin/busybox",
            "/sbin/.magisk",
        )
        val pathFound = suspiciousPaths.any { File(it).exists() }

        // Real incident, 2026-09-07: this used to run inline on the calling
        // thread (the Flutter method channel's, which is the main/UI thread)
        // with no timeout at all. `Runtime.exec()` spawning a real OS process
        // and `readLine()` blocking on its output can hang indefinitely on
        // certain devices/Android builds -- and did, in production: a real
        // tester's app got stuck on the loading spinner for 5+ minutes
        // straight, because this single unbounded call was blocking the
        // entire UI thread before it ever reached AuthGate. The try/catch
        // here only ever protected against a THROWN exception -- it did
        // nothing for a call that simply never returns.
        //
        // Bounded to 2 seconds on a background executor instead. A genuinely
        // rooted device with a normally-behaving shell answers this in a few
        // milliseconds; 2 seconds is generous headroom, not a compromise.
        // Timing out (or any other failure) falls back to `false`, matching
        // the same deliberate fail-open philosophy this whole check already
        // uses for thrown exceptions -- a slow/broken check must never lock a
        // real user out of their own vault on an otherwise-clean device.
        val suExecutable = try {
            val executor = Executors.newSingleThreadExecutor()
            val future = executor.submit<Boolean> {
                val process = Runtime.getRuntime().exec(arrayOf("which", "su"))
                process.inputStream.bufferedReader().readLine() != null
            }
            try {
                future.get(2, TimeUnit.SECONDS)
            } finally {
                executor.shutdownNow()
            }
        } catch (e: TimeoutException) {
            false
        } catch (e: Exception) {
            false
        }

        return buildTagsSuspicious || pathFound || suExecutable
    }

    /** Settings.Global keys, not a runtime permission -- no user prompt needed. */
    private fun isDeveloperModeEnabled(): Boolean {
        val devSettingsOn = Settings.Global.getInt(
            applicationContext.contentResolver,
            Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0,
        ) != 0
        val adbOn = Settings.Global.getInt(
            applicationContext.contentResolver,
            Settings.Global.ADB_ENABLED, 0,
        ) != 0
        return devSettingsOn || adbOn
    }

    /**
     * Save bytes into the public Downloads/Silvora folder so the file shows up in
     * the system Files app (and Gallery for media). Returns a human-readable
     * location string. Uses MediaStore on API 29+ (no runtime permission needed)
     * and a direct write on older devices.
     */
    private fun saveToDownloads(bytes: ByteArray, filename: String, mime: String): String {
        val subDir = "Silvora"

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = applicationContext.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, filename)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/" + subDir)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val collection = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val uri = resolver.insert(collection, values)
                ?: throw IllegalStateException("Could not create a Downloads entry")

            resolver.openOutputStream(uri)?.use { it.write(bytes) }
                ?: throw IllegalStateException("Could not open the Downloads file for writing")

            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)

            return "Downloads/$subDir/$filename"
        } else {
            @Suppress("DEPRECATION")
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                subDir,
            )
            if (!dir.exists()) dir.mkdirs()
            val out = File(dir, filename)
            out.writeBytes(bytes)
            return out.absolutePath
        }
    }
}
