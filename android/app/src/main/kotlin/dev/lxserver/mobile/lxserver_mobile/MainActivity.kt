package dev.lxserver.mobile.lxserver_mobile

import android.Manifest
import android.app.NotificationManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private var notifications: MethodChannel? = null
    private val playbackChannel = "dev.lxserver.mobile.playback"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        notifications = MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "dev.lxserver.mobile/notifications").also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestOnce" -> result.success(requestOnce())
                    "status" -> result.success(status())
                    "openSettings" -> result.success(openSettings())
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        notifications?.setMethodCallHandler(null)
        notifications = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun requestOnce(): String {
        if (Build.VERSION.SDK_INT < 33) return "handled"
        val prefs = getSharedPreferences("notification_access", MODE_PRIVATE)
        if (prefs.getBoolean("asked", false)) return "handled"
        if (isFinishing || isDestroyed || !hasWindowFocus()) return "deferred"
        val permission = Manifest.permission.POST_NOTIFICATIONS
        if (checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(permission), 7231)
        }
        prefs.edit().putBoolean("asked", true).apply()
        return "handled"
    }

    private fun status(): String {
        val manager = getSystemService(NotificationManager::class.java) ?: return "unknown"
        if (!manager.areNotificationsEnabled()) return "blocked"
        if (Build.VERSION.SDK_INT >= 26 &&
            manager.getNotificationChannel(playbackChannel)?.importance == NotificationManager.IMPORTANCE_NONE
        ) return "channelBlocked"
        return "enabled"
    }

    private fun openSettings(): String {
        val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
        if (Build.VERSION.SDK_INT >= 26) {
            val intent = if (status() == "channelBlocked") {
                Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_CHANNEL_ID, playbackChannel)
            } else Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
            intent.putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            if (runCatching { startActivity(intent) }.isSuccess) return "opened"
        }
        return if (runCatching { startActivity(details) }.isSuccess) "opened" else "unavailable"
    }
}
