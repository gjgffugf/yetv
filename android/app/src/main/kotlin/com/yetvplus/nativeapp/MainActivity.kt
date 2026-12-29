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
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.spec.GCMParameterSpec

/**
 * 与主工程包名/图标/签名保持一致。
 * 只额外提供一个平台通道：刷新率设置（对应原版 RefreshRate.apply）。
 */
class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.yetvplus.nativeapp/system"

        // 【第八十六轮】云端同步令牌：仓库/交付包里不放明文 JWT。
        // BUILTIN_ENC 是令牌经 AES-256-GCM 加密后的 base64(iv+ct+tag)，
        // 密钥由 BUILTIN_SEED 派生；首次启动解密后用 Android Keystore
        // 的非导出密钥重新加密落盘，之后明文只在内存里出现。
        // 这是「加密存储 + 混淆级内置」，APK 可反编译，不能替代令牌轮换。
        private const val BUILTIN_SEED = "YETVPlus.CloudSync.Keystore.Bridge.v86"
        private const val BUILTIN_ENC = "obLD1OX2BxgpOktcLMp5CMYRQ9SRuLkwgYue7KOsz47CkJlwOHqVttO1s2qxj7NXbwlTVN7Ih/sUzdc3EO39XYz5DZQ8k9Us577OCge+Uuo86iPn1UH/pFopvEMQxoebMxJj58hiZg3u5iK1vbD/lAMlPgk5C+dDxZm/mG7XhQFSY7ErHgEq720Cgl6xeEWkqCh95vU4KxL3dMGUImlivHze0o5zA8sggelsF2JYbYt6O/GG1AXstFJOKJmAlpZH9CAPL6qdod29pgUTo1gUmGhW921vTUjYcyUnwij2MWjIfRwRQWsPIUbc9v7xNI2AFtOsFCEN+60iYi26HRcKOCX1X7UFBRf/J4c32cnxri6tk2heFGU0/fV9HlTJuqM0//X373a10038p/3i3EVFHaUJ7jR8TXpknVEvwaJGWduot31HpoW9BYOj5kDQS6dN0ORRBWaJYqnlAbLc0/DWVweg9ysgMX4N1UcJGxXDpgSijJ3TfmoWnw=="
        private const val PREF = "yetv_secure"
        private const val KEY_TOKEN = "turso_token_enc"
        private const val KS_ALIAS = "yetv_cloud_token"
        private const val KS_PROVIDER = "AndroidKeyStore"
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
                    "getCloudToken" -> result.success(cloudToken())
                    "setCloudToken" -> {
                        val v = call.argument<String>("value") ?: ""
                        result.success(storeCloudToken(v))
                    }
                    "clearCloudToken" -> {
                        getSharedPreferences(PREF, MODE_PRIVATE).edit()
                            .remove(KEY_TOKEN).apply()
                        result.success(true)
                    }
                    "enableHardKeepAlive" -> {
                        // 【第八十九轮】后台硬保护活：常驻前台服务 + 电池优化白名单。
                        result.success(enableHardKeepAlive())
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

    /** 【第八十六轮】取云端令牌：优先读 Keystore 加密存档，没有就用内置密文初始化。 */
    private fun cloudToken(): String {
        try {
            val enc = getSharedPreferences(PREF, MODE_PRIVATE)
                .getString(KEY_TOKEN, null)
            if (!enc.isNullOrEmpty()) {
                val v = keystoreDecrypt(enc)
                if (v.isNotEmpty()) return v
            }
            val builtin = builtinDecrypt()
            if (builtin.isNotEmpty()) storeCloudToken(builtin)
            return builtin
        } catch (_: Exception) {
            return ""
        }
    }

    private fun storeCloudToken(v: String): Boolean = try {
        if (v.isEmpty()) false
        else {
            val k = keystoreKey()
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.ENCRYPT_MODE, k)
            val iv = c.iv
            val ct = c.doFinal(v.toByteArray(Charsets.UTF_8))
            val packed = Base64.encodeToString(iv + ct, Base64.NO_WRAP)
            getSharedPreferences(PREF, MODE_PRIVATE).edit()
                .putString(KEY_TOKEN, packed).apply()
            true
        }
    } catch (_: Exception) {
        false
    }

    private fun keystoreDecrypt(enc: String): String = try {
        val raw = Base64.decode(enc, Base64.NO_WRAP)
        if (raw.size <= 12) "" else {
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, keystoreKey(),
                GCMParameterSpec(128, raw, 0, 12))
            String(c.doFinal(raw, 12, raw.size - 12), Charsets.UTF_8)
        }
    } catch (_: Exception) {
        ""
    }

    private fun keystoreKey(): javax.crypto.SecretKey {
        val ks = KeyStore.getInstance(KS_PROVIDER).apply { load(null) }
        val existing = ks.getKey(KS_ALIAS, null)
        if (existing is javax.crypto.SecretKey) return existing
        val kg = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KS_PROVIDER)
        kg.init(
            KeyGenParameterSpec.Builder(
                KS_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return kg.generateKey()
    }

    /** 内置密文只用于首次初始化；密钥由常量派生，属混淆级保护。 */
    private fun builtinDecrypt(): String = try {
        val raw = Base64.decode(BUILTIN_ENC, Base64.NO_WRAP)
        val key = MessageDigest.getInstance("SHA-256")
            .digest(BUILTIN_SEED.toByteArray(Charsets.UTF_8))
        val d = Cipher.getInstance("AES/GCM/NoPadding")
        d.init(Cipher.DECRYPT_MODE, javax.crypto.spec.SecretKeySpec(key, "AES"),
            GCMParameterSpec(128, raw, 0, 12))
        String(d.doFinal(raw, 12, raw.size - 12), Charsets.UTF_8)
    } catch (_: Exception) {
        ""
    }

    /** 【第八十九轮】启动常驻保活服务，并请求忽略电池优化（只需一次）。 */
    private fun enableHardKeepAlive(): Boolean = try {
        AppKeepAliveService.start(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val pm = getSystemService(android.content.Context.POWER_SERVICE)
                    as android.os.PowerManager
            if (!pm.isIgnoringBatteryOptimizations(packageName)) {
                try {
                    val i = Intent(
                        android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                        Uri.parse("package:$packageName")
                    )
                    i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(i)
                } catch (_: Exception) {}
            }
        }
        true
    } catch (_: Exception) {
        false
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
