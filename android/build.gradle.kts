// 【第四十五轮】修复 CI 的 522：storage.flutter-io.cn / download.flutter.io
// 都是 Cloudflare 前端，源站不可达时返回 522（连接超时），不是 429 限流。
// 第四十三轮加的 10 次 HTTP 重试对 522 只会把构建拖到 5 分钟以上。
// 现在编译前用 android/prefetch_flutter_engine.sh 把
// io.flutter:flutter_embedding_release 的 pom+aar 取到本地 Maven 仓库，
// 这里用 exclusiveContent 把 io.flutter 组**唯一**绑定到本地仓库 ——
// 所有远程 522 域名一个都不会被打到。预取全失败时才回退远程仓库兜底。
val localFlutterEngine = System.getenv("YETV_FLUTTER_ENGINE_MAVEN")

allprojects {
    repositories {
        if (!localFlutterEngine.isNullOrBlank() &&
            file(localFlutterEngine).isDirectory) {
            exclusiveContent {
                forRepository {
                    maven { url = uri(localFlutterEngine) }
                }
                filter { includeGroup("io.flutter") }
            }
        } else {
            // 兜底顺序：GCS（最稳）→ 中国官方镜像。不再放 download.flutter.io
            // 这个 CF 前端，它在共享出口 IP 下最容易 522。
            maven("https://storage.googleapis.com/download.flutter.io")
            maven("https://storage.flutter-io.cn/download.flutter.io")
        }
        google()
        // 把 io.flutter 从 Maven Central 排除，杜绝第四十三轮那个 429。
        mavenCentral {
            content { excludeGroup("io.flutter") }
        }
    }
}
rootProject.buildDir = file("../build")
subprojects {
    project.buildDir = file("${rootProject.buildDir}/${project.name}")
}
subprojects {
    project.evaluationDependsOn(":app")
}
tasks.register<Delete>("clean") {
    delete(rootProject.buildDir)
}

// ---- 禁用 AGP 9 release 构建的 lintVital 检查 ----
// AGP 9.3.1 自带的 lint 工具在 JDK 17 上运行会调用
// java.util.List.removeLast()（JDK 21 才加入的 SequencedCollection 方法），
// 抛 NoSuchMethodError，导致第三方插件模块的
// :image_picker_android:lintVitalAnalyzeRelease 崩溃：
//   Unexpected failure during lint analysis ... 'java.lang.Object java.util.List.removeLast()'
// 这是 lint 工具自身的 bug，不是项目代码问题。lintVital 只是 release 打包前
// 的静态检查，对最终 APK 没有任何功能影响；且崩溃发生在依赖库模块，
// app 模块的 lint { } 配置管不到它，所以在根工程统一禁用所有 lintVital* 任务。
// tasks.matching 是 live 集合 + configureEach 懒配置，能覆盖 AGP 后续注册的 task。
allprojects {
    tasks.matching { it.name.startsWith("lintVital") }.configureEach {
        setEnabled(false)
    }
}
