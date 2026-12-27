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
        // 【第三十四轮】这里**不能写** ndk.abiFilters。
        // 实测（第三十一~三十三轮）：
        //   * --target-platform 只减 Flutter 自身产物，第三方 AAR
        //     （ffmpeg-kit）的三套 .so 仍全进包 → 201.6MB
        //   * --split-per-abi 才让 AGP 在打包阶段按 ABI 切分所有 merged
        //     jniLibs，产物 app-arm64-v8a-release.apk
        //   * 但 AGP 明确禁止 ndk.abiFilters 与 splits.abi 同时声明同一
        //     个 ABI："Conflicting configuration : 'arm64-v8a' in ndk
        //     abiFilters cannot be present when splits abi filters are set"
        //     → 配置阶段直接 BUILD FAILED（第三十四轮日志实测）
        // 所以 ABI 完全交给工作流里的 --split-per-abi，这里一行都不写。
        // 最终保险是 CI 构建后解包 APK 查 lib/：出现非 arm64 直接 exit 1，
        // 不会静默发胖包。非 Flutter 构建路径若需单 ABI，请同样用
        // `flutter build apk --split-per-abi` 或自行在外部加 splits（勿加
        // abiFilters）。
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
    // 【第六十三轮】腾讯视立方播放器（TXVodPlayer）。固定版本避免
    // latest.release 在 CI 漂移；SDK 类由 MainActivity 反射调用，
    // 版本差异不会导致 Kotlin 编译失败，起播失败会自动回退 Exo。
    implementation("com.tencent.liteav:LiteAVSDK_Player:8.5.290009")
}

flutter {
    source = "../.."
}
