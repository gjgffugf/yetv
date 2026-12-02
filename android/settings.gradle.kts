pluginManagement {
    // Flutter SDK 路径的三种来源，CI / 本地都能跑：
    //   1. android/local.properties 里的 flutter.sdk（flutter pub get 会自动写）
    //   2. 环境变量 FLUTTER_ROOT（flutter-action / Flutter SDK 自带）
    //   3. 从 PATH 里的 flutter 可执行文件反推
    val flutterSdkPath = run {
        val properties = java.util.Properties()
        val lp = file("local.properties")
        if (lp.exists()) {
            lp.inputStream().use { properties.load(it) }
        }
        val fromFile = properties.getProperty("flutter.sdk")
        val fromEnv = System.getenv("FLUTTER_ROOT")
        val fromPath = try {
            val pb = ProcessBuilder("which", "flutter").redirectErrorStream(true)
            val line = pb.start().inputStream.bufferedReader().readLine()?.trim()
            if (line.isNullOrEmpty() || !line.endsWith("/bin/flutter")) null
            else java.io.File(line).parentFile?.parentFile?.absolutePath
        } catch (_: Exception) {
            null
        }
        val resolved = fromFile ?: fromEnv ?: fromPath
        require(!resolved.isNullOrBlank()) {
            "找不到 Flutter SDK：请在 android/local.properties 写 flutter.sdk=... " +
                "或设置环境变量 FLUTTER_ROOT"
        }
        resolved
    }
    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")
    repositories {
        // 国内镜像在前，官方源兜底（镜像缺包时自动回退）
        maven("https://maven.aliyun.com/repository/google")
        maven("https://maven.aliyun.com/repository/gradle-plugin")
        maven("https://maven.aliyun.com/repository/public")
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}
plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    // Flutter 3.50 模板默认 AGP 9.3.1。
    // AGP 9 默认启用 built-in Kotlin，会拒绝 kotlin-android 插件，
    // 因此不再声明 KGP（"when applied" 的最低版本要求不适用）。
    id("com.android.application") version "9.3.1" apply false
}
include(":app")
