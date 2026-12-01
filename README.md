# YETV PLUS · Flutter 版

## CI 修复记录（2026-12-01）

GitHub Actions 报 `Conflicting import: imported name 'Build' is ambiguous`、
`:app:compileDebugKotlin` 失败 → `MainActivity.kt` 第 6、10 行重复
`import android.os.Build`，已删第 10 行（上一轮加下载权限检查时重复插入，与 ffmpeg / 依赖 / 签名无关）。

- 三份工作流均在编译前新增「Kotlin 重复 import 自检」，5 秒内拦截同类错误，
  不再等 4 分钟 Gradle 编译才报错。
- Flutter 工作流另加 Android NDK r28c 缓存，跳过日志里约 4 分钟的解压。
- 日志里的 `applies the Kotlin Gradle Plugin ... future versions of Flutter` 只是警告，
  按官方 Built-in Kotlin 指南后续迁移即可，**现在不是失败原因**。

---

## 本轮补充（体验修复 + 内置 ffmpeg 转译）

| 项 | 改动 |
|---|---|
| 启动测试链接页 | 背景叠 70% 黑遮罩，进度条与文字不再被亮背景吃掉 |
| 等待海报 | `DefaultPoster` 用 `SizedBox.expand` 撑满；之前只有 `Positioned.fill`（定位子项不贡献尺寸），Stack 收缩成 0×0，图缩在左上角一小块 |
| Dock | 手势改用 `Listener` 自己管状态机：按下起 350ms 计时 → 放大 1.16 + 实时跟随手指切页；350ms 内抬起＝点击。不再被系统 500ms 长按阈值和点击手势抢事件 |
| 主题色预览圆 | `clipBehavior: Clip.none` + 容器加高，选中放大的圆顶部不再被裁掉 |
| 下载线程 | 设置页新增 1~32 滑块，默认 4；m3u8 分片并发、直链 Range 分段并行，不支持 Range 自动回退单线程 |
| 全局下载圆环 | 右下角常驻、跨页面不消失、可拖动；圆弧=聚合进度、圆心=%、颜色随主题色；**仅全屏播放时隐藏** |
| 检查更新 | 点击先轻提示「正在检查更新…」，请求回来再显示有/无新版本 |
| 转译 | 下载完成后自动 `-c copy -bsf:a aac_adtstoasc -movflags +faststart` 把 .ts 转 mp4，**不重编码，所有属性原样保留**；下载页显示「正在转译」+真实百分比 |
| 输出目录 | 手机公共 `Download/`，进 app 检查「所有文件访问」权限，未授予拉起系统设置页 |

### 关于「内置 ffmpeg」

- **Flutter 版**：`ffmpeg_kit_flutter_new: 4.6.8`（社区维护的 FFmpegKit 续版）。
  `flutter pub get` 会把 .so 打进 APK，运行时不依赖系统 ffmpeg、不依赖浏览器。
  官方 `com.arthenica:ffmpeg-kit-*` 已于 2025-04 从 Maven Central 移除，**不能再用**。
- **Kotlin 原版**：用反射调用 FFmpegKit，把 `ffmpeg-kit` 的 AAR 放到
  `app/libs/` 即自动打包（`build.gradle.kts` 已配 fileTree）。
  **没放 AAR 也能正常编译运行**，只是转译时提示「未内置 ffmpeg」，下载文件保留 `.ts`。
- 沙盒内无法凭空生成 `.so` / `.aar` 二进制，二进制由构建时依赖提供，这一点如实说明。

---



## 〇、GitHub Actions 构建

工作流位于 `.github/workflows/build-flutter-apk.yml`。

- 触发：`push` / `pull_request` / 手动 `workflow_dispatch`。
- 流程：JDK 17 → 接受 SDK 许可 → `subosito/flutter-action@v2`（stable + pub 缓存）
  → 写 `android/local.properties`（`flutter.sdk` / `sdk.dir`）→ `flutter pub get`
  → `flutter build apk --debug` 与 `--release` → 上传 artifact。
