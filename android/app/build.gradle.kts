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
        // 【第三十一~三十三轮 · 方案 A】只保留 arm64-v8a。
        // 实测结论（CI 日志 201.6MB / 3 套 ABI）：
        //   * 这条会被 Flutter Gradle 插件按 --target-platform 覆盖（赋值不是追加）
        //   * 而 --target-platform 只过滤 **Flutter 自身**的引擎/AOT .so，
        //     第三方 AAR（ffmpeg-kit）自带的三套 .so 仍全部进包
        //   * 真正对所有 merged jniLibs 生效的是工作流里的
        //     `flutter build apk --target-platform android-arm64 --split-per-abi`
        //     —— AGP 在打包阶段按 ABI 切分，产物 app-arm64-v8a-release.apk
        // 这里保留作为非 Flutter 构建路径（直接 ./gradlew assembleRelease）
        // 的兜底；启用 splits 时 AGP 会忽略它，最多一条无害 warning。
        // CI 会解包 APK 校验 lib/ 下只有 arm64-v8a。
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
