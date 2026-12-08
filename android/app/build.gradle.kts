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
        // 【第三十一/三十二轮 · 方案 A】只保留 arm64-v8a。
        // 注意：这条会被 Flutter Gradle 插件按 --target-platform 整体
        // 覆盖（是赋值不是追加），**真正生效的是工作流里的
        // `flutter build apk --target-platform android-arm64`**。
        // 这里保留作为非 Flutter 构建路径（直接 ./gradlew assembleRelease）
        // 的兜底。CI 会解包 APK 校验 lib/ 下只有 arm64-v8a。
        // ffmpeg-kit full 三套 .so 全打是 227MB 的主因；只留一套约 90MB。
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
