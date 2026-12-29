package com.yetvplus.nativeapp

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * 【第八十九轮】应用后台硬保护活。
 *
 * DownloadForegroundService 只在有下载任务时存在；本服务在 App 启动后
 * 常驻，作用是：
 *  * startForeground 把进程优先级长期钉在 FOREGROUND_SERVICE；
 *  * PARTIAL_WAKE_LOCK 保持 CPU 不被 Doze 挂起（Dart isolate 才能继续跑）；
 *  * WifiManager.WIFI_MODE_FULL_HIGH_PERF 保持 WiFi 全速；
 *  * START_STICKY + onTaskRemoved 自启，被系统/任务清理杀掉后自动拉回。
 *
 * 与下载服务使用不同的 notification id / channel，互不覆盖。
 */
class AppKeepAliveService : Service() {

    companion object {
        private const val CHANNEL_ID = "yetvplus_keepalive"
        private const val NOTI_ID = 20261229

        private fun ensureChannel(ctx: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE)
                        as NotificationManager
                if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                    val ch = NotificationChannel(
                        CHANNEL_ID,
                        "后台保护",
                        NotificationManager.IMPORTANCE_LOW
                    ).apply {
                        description = "保持应用后台运行与下载不中断"
                        setSound(null, null)
                        enableVibration(false)
                    }
                    nm.createNotificationChannel(ch)
                }
            }
        }

        private fun notification(ctx: Context): Notification {
            ensureChannel(ctx)
            val launch = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
            val pi = android.app.PendingIntent.getActivity(
                ctx, 2, launch,
                android.app.PendingIntent.FLAG_UPDATE_CURRENT or
                        android.app.PendingIntent.FLAG_IMMUTABLE
            )
            val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                Notification.Builder(ctx, CHANNEL_ID)
            else
                Notification.Builder(ctx)
            return b.setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle("YETV PLUS 后台保护中")
                .setContentText("下载与播放不会被系统冻结")
                .setContentIntent(pi)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build()
        }

        fun start(ctx: Context) {
            try {
                val i = Intent(ctx, AppKeepAliveService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                    ctx.startForegroundService(i)
                else
                    ctx.startService(i)
            } catch (_: Exception) {}
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    @Suppress("DEPRECATION")
    private fun acquireLocks() {
        try {
            if (wakeLock?.isHeld != true) {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK, "yetvplus:keepalive"
                ).apply { setReferenceCounted(false); acquire() }
            }
        } catch (_: Exception) {}
        try {
            if (wifiLock?.isHeld != true) {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE)
                        as WifiManager
                wifiLock = wm.createWifiLock(
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF, "yetvplus:keepalive"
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
        acquireLocks()
        startForeground(NOTI_ID, notification(this))
        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // 从最近任务划掉也自动拉回，保证下载不被打断。
        start(applicationContext)
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        releaseLocks()
        // 系统回收后由 START_STICKY 重建；这里再补一次显式启动更稳。
        start(applicationContext)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
