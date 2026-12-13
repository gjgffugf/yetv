package com.yetvplus.nativeapp

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.net.wifi.WifiManager

/**
 * 后台下载前台服务。
 *
 * Flutter 侧的 Dio 下载跑在 Dart isolate 里，只要进程活着就能继续；
 * 这个 Service 用 startForeground 保住进程优先级，并把「实时进度 +
 * 实时网速」写进常驻通知。Dart 通过 MethodChannel 调 [update]。
 *
 * 通知权限 POST_NOTIFICATIONS 由 MainActivity 在进入下载流程时申请。
 */
class DownloadForegroundService : Service() {

    companion object {
        private const val CHANNEL_ID = "yetvplus_download"
        private const val NOTI_ID = 20261206

        fun ensureChannel(ctx: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE)
                        as NotificationManager
                if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                    val ch = NotificationChannel(
                        CHANNEL_ID,
                        "下载任务",
                        NotificationManager.IMPORTANCE_LOW
                    ).apply {
                        description = "显示下载进度与实时网速"
                        setSound(null, null)
                        enableVibration(false)
                    }
                    nm.createNotificationChannel(ch)
                }
            }
        }

        private fun builder(ctx: Context): Notification.Builder =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                Notification.Builder(ctx, CHANNEL_ID)
            else
                Notification.Builder(ctx)

        /** 【第三十八轮】完成态 heads-up 通知使用独立的高优先级 channel。 */
        private const val DONE_CHANNEL_ID = "yetvplus_download_done"
        private const val DONE_NOTI_ID = 20261209

        private fun ensureDoneChannel(ctx: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE)
                        as NotificationManager
                if (nm.getNotificationChannel(DONE_CHANNEL_ID) == null) {
                    val ch = NotificationChannel(
                        DONE_CHANNEL_ID,
                        "下载完成提醒",
                        NotificationManager.IMPORTANCE_HIGH
                    ).apply {
                        description = "视频下载并转译完成后弹出提醒"
                        enableVibration(true)
                        setSound(
                            android.provider.Settings.System.DEFAULT_NOTIFICATION_URI,
                            android.media.AudioAttributes.Builder()
                                .setUsage(android.media.AudioAttributes.USAGE_NOTIFICATION)
                                .build()
                        )
                    }
                    nm.createNotificationChannel(ch)
                }
            }
        }

        /** 下载 + 转译完成：弹出前台消息（heads-up），点开回到 App。 */
        @Suppress("DEPRECATION")
        fun complete(ctx: Context, title: String, message: String) {
            ensureDoneChannel(ctx)
            val launch = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
                ?: Intent(ctx, MainActivity::class.java)
            val pi = android.app.PendingIntent.getActivity(
                ctx, 1, launch,
                android.app.PendingIntent.FLAG_UPDATE_CURRENT or
                        android.app.PendingIntent.FLAG_IMMUTABLE
            )
            val n = (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                Notification.Builder(ctx, DONE_CHANNEL_ID)
            else
                Notification.Builder(ctx).setPriority(Notification.PRIORITY_HIGH))
                .setSmallIcon(android.R.drawable.stat_sys_download_done)
                .setContentTitle(title)
                .setContentText(message)
                .setStyle(Notification.BigTextStyle().bigText(message))
                .setContentIntent(pi)
                .setAutoCancel(true)
                .setOnlyAlertOnce(false)
                .build()
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE)
                    as NotificationManager
            nm.notify(DONE_NOTI_ID, n)
        }

        /** 由 MainActivity 的 MethodChannel 调用，刷新通知内容。 */
        fun update(
            ctx: Context,
            title: String,
            percent: Int,
            speed: String,
            active: Boolean
        ) {
            ensureChannel(ctx)
            val p = percent.coerceIn(0, 100)
            val text = buildString {
                if (title.isNotEmpty()) append(title)
                if (speed.isNotEmpty()) {
                    if (isNotEmpty()) append(" · ")
                    append(speed)
                }
                if (isNotEmpty()) append(" · ")
                append("$p%")
            }
            val n = builder(ctx)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(
                    if (active) "YETV PLUS 正在下载" else "YETV PLUS 下载完成"
                )
                .setContentText(text)
                .setProgress(100, p, false)
                .setOngoing(active)
                .setOnlyAlertOnce(true)
                .build()
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE)
                    as NotificationManager
            nm.notify(NOTI_ID, n)
        }
    }

    // 【第四十三轮】修复「下载在后台很慢甚至长时间不动」。
    // startForeground 只提升进程优先级，挡不住 Doze：CPU 休眠后 Dart
    // isolate 被挂起、WiFi 进入省电、网络窗口被收紧，于是 Dio 的 stream
    // 长时间没有数据、界面上的进度也不动。PARTIAL_WAKE_LOCK 保持 CPU，
    // WifiLock 保持 WiFi 全速，两者与前台服务配合才算真正保活。
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    @Suppress("DEPRECATION")
    private fun acquireLocks() {
        try {
            if (wakeLock?.isHeld != true) {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "yetvplus:download"
                ).apply { setReferenceCounted(false); acquire() }
            }
        } catch (_: Exception) {}
        try {
            if (wifiLock?.isHeld != true) {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE)
                        as WifiManager
                wifiLock = wm.createWifiLock(
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF,
                    "yetvplus:download"
                ).apply { setReferenceCounted(false); acquire() }
            }
        } catch (_: Exception) {}
    }

    private fun releaseLocks() {
        try { if (wakeLock?.isHeld == true) wakeLock?.release() } catch (_: Exception) {}
        try { if (wifiLock?.isHeld == true) wifiLock?.release() } catch (_: Exception) {}
        wakeLock = null
        wifiLock = null
    }

    override fun onCreate() {
        super.onCreate()
        ensureChannel(this)
        acquireLocks()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannel(this)
        acquireLocks()
        val n = builder(this)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("YETV PLUS 后台下载")
            .setContentText("准备中…")
            .setProgress(100, 0, true)
            .setOngoing(true)
            .build()
        startForeground(NOTI_ID, n)
        return START_STICKY
    }

    override fun onDestroy() {
        releaseLocks()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
