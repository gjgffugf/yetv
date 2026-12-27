package com.yetvplus.nativeapp

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.os.Build
import android.view.WindowManager
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File

/**
 * 与主工程包名/图标/签名保持一致。
 * 只额外提供一个平台通道：刷新率设置（对应原版 RefreshRate.apply）。
 */
class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.yetvplus.nativeapp/system"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setRefreshRate" -> {
                        val hz = call.argument<Int>("hz") ?: 0
                        result.success(applyRefreshRate(hz))
                    }
                    "getDownloadDir" -> {
                        result.success(
                            Environment.getExternalStoragePublicDirectory(
                                Environment.DIRECTORY_DOWNLOADS
                            ).absolutePath
                        )
                    }
                    "hasDownloadPermission" -> {
                        result.success(hasAllFilesAccess())
                    }
                    "ensureDownloadPermission" -> {
                        if (hasAllFilesAccess()) {
                            result.success(true)
                        } else {
                            // 进 app 时未授予 → 拉起系统「所有文件访问」设置页
                            try {
                                val i = Intent(
                                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                    Uri.parse("package:$packageName")
                                )
                                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(i)
                            } catch (_: Exception) {
                                val i = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(i)
                            }
                            result.success(false)
                        }
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.error("ARG", "path 为空", null)
                            return@setMethodCallHandler
                        }
                        val file = File(path)
                        val uri = FileProvider.getUriForFile(
                            this, "$packageName.fileprovider", file
                        )
                        val i = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(i)
                        result.success(true)
                    }
                    "requestNotificationPermission" -> {
                        result.success(requestNotificationPermission())
                    }
                    "startDownloadForeground" -> {
                        result.success(startDownloadForeground())
                    }
                    "updateDownloadNotification" -> {
                        DownloadForegroundService.update(
                            this,
                            call.argument<String>("title") ?: "",
                            call.argument<Int>("percent") ?: 0,
                            call.argument<String>("speed") ?: "",
                            call.argument<Boolean>("active") ?: true
                        )
                        result.success(true)
                    }
                    "notifyDownloadComplete" -> {
                        DownloadForegroundService.complete(
                            this,
                            call.argument<String>("title") ?: "YETV PLUS 下载完成",
                            call.argument<String>("message") ?: "视频已下载并转译完成"
                        )
                        result.success(true)
                    }
                    "stopDownloadForeground" -> {
                        try {
                            stopService(
                                Intent(this, DownloadForegroundService::class.java)
                            )
                        } catch (_: Exception) {
                        }
                        result.success(true)
                    }
                    "setSuperResolution" -> {
                        // 【第六十五轮】旧档位通道保留兼容；实际后处理在 Dart 层
                        result.success(true)
                    }
                    "setVideoEnhance" -> {
                        // 【第六十五轮】超分/插帧/后端三项独立下发：
                        // GPU（或自动）后端 + 插帧非关闭时请求设备最高刷新率显示模式，
                        // CPU 后端或关闭时不碰显示刷新率，保证帧开销最低。
                        val sr = call.argument<String>("superRes") ?: "off"
                        val ip = call.argument<String>("interp") ?: "off"
                        val backend = call.argument<String>("backend") ?: "auto"
                        result.success(applyEnhance(sr, ip, backend))
                    }
                    "setOrientation" -> {
                        val landscape = call.argument<Boolean>("landscape") ?: false
                        requestedOrientation = if (landscape)
                            android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                        else
                            android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** Android 13+ 通知权限；进入下载流程时申请，未授权只是看不到通知，不影响下载。 */
    private fun requestNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < 33) return true
        val granted = checkSelfPermission(
            android.Manifest.permission.POST_NOTIFICATIONS
        ) == android.content.pm.PackageManager.PERMISSION_GRANTED
        if (!granted) {
            try {
                requestPermissions(
                    arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                    1001
                )
            } catch (_: Exception) {
            }
        }
        return granted
    }

    private fun startDownloadForeground(): Boolean = try {
        val i = Intent(this, DownloadForegroundService::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            startForegroundService(i)
        else
            startService(i)
        true
    } catch (_: Exception) {
        false
    }

    /** Android 11+ 写公共 Download 需要「所有文件访问」；10 及以下走 legacy 权限 */
    private fun hasAllFilesAccess(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return true
        return try {
            Environment.isExternalStorageManager()
        } catch (_: Exception) {
            false
        }
    }

    /**
     * 【第六十五轮】按超分/插帧/后端设置显示侧加速。
     * 仅用反射访问 preferredDisplayModeId 与 Display.Mode，避免 SDK 版本
     * 差异导致 Kotlin 编译失败；任何异常都吞掉并返回 false（Dart 侧静默忽略）。
     */
    private fun applyEnhance(sr: String, ip: String, backend: String): Boolean {
        return try {
            val lp = window.attributes
            val field = lp.javaClass.getField("preferredDisplayModeId")
            // 插帧非关闭时请求高刷；4x 超分同样吃满刷新率保证顺滑
            val wantHigh = backend != "cpu" && (ip != "off" || sr == "4")
            if (!wantHigh) {
                field.setInt(lp, 0)
                window.attributes = lp
                return true
            }
            val display = window.decorView.display
            if (display != null) {
                val modes = display.supportedModes
                var bestId = 0
                var bestHz = 0f
                for (m in modes) {
                    val hz = try {
                        (m.javaClass.getMethod("getRefreshRate").invoke(m) as? Float) ?: 0f
                    } catch (_: Throwable) { 0f }
                    val id = try {
                        (m.javaClass.getMethod("getModeId").invoke(m) as? Int) ?: 0
                    } catch (_: Throwable) { 0 }
                    if (hz > bestHz) { bestHz = hz; bestId = id }
                }
                if (bestId > 0) {
                    field.setInt(lp, bestId)
                    window.attributes = lp
                }
            }
            true
        } catch (_: Throwable) {
            false
        }
    }

    /** 只在设备已支持的显示模式里挑最接近的，保持分辨率不变；不支持则忽略 */
    private fun applyRefreshRate(hz: Int): Boolean {
        if (hz <= 0 || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
        val wm = getSystemService(WINDOW_SERVICE) as WindowManager
        val display = wm.defaultDisplay
        val cur = display.mode
        val candidates = display.supportedModes.filter {
            it.physicalWidth == cur.physicalWidth && it.physicalHeight == cur.physicalHeight
        }
        val best = candidates.minByOrNull { kotlin.math.abs(it.refreshRate - hz) } ?: return false
        val params = window.attributes
        params.preferredDisplayModeId = best.modeId
        window.attributes = params
        return true
    }
}
