package com.yetvplus.nativeapp

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.View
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
        private const val TENCENT_CHANNEL = "com.yetvplus.nativeapp/tencent"
        const val TENCENT_VIEW = "com.yetvplus.tencent/player"
    }

    /** 【第六十三轮】腾讯视立方内核状态（全部反射调用，SDK 缺失也能编译/回退） */
    private var tencentChannel: MethodChannel? = null
    private var tencentPlayer: Any? = null
    private var tencentView: View? = null
    private var licenceUrl: String = ""
    private var licenceKey: String = ""
    private val mainHandler = Handler(Looper.getMainLooper())
    private var stateLoop: Runnable? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 【第六十三轮】腾讯视立方 PlatformView + 控制通道
        try {
            flutterEngine.platformViewsController.registry.registerViewFactory(
                TENCENT_VIEW, TencentViewFactory()
            )
        } catch (_: Throwable) {
        }
        tencentChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, TENCENT_CHANNEL
        )
        tencentChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(tencentSdkReady() && licenceUrl.isNotEmpty() && licenceKey.isNotEmpty())
                "setLicence" -> {
                    licenceUrl = call.argument<String>("url") ?: ""
                    licenceKey = call.argument<String>("key") ?: ""
                    result.success(applyLicence())
                }
                "start" -> {
                    val url = call.argument<String>("url") ?: ""
                    result.success(startTencent(url))
                }
                "play" -> { result.success(invokePlayer("resume") || invokePlayer("startVodPlay")) }
                "pause" -> { result.success(invokePlayer("pause")) }
                "seek" -> {
                    val ms = call.argument<Int>("ms") ?: 0
                    result.success(invokePlayer("seek", ms / 1000f))
                }
                "setSpeed" -> {
                    val sp = (call.argument<Double>("speed") ?: 1.0).toFloat()
                    result.success(invokePlayer("setRate", sp))
                }
                "setSuperScale" -> { result.success(true) } // SDK 无固定档位 API，保留档位不强行改画质
                "stop" -> { stopTencent(); result.success(true) }
                else -> result.notImplemented()
            }
        }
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
                        // 【第六十三轮】档位落盘由 Dart 侧负责，原生暂不额外处理
                        result.success(true)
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

    // ---------------- 【第六十三轮】腾讯视立方内核 ----------------
    private fun tencentSdkReady(): Boolean = try {
        Class.forName("com.tencent.rtmp.TXVodPlayer")
        Class.forName("com.tencent.rtmp.ui.TXCloudVideoView")
        true
    } catch (_: Throwable) {
        false
    }

    /** 反射设置 License：兼容新老 SDK 的两组入口，失败返回 false（Dart 会回退 Exo）。 */
    private fun applyLicence(): Boolean {
        if (licenceUrl.isEmpty() || licenceKey.isEmpty()) return false
        val candidates = listOf(
            "com.tencent.rtmp.TXLivePremier" to "setLicence",
            "com.tencent.live2.V2TXLivePremier" to "setLicence",
            "com.tencent.rtmp.TXLiveBase" to "setLicence"
        )
        for ((cls, method) in candidates) {
            try {
                val c = Class.forName(cls)
                for (m in c.methods) {
                    if (m.name != method) continue
                    when (m.parameterTypes.size) {
                        2 -> { m.invoke(null, licenceUrl, licenceKey); return true }
                        3 -> { m.invoke(null, this, licenceUrl, licenceKey); return true }
                    }
                }
            } catch (_: Throwable) {
            }
        }
        return false
    }

    /** 在对象上按名字 + 参数个数找方法反射调用，屏蔽 SDK 版本 API 差异。 */
    private fun reflectCall(target: Any?, name: String, vararg args: Any?): Any? {
        if (target == null) return null
        return try {
            for (m in target.javaClass.methods) {
                if (m.name != name || m.parameterTypes.size != args.size) continue
                try {
                    return m.invoke(target, *args)
                } catch (_: Throwable) {
                    continue
                }
            }
            null
        } catch (_: Throwable) {
            null
        }
    }

    private fun invokePlayer(name: String, vararg args: Any?): Boolean {
        val r = reflectCall(tencentPlayer, name, *args)
        return r != null || tencentPlayer != null
    }

    private fun startTencent(url: String): Boolean {
        stopTencent()
        if (!tencentSdkReady()) {
            pushState(error = "腾讯内核 SDK 未就绪")
            return false
        }
        if (!applyLicence() && licenceKey.isNotEmpty()) {
            // 部分内置 License 的 SDK 版本没有该静态方法，不直接判失败
        }
        return try {
            val cls = Class.forName("com.tencent.rtmp.TXVodPlayer")
            val player = cls.getConstructor(Context::class.java).newInstance(this)
            tencentPlayer = player
            val view = tencentView ?: View(this)
            reflectCall(player, "setPlayerView", view)
            reflectCall(player, "setAutoPlay", true)
            val started = reflectCall(player, "startVodPlay", url)
                ?: reflectCall(player, "startPlay", url)
            if (started == null) {
                pushState(error = "腾讯内核起播接口不可用")
                return false
            }
            stateLoop = object : Runnable {
                override fun run() {
                    pushState()
                    mainHandler.postDelayed(this, 250)
                }
            }
            mainHandler.post(stateLoop!!)
            true
        } catch (e: Throwable) {
            pushState(error = "腾讯内核起播失败：${e.javaClass.simpleName}")
            false
        }
    }

    private fun stopTencent() {
        stateLoop?.let { mainHandler.removeCallbacks(it) }
        stateLoop = null
        reflectCall(tencentPlayer, "stopPlay", true)
        reflectCall(tencentPlayer, "setPlayerView", null)
        tencentPlayer = null
    }

    /** 250ms 一次把腾讯内核状态回传给 Dart 控制条。 */
    private fun pushState(error: String = "") {
        val p = tencentPlayer
        if (p == null && error.isEmpty()) return
        val dur = (reflectCall(p, "getDuration") as? Number)?.toFloat() ?: 0f
        val pos = (reflectCall(p, "getCurrentPlaybackTime") as? Number)?.toFloat() ?: 0f
        val buf = (reflectCall(p, "getPlayableDuration") as? Number)?.toFloat() ?: 0f
        val playing = reflectCall(p, "isPlaying") as? Boolean ?: false
        val m = HashMap<String, Any>()
        m["initialized"] = error.isEmpty() && dur > 0f
        m["isPlaying"] = playing
        m["position"] = (pos * 1000).toInt()
        m["duration"] = (dur * 1000).toInt()
        m["buffered"] = (buf * 1000).toInt()
        m["aspectRatio"] = 16.0 / 9.0
        if (error.isNotEmpty()) m["error"] = error
        try {
            tencentChannel?.invokeMethod("onState", m)
        } catch (_: Throwable) {
        }
    }

    private inner class TencentViewFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
            TencentPlatformView(context)
    }

    private inner class TencentPlatformView(ctx: Context) : PlatformView {
        private val view: View = try {
            val v = Class.forName("com.tencent.rtmp.ui.TXCloudVideoView")
                .getConstructor(Context::class.java).newInstance(ctx) as View
            v
        } catch (_: Throwable) {
            View(ctx).apply { setBackgroundColor(0xFF000000.toInt()) }
        }
        init {
            tencentView = view
            // PlatformView 可能晚于 start() 创建：补挂一次渲染视图
            reflectCall(tencentPlayer, "setPlayerView", view)
        }
        override fun getView(): View = view
        override fun dispose() { tencentView = null }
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
