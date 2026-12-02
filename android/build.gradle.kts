allprojects {
    repositories {
        google()
        mavenCentral()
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
