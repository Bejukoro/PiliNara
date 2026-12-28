package com.example.pilinara

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Keeps the existing Flutter download alive while its activity is backgrounded. */
class ArticleAudioDownloadService : Service() {
    companion object {
        private const val CHANNEL = "article_audio_downloads"
        private const val NOTIFICATION_ID = 49231
        private const val ACTION_START = "article_audio_start"
        private const val ACTION_PAUSE = "article_audio_pause"
        private const val ACTION_CANCEL = "article_audio_cancel"
        private var channel: MethodChannel? = null
        private var instance: ArticleAudioDownloadService? = null
        private var pendingStart: MethodChannel.Result? = null

        fun attach(context: Context, messenger: BinaryMessenger) {
            channel = MethodChannel(messenger, "PiliNara/offline_audio").also { bridge ->
                bridge.setMethodCallHandler { call, result ->
                    try {
                        when (call.method) {
                            "start" -> {
                                if (pendingStart != null || instance != null) {
                                    result.error("BUSY", "已有专栏音频正在下载", null)
                                    return@setMethodCallHandler
                                }
                                pendingStart = result
                                val intent = Intent(context, ArticleAudioDownloadService::class.java)
                                    .setAction(ACTION_START)
                                    .putExtra("title", call.argument<String>("title") ?: "专栏音频")
                                    .putExtra("total", call.argument<Int>("total") ?: 0)
                                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
                                else context.startService(intent)
                            }
                            "progress" -> {
                                instance?.update(call.argument<Int>("done") ?: 0, call.argument<Int>("total") ?: 0)
                                result.success(null)
                            }
                            "heartbeat" -> {
                                instance?.lastHeartbeat = SystemClock.elapsedRealtime()
                                result.success(null)
                            }
                            "finish" -> {
                                instance?.finish(call.argument<String>("message") ?: "下载结束")
                                result.success(null)
                            }
                            "abortStart" -> {
                                pendingStart?.error("FOREGROUND_SERVICE", "下载启动已取消", null)
                                pendingStart = null
                                context.stopService(Intent(context, ArticleAudioDownloadService::class.java))
                                result.success(null)
                            }
                            else -> result.notImplemented()
                        }
                    } catch (e: Exception) {
                        pendingStart = null
                        result.error("FOREGROUND_SERVICE", e.message, null)
                    }
                }
            }
        }

        fun detach() {
            channel?.setMethodCallHandler(null)
            channel = null
        }
    }

    private var title = "专栏音频"
    private var done = 0
    private var total = 0
    private var wakeLock: PowerManager.WakeLock? = null
    private val handler = Handler(Looper.getMainLooper())
    private var lastHeartbeat = 0L
    private val heartbeatCheck = object : Runnable {
        override fun run() {
            if (SystemClock.elapsedRealtime() - lastHeartbeat > 60000L) {
                finish("任务已中断，可返回继续下载")
            } else {
                handler.postDelayed(this, 15000L)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        instance = this
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "专栏音频下载", NotificationManager.IMPORTANCE_LOW)
            )
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                title = intent.getStringExtra("title") ?: title
                total = intent.getIntExtra("total", 0)
                try {
                    val notification = notification("正在下载", true)
                    if (Build.VERSION.SDK_INT >= 29) startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
                    else startForeground(NOTIFICATION_ID, notification)
                    val power = getSystemService(Context.POWER_SERVICE) as PowerManager
                    wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "$packageName:article-audio").apply {
                        acquire(6 * 60 * 60 * 1000L)
                    }
                    lastHeartbeat = SystemClock.elapsedRealtime()
                    handler.postDelayed(heartbeatCheck, 15000L)
                    pendingStart?.success(null)
                    pendingStart = null
                } catch (error: Exception) {
                    pendingStart?.error("FOREGROUND_SERVICE", error.message, null)
                    pendingStart = null
                    stopSelf()
                }
            }
            ACTION_PAUSE, ACTION_CANCEL -> {
                if (wakeLock == null) {
                    stopSelf()
                    return START_NOT_STICKY
                }
                val action = if (intent.action == ACTION_PAUSE) "pause" else "cancel"
                if (channel == null) stopSelf() else channel?.invokeMethod("action", action)
            }
        }
        return START_NOT_STICKY
    }

    private fun actionIntent(action: String, request: Int): PendingIntent = PendingIntent.getService(
        this, request, Intent(this, ArticleAudioDownloadService::class.java).setAction(action),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun notification(message: String, active: Boolean): Notification {
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val content = launch?.let { PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE) }
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL) else Notification.Builder(this)
        builder.setSmallIcon(com.example.pilinara.R.drawable.ic_notification_icon)
            .setContentTitle(title)
            .setContentText(if (total > 0) "$message · $done/$total 段" else message)
            .setOnlyAlertOnce(true)
            .setOngoing(active)
            .setContentIntent(content)
        if (active) {
            builder.setProgress(total, done, total <= 0)
                .addAction(Notification.Action.Builder(null, "暂停", actionIntent(ACTION_PAUSE, 1)).build())
                .addAction(Notification.Action.Builder(null, "取消", actionIntent(ACTION_CANCEL, 2)).build())
        }
        return builder.build()
    }

    private fun update(current: Int, count: Int) {
        done = current
        total = count
        try { getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification("正在下载", true)) }
        catch (_: SecurityException) { }
    }

    private fun finish(message: String) {
        stopForeground(STOP_FOREGROUND_REMOVE)
        try { getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification(message, false)) }
        catch (_: SecurityException) { }
        stopSelf()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        channel?.invokeMethod("action", "pause")
        stopSelf()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        channel?.invokeMethod("action", "pause")
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        handler.removeCallbacks(heartbeatCheck)
        pendingStart?.error("FOREGROUND_SERVICE", "下载服务已停止", null)
        pendingStart = null
        if (wakeLock?.isHeld == true) wakeLock?.release()
        wakeLock = null
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