- **签名固定**：只校验并使用仓库内已提交的 `android/app/yetvplus.jks`，
  不现场生成密钥。
- 产物：`YETVPlus-Flutter-v<版本>-debug.apk` / `-release.apk`，
  artifact 名 `YETVPlus-Flutter-APK`，保留 30 天。
- 工程已自带 `android/gradlew` + `gradle/wrapper/`（Gradle 8.2 腾讯镜像），
  无需再跑 `flutter create`；`android/settings.gradle.kts` 支持从
  `local.properties`、`FLUTTER_ROOT` 或 PATH 三处解析 Flutter SDK。

> 若把两版放在**同一仓库的两个子目录**，子目录里的 `.github/workflows/` 不会被
> GitHub 识别。请改用交付文件里附带的 `build-both.yml`，放到仓库根目录的
> `.github/workflows/` 下。

---


与 `moontv/`（Kotlin + Jetpack Compose 原版）**功能对齐**的第二套实现。
包名、应用名、图标、背景图、签名库、版本号都保持一致：

| 项 | 值 |
|---|---|
| 包名 | `com.yetvplus.nativeapp` |
| 应用名 | `YETV PLUS` |
| 版本 | `1.0.2`（versionCode 3） |
| 默认站点 | `https://ytv.ffurry.cc.cd` |
| 签名 | `android/app/yetvplus.jks`（库密码 `yetvplus`，别名 `yetvplus`，密钥密码 `2287681747yetvplus`） |
| 图标 | 从原版 `mipmap-*` 完整复制 |
| 背景 | `assets/bg_default.jpg`、`assets/poster_placeholder.jpg` |

> 两版**同包名**，默认不能同时安装。若想双版共存，把
> `android/app/build.gradle.kts` 里 Flutter 版的 `applicationId` 改成
> `com.yetvplus.flutter` 即可。

---

## 一、目录与来源

- `moontv.zip` / `moontv/`：用户上传的 `moontv.txt` 改后缀为 `.zip` 后解压到工作目录，
  即「改好的原版」。**原版已自带完整下载功能**（`DownloadManager.kt` / `DownloadScreen.kt` /
  播放页「下载本集」「批量下载」+ 二级多选弹窗 / Dock 的「下载」页）。
- `YETVPlusFlutter/`：本目录，新写的 Flutter 版。

## 二、功能对照

| 模块 | Flutter 实现 |
|---|---|
| 启动加载 | 两步（连接服务器 / 加载注册配置）、24h 缓存、失败显示 Connection Reset 等原因 + 重试 / 跳过 |
| 登录 | 打字机站点名（停 1.5s → 删除 → 重打，带光标）、卡片居中、粗体「登录」、进页面不发请求、注册 / OIDC 入口、`adjustNothing` 不顶布局 |
| 首页 | 电影 / 电视剧 / 动漫 / 综艺 / 纪录片（豆瓣只认 movie/tv，靠 tag 区分）、子栏目、3 列网格、上拉加载下一页、24h 缓存、竞态代次保护、空结果回退标签、点击海报直达详情 |
| 搜索 | 历史 chips（搜索时隐藏）、回车搜索、关键词与结果切页保留、超时重试、搜索整合（同名合并、角标源数） |
| 详情 | 框架立即渲染、圆形加载动画、海报锁定（切源不换）、源切换条带集数、切源短暂加载、每 100 集分段 + 正序/倒序、金色边框当前集、进度填充 |
| 播放 | 顶部 16:9 小窗 → 点全屏按钮才横屏、自绘控制条（进度/缓冲/白点/播放/时间/正方形全屏/锁定）、渐变遮罩、控件自动隐藏、长按 3× 快进、锁定后底部 2px 进度条含浅白缓存层、缓冲网速、集数记忆、移动数据确认、切源不打断播放 |
| **下载** | 播放页「下载剧集」→ 二级弹窗多选/单选/全选 → 立即下载；串行队列、断点续传、m3u8 分片 + AES-128 解密、实时进度与网速、暂停 / 继续 / 取消、列表持久化 |
| 下载页 | Dock 位于「搜索」和「我的」之间（管理员时「管理」也在中间）；任务卡片显示海报、集名、状态、进度、网速、已下/总大小、分片数 |
| 我的 | 本地观看记录（按片名去重、可删/清空）、深浅模式切换（只切非彩色）、检查更新、退出登录、应用设置 |
| 设置 | 个性化 8 色（横向滑动）、背景图相册选择即时生效 + 暗化实时、刷新率 60/90/120/144、搜索整合开关、清除观看记录 |
| 管理 | 站点公告 / 注册开关 / OIDC 配置、视频源（custom 可编辑删除、config 仅启停、删除确认弹窗）、用户增删改封禁、分类；栏目切换过渡 |
| 更新 | 每次启动检查 `gjgffugf/update/main/yetvplusupdate.json`（raw + 多代理），应用内下载 APK + 系统安装器，force 可强制 |
| 视觉 | 液态玻璃 Dock（高光描边 + 阴影 + 弹性滑块 + 短按/长按 350ms 拖动）、页面弹性转场、`ElasticIn` 列表项入场、按钮 `easeOutBack` 缩放 |

