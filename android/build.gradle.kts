allprojects {
    repositories {
        // 【第四十三轮】修复 :connectivity_plus:releaseCompileClasspath 解析
        // io.flutter:flutter_embedding_release 时打 repo.maven.apache.org 撞 429。
        // 根因：Flutter 插件把引擎仓库动态注入 project.repositories，但
        // mirrors.init.gradle 的降级「清空并重建」分支 / 子项目过早评估
        // (evaluationDependsOn(":app")) 会把它弄丢，Gradle 只好去 Maven
        // Central 找一个根本不在那里的 AAR，共享出口 IP 下必回 429。
        // 这里显式声明引擎仓库，并从 google()/mavenCentral() 排除 io.flutter，
        // 让该组只走引擎仓库，既消掉 429 也少一次无效网络往返。
        maven("https://storage.flutter-io.cn/download.flutter.io")
        maven("https://storage.googleapis.com/download.flutter.io")
        google()
        // Kotlin DSL 的 mavenCentral { content {} } 是标准写法；把 io.flutter
        // 组排除掉，Gradle 就不会再去 repo.maven.apache.org 打那个 429。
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
