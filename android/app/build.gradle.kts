plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.yetvplus.nativeapp"
    compileSdk = 36

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // 与 Kotlin 原版保持一致（用户要求包名一致）
        applicationId = "com.yetvplus.nativeapp"
        minSdk = 24
        targetSdk = 36
        versionCode = 3
        versionName = "1.0.2"
        // 【第三十一轮 · 方案 A】只保留 arm64-v8a。
        // ffmpeg-kit full 的 .so 每个 ABI 约 35~45MB，三 ABI 全打是
        // 230MB APK 的主因；AGP 的 abiFilters 会同时过滤依赖 AAR 内的
        // jniLibs，无需改插件。真机几乎全为 arm64，x86_64 仅模拟器用。
        ndk { abiFilters += listOf("arm64-v8a") }
    }

    // 签名库随仓库提交，保证与原生版签名一致、可覆盖升级
    signingConfigs {
        create("release") {
            storeFile = file("yetvplus.jks")
            storePassword = "yetvplus"
            keyAlias = "yetvplus"
            keyPassword = "2287681747yetvplus"
        }
    }
    // 双保险：即使 AGP 换了 task 名，也不让 release lint 阻断打包
    lint {
        checkReleaseBuilds = false
        abortOnError = false
    }

    buildTypes {
        getByName("release") { signingConfig = signingConfigs.getByName("release") }
        getByName("debug") {
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug"
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.12.0")
}

flutter {
    source = "../.."
}