## 三、下载功能说明

### 播放页入口
1. 点「下载剧集」→ 弹出**二级选集弹窗**（默认勾当前集，支持全选 / 多选 / 单选）
2. 点「立即下载（N）」→ 任务入队，SnackBar 提示可在底部「下载」页查看

### 下载引擎（`lib/core/download_service.dart`）
- 目录：`getApplicationDocumentsDirectory()/downloads/`（应用私有，无需存储权限）
- 直链：`Range: bytes=N-` 断点续传，`.part` 追加写，500ms 采样计算网速
- m3u8：兼容主清单嵌套一层、逐分片下载、已存在分片跳过、`#EXT-X:KEY METHOD=AES-128` 自动取密钥并用 AES-CBC 解密、合并为 `.ts`
- 串行：同一时间只跑一个任务，其余排队
- 暂停 = 取消当前请求但保留 `.part`；继续 = 重新入队并从已有字节/分片接着下
- 取消 = 删 `.part` 与分片目录并移除任务
- 重启恢复：未完成的一律置「已暂停」

## 四、素材替换

| 用途 | 路径 |
|---|---|
| 默认背景 | `assets/bg_default.jpg` |
| 随机背景 | `assets/bg_1.jpg` … `bg_20.jpg`（放任意几张，每次启动随机挑一张；一张都不放就用默认图） |
| 默认海报 | `assets/poster_placeholder.jpg` |
| 应用图标 | `android/app/src/main/res/mipmap-*/ic_launcher.png` |

`pubspec.yaml` 里声明的是**整个 `assets/` 目录**，新增文件不用改代码。

## 五、构建

```bash
cd YETVPlusFlutter
flutter pub get
flutter build apk --release
```

首次若平台文件与本地 Flutter 模板不一致，先跑：

```bash
flutter create --platforms=android .
```

再检查 `android/app/build.gradle.kts` 的 `applicationId` / 签名配置是否被覆盖。

Android 端要求 JDK 17、compileSdk 34、minSdk 21。
`android/local.properties` 由 `flutter pub get` 自动写入 `flutter.sdk` 与 `sdk.dir`。

> 本工程为源码交付，未在沙盒内实机执行 `flutter pub get` / `flutter build`。
> 已做静态自检：20 个 Dart 文件括号平衡、import 路径全部存在、三方依赖与资源声明齐全。

## 六、平台通道（`MainActivity.kt`）

| 方法 | 作用 |
|---|---|
| `setRefreshRate(hz)` | 在设备支持的显示模式里挑最接近的，保持分辨率不变 |
| `setOrientation(landscape)` | 全屏横屏 / 退出回竖屏 |
| `installApk(path)` | FileProvider 授权后调系统安装器（应用内更新用） |
