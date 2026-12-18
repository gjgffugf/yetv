# YETV PLUS · Flutter 版

## CI 修复记录（2026-12-02 · 第二次：Dart 编译错误 + SDK 36 警告）

### 现象

```
lib/core/download_service.dart:309:53: Error: The method 'take' isn't defined for the type 'String'.
lib/core/ffmpeg_bridge.dart:50:57:  Error: The method 'take' isn't defined for the type 'String'.
Target kernel_snapshot_program failed: Exception
FAILURE: :app:compileFlutterBuildDebug  →  Process '.../flutter' finished with non-zero exit value 1
```

注意任务名是 **`:app:compileFlutterBuildDebug`**（Dart kernel snapshot），
不是 `:app:compileDebugKotlin` —— 上一轮的 Gradle 工具链问题已经修好，
这次卡在 **Dart 源码编译**。

### 根因 1（真正的失败点）：String 没有 take()

`take()` 是 `Iterable` 的方法，Dart 的 `String` 不实现 `Iterable`。
我写文件名清洗时顺手用了别的语言习惯：

```dart
s.replaceAll(RegExp(...), '_').take(60).toString()   // ❌
```

两处都这么写：`DownloadService._safe()` 和 `FFmpegBridge.safeName()`。

**修法**：改用 `runes` 截断，顺便避免把 emoji / 代理对切成半个字符：

```dart
final cleaned = s.replaceAll(RegExp(...), '_');
final r = cleaned.runes.toList();
return r.length <= 60 ? cleaned : String.fromCharCodes(r.take(60));
```

（`prefs.dart` 里 `list.take(20)` 是 `List<String>`，合法，未动。）

### 根因 2（Warning，日志明确要求修）：插件要求 Android SDK 36

```
flutter_plugin_android_lifecycle / image_picker_android /
shared_preferences_android / sqflite_android / url_launcher_android /
video_player_android  ... require Android SDK version 36 or higher
Your project is configured to compile against Android SDK 35 ...
Fix this issue by compiling against the highest Android SDK version
```

`compileSdk` / `targetSdk` → **36**，工作流 `sdkmanager` 补
`platforms;android-36` / `build-tools;36.0.0`（`|| true` 兜底，AGP 也会自动下载）。
这些插件是向后兼容的，升 compileSdk 不影响 minSdk 24。

### 根因 3（Warning）：KGP 2.4.10 "will soon be dropped"

Flutter 3.50 校验器读不到显式 KGP 声明时，只能读到 AGP 内置的 2.4.10。
现在在 `settings.gradle.kts` 显式写：

```kotlin
id("org.jetbrains.kotlin.android") version "2.4.20" apply false
```

并在 `gradle.properties` 显式 `android.builtInKotlin=true`。
`apply false` 只解析版本、不应用到模块，因此**不会**触发 AGP 9
「built-in Kotlin 项目不得 apply kotlin-android」的拒绝逻辑。
`ci_align.sh` 会从 `gradle_utils.dart` 读模板 KGP 版本自动对齐，
常量名支持 `templateKotlinGradlePluginVersion` / `templateKotlinVersion`
/ `kotlinVersion` 三种，读不到回退 2.4.20。

### 防再犯：自检脚本扩展

三份工作流的「编译前源码自检」现在同时扫两类问题：

1. Kotlin 重复 import / 简单名冲突（上一轮的坑）
2. Dart 里 `replaceAll(...).take(...)` 这类 **String 误用 take()**
   （跳过注释行；`runes.take` / `List.take` 合法不误报）

已本地实跑：正常工程 `OK: 1 个 Kotlin 文件、22 个 Dart 文件`；
注入一行误用代码后正确报 `String 上误用 take()` 并 `exit 1`。

### 说明

沙盒没有 Flutter SDK / Android SDK，未实机编译。以上依据日志与
官方文档完成，并做了 YAML 解析、脚本实跑、反向注入测试。
重跑若出现新的报错，继续贴日志即可。

---

## 第三十六轮：24h token 过期自动续期 + 字体回退 1 倍（2026-12-09）

### 1. 现象

浅色模式下搜索「星辰变」报：

```
搜索失败：FormatException: Unexpected character (at character 1)
Access token expired
```

### 2. 根因（和第三十一轮那个不是同一个）

第三十一轮修的是「**误判** 401 → 轮询 `logout()` 清 cookie → 不到一天
被踢回登录页」。这次是**服务端真的有 24h access token TTL**，而且
过期时返回的是：

```
HTTP 200 + 纯文本 "Access token expired"
```

不是 401，也不是 JSON。`get()` 里一句 `return jsonDecode(body)` 直接抛
`FormatException`，`_submit` 把原始异常拼进 `_error` 就成了截图那串。
cookie 其实还在（第三十一轮移除了轮询登出），但它已经没用了。

### 3. 修复：三层，不再把异常抛给用户

**第一层 · 冷启动主动续期**（治本）
`_backgroundLoad()` 在 1.4s 法阵开屏期间先 `await api.refreshSession()`：
用第三十五轮真正落盘的「记住密码」凭据静默调一次 `/api/login` 换新
cookie，TTL 每次启动重新计时。回前台 `resumed` 也补一次，覆盖 App 连续
运行超过 24h 的情况。没登录 / 没记住密码直接跳过，**不动当前有效 cookie**。

**第二层 · 请求级兜底**
`Api._getOnce` / `_postOnce` 识别 `_tokenExpiredText(body)`（明确含
`access token expired` / `token expired` / `登录已过期` 等）后：

1. `_silentRelogin()` 带并发锁，多请求同时撞过期只发一次登录
2. 成功后用新 cookie **重发一次原请求**，UI 完全无感
3. 仍过期 → `_fireExpired()` 清 cookie + `onSessionExpired` 切登录页
   （登录页会回填记住的账号密码，点一下即可）

**关键约束**：**单纯 401 绝不判过期**。`_checkCode` 仍只记录，
`/api/admin/config` 对普通用户 401 是常态；若把 401 当成过期又会回到
第三十一轮那个「不到一天被踢」的 bug。`login` / `register` / `logout`
走 `_postOnce(..., allowRelogin:false)`，避免重登递归或"退出后又被登回去"。

**第三层 · 文案**
新增 `SessionExpiredException`（`登录已过期，请重新登录`）与
`ApiResponseException`（`服务器返回异常内容：…`），`_decode()` 统一包住
`jsonDecode`；搜索页对这两类直接显示中文文案，不再拼
`搜索失败：FormatException: …`。

### 4. 字体改回 1 倍

按用户要求撤销第三十五轮的 `MediaQuery(textScaler: linear(1.5))`：
`home.dart` / `search.dart` / `downloads.dart` 全部恢复系统默认缩放，
首页两排分类栏高度 54/48 复原为 44/38、padding 6 复原为 5。
按钮本身的字号（玻璃按钮 15、下载页 miniBtn 13）是更早的需求，保留。

自检规则同步：第三十五轮的「必须存在 1.5 倍」反转成「三页出现任何
`textScaler` 即报错」，并新增第三十六轮硬约束（过期异常类、续期、
纯 401 不得判过期、友好提示、栏高复原、README）。

---

## 第四十七轮：断点续传后正片被删 / 剥离广告误删正片（2026-12-13）

### 反馈

「为什么断点续传后正片被删了？剥离广告也是」——
续传后的成品 MP4 缺正片；广告剥离本身也会把正片段一起删掉。

### 四个叠加根因

**1. 断点续传重新抓了一份「不一样的清单」（主因）**

`_downloadM3u8` 每次 `resume` 都会重新 `fetchCleanForDownload(t.url)`：
很多源每次请求 m3u8 返回的是**滑动窗口 / 不同 CDN 节点 / 带时效签名**
的清单。于是：

- 剥离后的分片列表变了，而已缓存的分片按 `$i-URL哈希.seg` 命名，
  新旧清单对不上，旧缓存变孤儿；
- `stripAdSegments` 基于**新清单**重新统计 `mainHost`、重新跑 CUE 与
  「异域少数派」判定。host 分布一变，某一段正片就可能被整段判成广告段；
- 现有 `expected` vs `segs` 一致性校验只比对自己这一份清单，防不住
  「两次抓的不一样」。

**2. CUE-OUT 没有 CUE-IN 时一路删到清单末尾**

旧 `stripAdSegments` 用 `bool inAd`：遇到 `#EXT-X-CUE-OUT` 置 true，
只有 `#EXT-X-CUE-IN` 才置 false。很多源只给 CUE-OUT（CUE-IN 在下一份
清单 / 下一个窗口），于是广告标记之后的**所有正片 URL 行都被 drop**。
这正是「剥离广告也是（把正片删了）」。

**3. 异域段判定缺少总量上限**

`mainCount >= segs.length * 2` + host 独占 + 注册域不同，在窗口化短清单
里可能命中一段正片（正片自己的 CDN 池恰好被切成少数派）。逐段立即删除，
没有「删多了就整体放弃」的兜底。

**4. 截断分片被当成已完成**

`writeAsBytes` 直接写 `.seg`，进程在写一半被杀会留下截断文件；续传按
`exists && length>0` 跳过它，concat 拼进不完整分片 → 正片少一段 / 花屏。

### 修复

- **一次任务一份清单（冻结）**：首次剥离后把 `text / baseUrl / removed /
  segments` 写到 `seg_${t.id}/manifest.json`。`resume` 优先读它并校验
  「清单文本与分片列表逐项自洽」，命中就**不重新抓、不重新剥离**，
  分片缓存与清单严格同源。确需重抓时先删掉旧 `segDir`，杜绝孤儿混用。
- **CUE 必须先切闭合区间再删**：只处理有 `#EXT-X-CUE-IN` 或以
  `#EXT-X-DISCONTINUITY` 段边界闭合的区间；到清单末尾仍未闭合的整体放弃，
  一个分片都不删。
- **30% 安全帽 + 段数上限**：结构化剥离（CUE + 异域段）总数超过全清单
  分片 30%、或被删段超过总段数 1/3，就**整体放弃结构化剥离**，只保留
  网页端关键字规则 —— 宁可留广告，绝不误删正片。异域段改为「先收集
  候选、再统一裁决」，避免中途误判即删。
- **原子分片落盘**：先写 `.tmp` 再 `rename` 成 `.seg`，`.seg` 存在即完整。
- `filter()` 与 7 个关键字一字未改，第三十九轮「绝不丢正片」的修复保留。

### 验证

9 类等价样本（异域广告段 / CUE 配对 / CUE 无 IN 有 DISC / CUE 未闭合 /
正片换 CDN 同域 / 正片三段 / 广告插中间 / 关键字广告 / 安全帽超限）
全部通过：**正片分片零丢失**，广告在可判定时被剥离，不可判定时安全保留。
自检与两份工作流「源码版本自证」要求 `_readFrozen` / `_freeze` /
`_overSafetyCap` / `cueRanges` / `await tmp.rename(segFile.path);`，
并禁止有效代码出现旧 `bool inAd = false;`。反向测试注回旧 CUE 逻辑，
自证准确报「会删掉正片」并退出 1。构建轮次 **`v1.0.2 · r47`**。

> 仍是源码交付：沙盒无 Flutter / Dart / Android SDK，未实机编译；
> 等价样本用 Python 复刻逻辑验证。覆盖仓库源码后重跑 CI，并下载新
> artifact 重新安装。

---

## 第四十六轮：集数按钮「已观看进度」恢复生效（2026-12-13）

### 反馈

「之前让你做的那个集数按钮显示已观看进度好像不生效了」——
按钮边框、顶部进度轨、从左填充色块都不再随观看出现。

### 三个叠加根因

1. **写 A 读 B（别名不一致）**：第四十轮把 `VideoItem.videoKey` 改成
   `progressKeyForTitle(title)`，但详情页、播放页、下载页、直链页传进来的
   键并不总来自同一处（`_base.videoKey` / `direct:hash` / 下载任务里记的
   旧 `source::id`）。`Prefs` 只按单一前缀 `wp_${videoKey}_` 读写，
   于是播放页写进一个键、详情页读另一个键，按钮永远是空的。
2. **最后一段进度永远不落盘**：进度只靠 5 秒 `Timer.periodic` 写。
   - 用户在两次 tick 之间返回 → `dispose()` 直接 cancel timer，那一段丢
   - 切集时 `_pickEpisode` 直接改 `_index` 再 `_start()`，下一次 tick 写的
     **是新集**，旧集进度停在 5 秒前或 0
   第四十三轮改 `dispose()` 暂停逻辑时也没补 flush，问题被放大。
3. **异步竞态冲掉新值**：播放页 `_loadProgress()` 是 `await` 的，旧版
   `_progress.value = m` 整张替换；若 5 秒定时器先写入当前集，随后
   `_loadProgress` 返回磁盘旧快照，进度条又会闪没。
   详情页则只靠 `Navigator.pop().then()` 清 `_progressKey` 这一条路径刷新，
   版本/来源一变就漏。

### 修复

- `Prefs.progressAliases(videoKey, title)` 统一别名，`setProgress` /
  `setFinished` **双写**，`getProgress` / `isFinished` / `allProgress`
  **合并读**（同集取较大值）。旧键与新键不再互相遮蔽。
- 新增 `Prefs.progressVersion`（`ValueNotifier<int>`），每次写盘自增；
  详情页选集区用 `ValueListenableBuilder` 监听，`_progressFor` 缓存键带
  版本号，播放页一写盘，详情页自动拿到新快照。
- 播放页 `_saveProgress()` 统一为「立刻落盘 + 更新 notifier」，并在
  **切集前、退出页前**各调一次；`_loadProgress()` 改成合并而非覆盖。
- 完成态加 `_finishedWrittenEpisode` 去重：`VideoPlayerController` 的
  listener 每帧触发，否则 `progressVersion` 会被刷爆、后台详情页疯狂 rebuild。
- 续播 `getProgress` 同样带标题别名，2%~95% 跳回原来位置。

### 防回归

自检与两份工作流「源码版本自证」要求 `progressVersion` /
`progressAliases` / `_finishedWrittenEpisode` / dispose 与切集前的
`_saveProgress()` / `_loadProgress` 合并逻辑，并禁止有效代码出现无别名的
`widget.prefs.setProgress(widget.videoKey, _index, p);`。
反向测试把旧写法注回，自证准确报「集数进度会写 A 读 B」并退出 1。
构建轮次 **`v1.0.2 · r46`**。

> 仍是源码交付：沙盒无 Flutter / Android SDK，未实机编译。
> 覆盖仓库源码后重跑 CI，并下载新 artifact 重新安装。

---

## 第四十五轮：Flutter 引擎 AAR 本地预取，规避远程 522（2026-12-13）

### 报错

```
:connectivity_plus:releaseCompileClasspath
> Could not resolve io.flutter:flutter_embedding_release:1.0.0-9512026...029f
> Could not get resource https://storage.flutter-io.cn/download.flutter.io/...pom
> Could not GET https://download.flutter.io/...pom
> Received status code 522 from server:
```

**522 ≠ 429**：522 是 Cloudflare 连接超时（源站不可达），不是限流。
第四十三轮修掉了误打 Maven Central 的 429，但那 10 次 × 2s 的 HTTP
重试对 522 只会把构建拖到 5 分钟以上 —— Gradle 会依次打遍所有仓库，
每一次 522 都要等超时，于是日志里反复出现 `Retrying Gradle Build: #1`。

### 修复：编译前预取 + exclusiveContent 独占

`android/prefetch_flutter_engine.sh`：
- 版本号从 `$FLUTTER_ROOT/bin/internal/engine.version` 读（40 位 commit hash），
  Flutter Gradle 插件用的正是 `1.0.0-<hash>`，无需猜版本
- 按序尝试 6 个源：GCS（flutter-action 本身就从这里下 SDK，可达性最好）
  → `storage.flutter-io.cn` → `download.flutter.io` → 清华 TUNA →
  中科大 USTC → 腾讯云；任一命中 `pom + aar` 即停
- AAR 校验前两字节 `PK`（zip）、pom 校验含 `<project`，防止把 522 的
  HTML 错误页当成功；`.module` 可选
- 产物写成本地 Maven 仓库结构的目录，路径写进 `YETV_FLUTTER_ENGINE_MAVEN`
- **全部失败只发 warning 不阻断**，由远程仓库继续兜底

`android/build.gradle.kts`：有本地仓库时用 `exclusiveContent` 把
`io.flutter` 组**唯一**绑定到本地仓库，Gradle 完全不会去打那几个 522 域名；
没有则回退 GCS + 中国官方镜像（不再放 CF 前端 `download.flutter.io`）。
`mavenCentral { content { excludeGroup("io.flutter") } }` 保留，第四十三轮
那个 429 不会回归。

`android/mirrors.init.gradle`：本地引擎仓库插到所有镜像之前（正常分支与
降级重建分支都做），并把 HTTP 重试从 10 次 × 2s 收敛到 **3 次 × 1.2s**，
让偶发失败快速跳过而不是拖满 5 分钟。

两份工作流在 `flutter pub get` 前新增「预取 Flutter 引擎 AAR」步骤，
编译步骤开头打印 `本地引擎仓库: ...`，日志一眼可确认走的是哪条路径。

### 防回归

自检与两份工作流「源码版本自证」要求 `prefetch_flutter_engine.sh` 的
`engine.version` / `YETV_FLUTTER_ENGINE_MAVEN` / `504b` / 多源列表，
`build.gradle.kts` 有效代码必须出现 `exclusiveContent {`、
`mirrors.init.gradle` 的 `max.retries': '3'` 与 `def localEngine`。
反向测试：注掉 `exclusiveContent`，自证准确报「远程 522 仍会被打到」并退出 1。
沙盒无 Flutter 时预取脚本走 warning 优雅退出（rc=0），不阻断构建。
构建轮次 **`v1.0.2 · r45`**。

> 仍是源码交付：沙盒无 Flutter / Android SDK，未实机编译；这批用户提供的
> 站点与 GitHub 链接在当前环境全部不可达，无法替你实测哪个镜像最快，
> 所以做成 6 源按序兜底。重跑后看日志里「✓ 引擎 AAR 已落地本地 Maven: ...」
> 就知道这次命中的是哪个源。

---

## 第四十四轮：过渡动画作用于上方页面区域（2026-12-13）

### 反馈

上一轮的栏目切换动画做错了对象：用户要的是**上方页面内容区**的过渡，
不是 Dock 的动画；切换后页面仍是硬切。

### 根因

```dart
onSelect: (r) {
  setState(() => _current = r);      // ← 硬切先发生
  _switchAnim.forward(from: 0);      // ← 扫光只是事后装饰
}
```

`IndexedStack` 直接换 index 是硬切；同步 `setState` 之后才播动画，
所以扫光是画在**已经换好的新页**上的一层光，用户看到的仍是直接跳变。
而且过渡层用 `Positioned.fill` 铺满整屏，把 `GlassDock` 一起盖住，
观感上更像 Dock 的动画。

### 修复

1. **遮罩峰值才换页**：`onSelect` 先 `_switchAnim.forward(from: 0)`，
   记 `_pendingRoute`，190ms（420ms 动画的 45%，正好遮罩峰值）后用
   `Timer` 才 `setState` 换 `IndexedStack` → 硬切被遮罩盖住，形成
   「旧页淡出 → 换页 → 新页淡入」
2. **过渡层严格限定在页面区域**：`bottom: 76.0 + 底部安全区`，
   放在 `IndexedStack` 之后、`GlassDock` 之前，不覆盖 Dock；
   Dock 自己的水滴 spring 吸附动画完全不动
3. `_PageSwitchPainter` 改为钟形包络（0→1@t=0.45→0）的白色微光 +
   上下羽化 + 一道自上而下的折射带。只用白色微光，深浅模式都不会
   出现「瞬间变回黑色主题」
4. 仍是**纯 CustomPaint 自绘**：不用 `Opacity` / `Transform` /
   `AnimatedSwitcher` 包页面，渲染树里不新增 layer，Luna 的
   `BackdropFilter` 照样采得到壁纸
5. `dispose` 取消 `_switchTimer`，定时器回调带 `mounted` 检查

### 防回归

自检与两份工作流「源码版本自证」要求 `_PageSwitchPainter` /
`_pendingRoute` / `_switchTimer` / `milliseconds: 190` /
`bottom: 76.0 + MediaQuery.paddingOf(context).bottom`，并禁止有效代码
出现 `setState(() => _current = r);`（同步换页）与旧整屏
`class _TabSwitchPainter`。反向测试：把同步换页注回，自证准确报错并退出 1。
构建轮次 **`v1.0.2 · r44`**。

> 仍是源码交付：沙盒无 Flutter / Android SDK，未实机编译。
> 覆盖仓库源码后重跑 CI，并下载新 artifact 重新安装。

---

## 第四十三轮：429 引擎仓库 / 栏目过渡 / 退出暂停 / 后台下载保活（2026-12-13）

### ① CI 报错（截图）

```
:connectivity_plus:releaseCompileClasspath
> Could not resolve io.flutter:flutter_embedding_release:1.0.0-9512026...
> Could not GET https://repo.maven.apache.org/maven2/io/flutter/...pom
> Received status code 429 from server: Too Many Requests
```

**根因不是镜像没配，是 Flutter 引擎仓库被弄丢了**：
`io.flutter:flutter_embedding_*` 只发布在 `storage.googleapis.com/download.flutter.io`，
Maven Central 根本没有。Flutter Gradle 插件会把它动态注入 `project.repositories`，
但 `mirrors.init.gradle` 降级分支的 `handler.clear()` 重建仓库时把它清掉，
加上根 `build.gradle.kts` 只有 `google()` + `mavenCentral()`，Gradle 只能去
Maven Central 找一个不存在的 AAR → 共享出口 IP 下必回 429。

修复：
- 根 `build.gradle.kts` 显式声明引擎仓库（中国镜像 `storage.flutter-io.cn`
  优先，官方兜底），并给 `mavenCentral` 加 `content { excludeGroup("io.flutter") }`，
  **从源头掐断那次 429 请求**
- `mirrors.init.gradle` 降级分支改为「记住原有仓库 URL → 镜像插最前 →
  原仓库按序补回」，并显式补 `FLUTTER_ENGINE_URLS`，不再清空
- 补上此前只在注释里承诺过的 HTTP 参数：60s 连接 / 120s 读取 / 10 次重试 /
  2s 起始退避（`org.gradle.internal.http.*`），429 时不再「Retrying #1, 100ms」后放弃

### ② 切换底部栏目时添加过渡动画

按「切换底部 Dock 栏目时加过渡动画」理解实现。
**没有**用 `AnimatedSwitcher` / `FadeTransition` / `ScaleTransition` —— 它们会
push `OpacityLayer` + `TransformLayer`，把玻璃卡片与 `AppBackground` 隔开，
Luna 的 BackdropFilter 采不到背景，整屏退回纯色块（第十二 / 十七轮的教训）。

改成 420ms 自绘 `_TabSwitchPainter`：一道横向折射扫光 + 极淡亮度渐变，
挂在根 Stack 最上层、`IgnorePointer`，只在自己 canvas 上画，
**渲染树里不多出任何 layer**，Dock 水滴的 spring 吸附动画照常叠加。

### ③ 返回首页后后台还在播视频

真因是 `_start()` 的异步竞态：`await M3u8AdFilter.prepare()`（网络抓清单）
和 `await c.initialize()` 期间用户可能已经点返回，旧版没有任何 disposed /
退出检查，异步流程会在页面销毁后继续建 controller 并 `await c.play()` ——
声音在首页响起，而播放器已不在树上，只能重进该影视才能暂停。

修复：`_disposed` / `_leaving` 标志 + `ModalRoute.animation` 状态监听。
- pop 转场一开始（`AnimationStatus.reverse`）就 `pause()`，不用等 dispose
- `_start()` 在 prepare 之后、initialize 之后各检查一次，退出则直接
  `await c.dispose()` 返回
- `dispose()` 先暂停再释放，避免与 ExoPlayer 释放竞态留尾音

### ④ 后台下载很慢甚至长时间不动

`startForeground` 只提升进程优先级，**挡不住 Doze**：CPU 休眠后 Dart isolate
被挂起、WiFi 进省电、网络窗口收紧，Dio 的 stream 长时间没数据。
前台服务补上 `PARTIAL_WAKE_LOCK` + `WIFI_MODE_FULL_HIGH_PERF`，
`onDestroy` 释放；`connectTimeout` 30s → 15s，交给 `_withRetry` 的 4 次退避
更快换连接重试。队列清空且无整合下载时 `_maybeStopForeground()` 停服释放锁，
不会下载完还一直耗电。

### 防回归

自检脚本与两份工作流「源码版本自证」检查：引擎仓库 URL / `excludeGroup` /
`FLUTTER_ENGINE_URLS` / HTTP 退避参数 / `_TabSwitchPainter` /
`bool _disposed` / `PARTIAL_WAKE_LOCK` / `_maybeStopForeground`，
并禁止 `main.dart` 出现 `AnimatedSwitcher(`。构建轮次 **`v1.0.2 · r43`**。

> 仍是源码交付：沙盒无 Flutter / Android SDK，未实机编译。
> 覆盖仓库源码后重跑 CI，并下载新 artifact 重新安装。

---

## 第四十二轮：下载前剥离广告分片，再开始下载（2026-12-12）

### 现象

上一轮已让下载侧复用播放页去广告链路，但用户实测**下载下来还是有广告**。
要求「在下载前就剥离广告分片，然后再开始下载」。

### 三个根因

**① 关键字规则识别不了「广告 CDN 独立段」**
很多源用 `#EXT-X-DISCONTINUITY` 插一段来自广告域名的分片，URL 全是普通
`.ts`，7 个关键字一个都不命中。上一轮把它归为「已知边界」，实际就是本次
用户遇到的主流形态，不能继续放着。

**② 分片缓存按索引命名，复用了旧广告分片（最隐蔽）**
`seg_${t.id}/$i.seg` 只按序号存。同一任务重新下载时，新清单剥离广告后
索引重排，`0.seg` 直接命中上次留下的**广告分片**并跳过请求；concat 又按
`$i.seg` 拼，于是「逻辑上去广告了、成品里广告一秒没少」。这解释了为什么
换了过滤规则观感却没变。

**③ 没有「下载队列与干净清单一致」的硬校验**
下载侧自己再解析一遍清单，若出现相对 URL / master 未展开等分叉，广告
分片可能悄悄回到队列。

### 修复

1. **`M3u8AdFilter.stripAdSegments()`（下载前剥离）**：在**发出任何分片
   请求之前**，把广告段从清单整段删掉，再交给 `filter()` 跑网页端关键字规则。
   播放页与下载侧仍共用 `_cleanOne()` 单一真源，剥离结果完全一致。
   两个数据驱动信号，都不看时长、不看位置：
   - **SCTE-35 标准插流标记**：`#EXT-X-CUE-OUT` / `CUE-IN` 区间，或
     `#EXT-X-DATERANGE` 带 `SCTE35-OUT`，删区间内的分片块
   - **第三方广告域独立段**：按 DISCONTINUITY 切段，统计分片 URL 的 host，
     某段全部 host 都不是主体 host、主体分片 ≥ 该段 2 倍、该 host 只被
     这一段使用、且**注册域与主体不同**，才判广告段
2. **安全约束**：正片「后半程整体换 CDN」两边数量接近不触发；「瞬时切
   CDN 又切回」因注册域相同不触发；正片多段章节 host 一致不触发。
   **没有**回归第三十九轮「只保留最长段」的启发式。
3. **显式分片清单**：`CleanPlaylist.segments` 给出剥离后实际要下载的绝对
   URL；`_downloadM3u8()` 先展示「已剥离 N 个广告分片 · 待下载 M 个」，
   再进入 `_downloadPlaylist()` 发起第一个分片请求。
4. **一致性硬校验**：解析出的队列与 `segments` 逐项比对，不一致直接报错
   阻止下载，绝不悄悄把广告带回来。
5. **内容寻址缓存**：`$i-${_segHash(url)}.seg`（32 位 FNV-1a，无新依赖），
   URL 一变文件名就变；concat 清单同步使用新文件名，旧广告分片不会再被复用。

### 验证

等价实现跑 9 类样本：片头 2 片异域广告、广告插正片中间、CUE-OUT/CUE-IN、
关键字+异域并存、正片多段章节、正片双 CDN 均衡、正片瞬时切 CDN 又切回、
仅关键字广告、无广告普通清单 —— **广告全部剥离、正片分片零丢失**。
反向测试：把 `$i.seg` 注回源码，CI 自证准确报「分片缓存仍按索引命名」并退出 1。

### 防回归

自检脚本要求 `stripAdSegments` / `_registrable` / `hostsExclusive` /
`segmentsOf` / `正在剥离广告分片…` / `cp.segments, token` / `_segHash` /
一致性校验文案，并禁止有效代码出现 `只保留最长的一段` 与按索引的
`$i.seg`；两份工作流「源码版本自证」做同样检查。构建轮次
**`v1.0.2 · r42`**。

### 仍建议你配合的一件事

下载页卡片现在会显示「已去除 N 个广告分片」与「已剥离 N 个 · 待下载 M 个」。
若装新包后 **N 仍为 0**，说明该源广告形态不在上述两类信号内（例如广告与
正片同域名同路径、且无 CUE 标记）——这时请把播放页在「正在去除广告分片…」
时抓到的**原始 m3u8 清单文本**发我，我按实际特征补规则，不再靠猜。

> 仍是源码交付：沙盒无 Flutter / Android SDK，未实机编译。
> 覆盖仓库源码后重跑 CI，并下载新 artifact 重新安装。

---

## 第四十一轮：下载侧完全复用播放页去广告链路（2026-12-12）

### 现象

用户反馈「广告分片一秒都没有去掉」，要求**使用 App 播放页里的去广告逻辑**
来剥离广告分片后再下载。

### 根因：两条链路分叉了

| | 播放页 | 下载侧（旧） |
|---|---|---|
| 抓清单 | `M3u8AdFilter._fetch()`（独立 Dio / bytes） | `DownloadService._fetchText()`（stream Dio） |
| 过滤 | `filter(raw, dropAdSegments: false)` | `filter(text)` → **默认 `dropAdSegments: true`** |
| 夹在 EXTINF 与 URL 之间的 KEY | 保留（KEY 持续作用于后续分片） | **整块丢弃** |
| master 子清单 | 自己抓、同样过滤、写本地文件 | 只 `_fetchText` 一次再过滤，URL 绝对化口径不同 |

`true` 分支会把 `#EXT-X-KEY` 一并删掉，KEY 是**持续生效**的，删掉后后续
正片分片不解密；同时统计用的 `removedCount()` 也走默认 `true`，与播放页
口径不同。结果是「在线播放正常、下载出的 MP4 里广告依旧」。

### 修复：单一真源

`M3u8AdFilter` 新增 `_cleanOne(url)`：抓清单 → `filter(..., dropAdSegments:false)`
→ `_absolutize`（分片与 KEY URI 绝对化），返回 raw / 干净文本 / 剔除数。

- `prepare()`（播放页）改为从 `_cleanOne()` 取文本，master 子清单同样走它；
  播出的仍是本地清单，行为不变
- 新增 `fetchCleanForDownload()`：与 `prepare()` 共用 `_cleanOne()`，master
  自动展开第一份子清单并同样过滤，返回 `CleanPlaylist(text, baseUrl, removed)`
- 下载侧 `_downloadM3u8()` 直接拿这份清单交给 `_downloadPlaylist()` 解析，
  **不再二次过滤**、不再自己抓清单；下载的每一个分片就是播放页正在播的
  那一个，广告分片在生成 `segs` 之前已被剥离
- `removedCount()` 改为 `dropAdSegments:false` 同口径
- `_fetch()` 补上忽略自签证书（与下载侧原 Dio 一致），避免原本能下的源
  变成抓清单失败；删掉已成孤儿 `_fetchText()`

`filter()` 本身一字未改：仍是网页端逐行语义 + 7 个关键字 + 「只删
DISCONTINUITY 标记行、绝不丢正片分片」，第三十九轮的修复完整保留。

### 验证

等价实现跑典型样本（片头 2 个 `/ads/` 分片、正片被 DISCONTINUITY 切成
两段且带 AES KEY、中间插 1 个 `sponsor` 分片）：
广告 3 个全剥离、正片 4 个零丢失、KEY 保留、`removedCount=3`、master
正确展开第一份子清单；播放页与下载侧拿到的是同一份文本。

### 防回归

自检脚本要求 `class CleanPlaylist` / `_cleanOne` / `fetchCleanForDownload` /
`cp.baseUrl, cp.text, cp.removed`，并**禁止**下载侧再出现
`M3u8AdFilter.filter(` / `removedCount(` / `_fetchText(`；两份工作流
「源码版本自证」在 analyze 之前做同样检查。构建轮次 **`v1.0.2 · r41`**。

### 已知边界（需要你配合）

若某个源的广告分片 URL **完全不带 7 个关键字**，播放页逻辑同样识别不了，
下载自然也去不掉 —— 这是第三十九轮「宁可少去广告，绝不删正片」的明确取舍，
没有可靠信号能区分这类广告和正片。
下载页卡片会显示「已跳过 N 个广告分片」：N=0 即命中此情况，
发我一份带广告的**原始 m3u8 清单文本**（播放页「正在去除广告分片…」时
抓的那份），我按实际 URL 特征补规则，不再靠猜。

> 仍是源码交付：沙盒无 Flutter / Android SDK，未实机编译。
> 覆盖仓库源码后重跑 CI，并下载新 artifact 重新安装。

---

## 第四十轮：进度串片 / 播放页选集无进度 / ZIP 后清理原文件（2026-12-12）

### 现象

- 图一：没看过「仙逆」，选集里的 **1 / 2 / 9 集**却带蓝色已看描边
- 图二：视频已播到 09:23 / 24:33（约 38%），当前集按钮 151 上**没有进度**
- 整合下载打包成 ZIP 后，原始单集 MP4 仍留在 Download 目录

### 根因一：videoKey 退化成「采集源名」

`api.dart` 解析搜索结果时：

```dart
key: _s(m, ['key', 'Key', 'source']),
```
接口不给 `key` 时回落成 `source`；而 `models.dart` 旧实现是
`videoKey => key.isNotEmpty ? key : '$source::$id'`。于是同一采集源的
**每一部片共用同一个 videoKey**（`dyttzy` / `ruyi` / `ffzy`…），
进度存成 `wp_dyttzy_0`、`wp_dyttzy_1`、`wp_dyttzy_8` —— A 片看的第
1/2/9 集，就会显示到 B 片的按钮上。截图里四个源按钮正好印证。

**改为以标题为稳定身份**：`VideoItem.progressKeyForTitle()` 做去空白、
折叠空白、统一小写；`videoKey` 优先返回它。不同片绝不串进度，
同一部片切换采集源 / 清晰度 / 变体仍共享进度。配套：

- `Prefs.migrateLegacyProgress()` 一次性把旧 `source::id` 键下的进度搬到
  新标题键（依据观看记录里的 videoKey ↔ title 映射），**故意跳过不含 `::`
  的脏别名键**，避免把混合进度扩散到多部片；`main.dart` 启动时 `await`
  它，保证详情页第一次读进度前已完成
- 详情页 `seen` 阈值 `p > 0` → `p > 0.01`，刚打开看几秒不再被当成「有记录」

### 根因二：播放页选集网格压根没读进度

播放页只在 `_start()` 里 `getProgress()` 做续播，`allProgress()` 一次都没调用，
选集格子只有 `active` 描边。而详情页早已有批量进度绘制 → 两页不一致。

现在播放页加 `ValueNotifier<Map<int,double>>`，`_loadProgress()` 批量读，
`_saveProgress()` 每 5 秒同步更新当前集；用 `ValueListenableBuilder` 只刷新
选集背板，**不重建整页**（170 集也不卡）。格子绘制与详情页同款：
顶部 3px 横向轨宽度填满按钮 + 从左按比例填充的淡色块 + 已看描边。

### 根因三：ZIP 完成后没清源文件

`ZipWriter.writeStore()` 成功后直接置 completed。现在**写 ZIP 成功后**
才逐个删除 `entries` 引用过的单集 MP4，跳过 `outPath` 自身防误删；
删除失败不影响完成态，清掉 `BundleChild.filePath` 防止重启恢复复用失效路径，
完成文案显示「已清理 N 个原文件」。

### 防回归

自检脚本与两份工作流的「源码版本自证」都检查：`progressKeyForTitle` /
`migrateLegacyProgress` / `await prefs.migrateLegacyProgress()` /
`ValueListenableBuilder<Map<int, double>>` / `final seen = p > 0.01` /
`removed.add(e.path)`，并检测旧 `String get videoKey => key.isNotEmpty` 回流。
构建轮次升到 **`v1.0.2 · r40`**。

> 仍是源码交付：沙盒无 Flutter / Android SDK，未实机编译。
> 覆盖仓库源码后重跑 CI，并下载新 artifact 重新安装。

---

## 第三十八轮修错：CI `dart analyze` 6 个 error（2026-12-11）

### 日志结论

`Dart 静态分析` 6s 失败，退出码 3 = 存在 `error` 级诊断。可见部分全是
info / 1 条 warning，**都不致命**（`--no-fatal-warnings`）。6 个 error
来自两处笔误，是我上一轮新增代码时写错的：

| 文件 | 错误 | 根因 |
|---|---|---|
| `core/prefs.dart:135` | 4 条（`expected_token` / `not_initialized_non_nullable_instance_field` / `missing_method_parameters` / `await_in_wrong_context`） | 写成 `Future<bool> shouldShowSplash async {` —— 既不是 getter 也不是方法，Dart 解析成「未初始化的非空字段 + 悬空方法体」 |
| `main.dart:126` | `invocation_of_non_function_expression` | 跟着上一处：字段不是函数，`prefs.shouldShowSplash()` 不能调用 |
| `ui/home.dart:771 / 778` | `undefined_class 'Timer'` / `undefined_identifier` | 新增轮播用了 `Timer.periodic`，文件顶部漏 `import 'dart:async';` |

### 修复

- `Future<bool> shouldShowSplash() async { ... }`（补参数列表，调用点括号不变）
- `home.dart` 补 `import 'dart:async';`
- 顺手删掉 `player.dart` 未使用的 `_fmtClock`，日志里唯一一条 warning 也清掉
- 全仓扫描同类非法 `Future<X> name async {` 声明：0 处

### 防回归（两道）

1. **自检脚本**：`shouldShowSplash()` 必须为带括号方法、禁止旧笔误、
   `home.dart` 必须 import `dart:async`、禁止 `_fmtClock` 回流，并全仓扫
   同类非法声明
2. **两份 Flutter 工作流的「源码版本自证」**：在 analyze 之前秒级检查这两个
   语法陷阱，命中即 `::error::` + `exit 1`，不用等 65s 分析
   （单仓工作流同时修了 `P=""` 时 `"$P/lib/..."` 变成 `/lib/...` 的
   路径拼接问题，改为 `"${P}lib/..."`）

本地**实际执行**了两份自证步骤：当前源码全 `OK` / rc=0；把两处笔误注回
后 rc=1 并准确报出两条 `::error::`。

> 注意：这轮修的是语法错误，与上一轮「界面怎么不一样」是两件事。
> 仍必须把交付包 `YETVPlusFlutter/` 下内容完整覆盖仓库同名目录，
> 重跑 CI 后**下载新 artifact 重新安装**；光重跑不会改变手机上已装的 APK。

---

## 第三十九轮：下载去广告把正片一起删了（2026-12-11）

### 现象

用户反馈：下载出的视频**连正片一起被去除了**（时长明显变短 / 只有一段 /
甚至只剩广告）。上一轮为修「下载的剧集没有去广告」引入的副作用。

### 根因：一个错误的启发式

第三十八轮把 `filter()` 改成：

```
按 #EXT-X-DISCONTINUITY 把清单切段 → 累计每段 #EXTINF 时长
→ 只保留最长的一段（当作正片）→ 其余整段丢弃
```

「最长的一段 = 正片」这个假设**完全不成立**：

| 真实形态 | 后果 |
|---|---|
| 正片自己被 DISCONTINUITY 分段（多段正片 / 码率或分辨率切换 / 章节切换） | 只留最长段 → 正片大片丢失 |
| 广告插在**正片中间**，把正片切成前后两半 | 前后两半都短于广告段 → 正片全丢 |
| 片头广告 60s，正片被切成多个 10s 段 | 广告段最长 → **保留广告、丢掉正片** |

而且 `raw.any(isDisc)` 一为真就走这条分支，绝大多数正常多段片都会命中。
**数据丢失比广告严重得多**，这个启发式必须整体删除。

### 修复：严格回到网页端逐行语义 + 一处安全增强

`filter()` 重写，两条规则、**绝不因为 DISCONTINUITY 丢任何分片**：

1. 遇到 `#EXT-X-DISCONTINUITY` 标记行 → **只删标记行本身**，后面的分片照常保留
2. 遇到 `#EXTINF:` → 向前定位这个分片块**真正的 URL 行**再判 7 个关键字；
   命中才删分片。下载链路删整块（含夹着的标签，不留悬空 KEY），
   在线播放严格照网页端 `i += 2` 只删 EXTINF + URL 两行

增强点：URL 不一定紧跟 EXTINF，中间可能夹 `#EXT-X-KEY` /
`#EXT-X-BYTERANGE` / DISCONTINUITY。向前定位真正的 URL 再判，且
**夹着的 KEY 标签保留**（它持续作用于后续分片，删掉反而会破坏 AES 解密）。
畸形清单（EXTINF 后没有 URL）自动退回逐行原版，不吞掉下一块。

### 明确取舍（重要）

若某源的广告分片 URL **完全不带任何关键字**，那部分广告会保留下来。
没有任何可靠信号能把它和正片区分开 —— **宁可少去广告，也绝不删正片**。
7 个关键字（sponsor / /ad/ / /ads/ / advert / advertisement /
/adjump / redtraffic）一个未改。

`removedCount()` 仍只数非 `#` 的 URL 行，下载页「已跳过 N 个广告分片」
不会再把正片算进去。

### 验证（6 类样本 × 下载/播放两链路，全部通过）

| 样本 | 断言 |
|---|---|
| A 正片被 DISCONTINUITY 切成 3 段、无广告 | 4 个正片分片零丢失 |
| B 片头广告 + 正片被切成 2 段（用户场景） | 广告全删、3 个正片分片全留 |
| C 广告插在正片中间 | 广告删、前后正片都留 |
| D AES KEY 夹在 EXTINF 与 URL 之间 | KEY 保留、广告删、正片留 |
| E master playlist（无 EXTINF） | 子清单 URL 全保留 |
| F 广告 URL 不带关键字 | 全部保留（明确取舍，不丢正片） |

### 防回归

- 自检脚本：有效代码里出现 `bestDur` / `bestIdx` / `parts[bestIdx]` /
  `List<List<String>> parts` 直接报 E；要求存在 `_isDisc` / `_isAdUrl` /
  `isAdUrl(lines[j])` / 「宁可少去广告」/「数据完整性优先」，
  并逐个校验 7 个关键字
- 两份 Flutter 工作流的「源码版本自证」在 analyze 之前 grep 同样的
  禁止标识符，命中即 `exit 1`
- 第三十八轮 README 里那段「只保留最长的一段」已加醒目推翻说明

> 仍是**源码交付**：沙盒无 Flutter / Android SDK，未实机编译。
> 覆盖仓库源码后重跑 CI，并下载新 artifact 重新安装。

---

## 第三十八轮补遗：为什么界面「怎么不一样」（2026-12-11）

### 现象

用户截图仍是**旧版首页**：顶部两行分类栏（电影/电视剧/动漫/综艺/纪录片
+ 最新/经典/豆瓣高分…）、3 列海报网格直接顶到上面、右下 87% 下载圆环，
没有轮播图、没有筛选按钮。

### 结论：跑的是旧 APK，不是新代码

核对结果：

| 检查项 | 结果 |
|---|---|
| 工作区 `home.dart` 副本数 | 1 份，只有 `YETVPlusFlutter/lib/ui/home.dart` |
| 该副本含 `_HomeCarousel` / `_FilterBubble` | 6 / 5 处 |
| 该副本含旧的 `height: 44,` / `height: 38,` | **0 处** |
| 交付包 `YETVPlusFlutter.zip` 内的 home.dart | 同样含轮播、0 处 44/38 |
| CI 工作流 | `actions/checkout@v4` 拉仓库代码，`working-directory: YETVPlusFlutter`，无任何拉旧源码覆盖逻辑 |

也就是说**沙盒源码和交付包都是新的**；GitHub 仓库里的 `YETVPlusFlutter/`
不会因为我交付了 zip 就自动更新。常见四种情况：

1. 只替换了 `.github/workflows/*.yml`，没覆盖 `lib/` 等源码
2. 解压后多套了一层目录，变成 `YETVPlusFlutter/YETVPlusFlutter/lib/...`
3. 重跑了 CI，但手机上装的还是上一次下载的 APK（没重新下载安装）
4. 用的是另一个仓库 / 另一条工作流

### 这轮加的两道保险

**① CI「源码版本自证」**（两份 Flutter 工作流都有，在编译之前）
检查 9 组第三十八轮特征：`_HomeCarousel` / `_FilterBubble` /
`fetchRemoteConfig` / `dropAdSegments` / `_detectM3u8` / `_etaText` /
`muteAnnouncementFor72h` / `kTokenRefreshIntervalMs = 7 * 24` /
`notifyDownloadComplete`，并确认旧的 `height: 44,` 已消失。
任一缺失 → `::error::` 秒失败，日志明确提示「仓库仍是旧代码」，
不再花 7 分钟编译出一个「怎么不一样」的旧界面。
单仓工作流还带路径探测：检测到双目录结构会 warning 提示改用
根目录 `.github/workflows/build-both.yml`。

**② 应用内构建轮次**
`我的 → 设置` 标题栏右侧显示构建轮次（`kBuildRound`，当前 `v1.0.2 · r47`）。
以后反馈界面问题时，截图带上这一行就能立刻确认是不是最新包。

### 正确更新姿势（三步，缺一不可）

1. 解压 `YETVPlusFlutter.zip`，把 **`YETVPlusFlutter/` 里面的内容**
   完整覆盖到仓库同名目录（注意：是覆盖目录内容，不要再套一层）
2. 重跑 workflow，日志看 `===== 源码版本自证 =====` 全是 `OK`
3. **下载新 artifact 并重新安装到手机**——光重跑 CI 不会改变手机上已装的 APK

---

## 第三十八轮：下载去广告 / 公告浅白 72h / 首页轮播 / 云端背景（2026-12-10）

### 1. 下载的剧集没有去广告（两个真因）

**① 广告是整段插进来的，不是靠 URL 关键字**
网页端 `filterAdsFromM3U8` 的逐行规则只删 `#EXT-X-DISCONTINUITY` 标记行
和命中 `sponsor / /ad/ ...` 的 EXTINF+URL 对。但采集源常见做法是：
用 `#EXT-X-DISCONTINUITY` 把一段广告（分片 URL 全是普通 `.ts`，不含任何
关键字）包起来插在正片前/中/后。旧版 `filter()` 命中 0 条，成品 MP4
自然带着广告（已跳过 N 个广告分片也永远显示 0）。

> ⚠️ **本段做法已被第三十九轮推翻，勿再采用**。当时为「去广告」改成
> 「按 DISCONTINUITY 切段、累计每段 `#EXTINF` 时长、只保留最长的一段」，
> 结果把被 DISCONTINUITY 分段的**正片一起删掉了**。详见文首
> 「第三十九轮：下载去广告把正片一起删了」。现行实现严格回到网页端
> 逐行规则（只删 DISCONTINUITY 标记行 + 按分片 URL 关键字删块），
> **绝不因为 DISCONTINUITY 丢任何分片**。

`filter()` 现行规则：只删 `#EXT-X-DISCONTINUITY` 标记行本身；遇到
`#EXTINF:` 向前定位这个分片块真正的 URL 行，命中关键字就删该块；
播放列表级标签与 AES `KEY` 全部保留。在线播放 `prepare()` 传
`dropAdSegments: false`，严格照网页端只删 EXTINF + URL 两行。

**② URL 不带 .m3u8 时走错分支**
`_run()` 旧版用 `t.url.contains('.m3u8')` 判断。采集源给的剧集地址常是
重写路径 / `?url=...`，于是整个播放列表被当成视频文件下载下来 —— 既
没去广告也没转译。现在 `_detectM3u8()` 先抓前 512 字节判断是否
`#EXTM3U`（明确 .mp4/.mkv 等后缀直接跳过嗅探），不依赖 URL 后缀。

下载页卡片额外显示「已去除 N 个广告分片」。

### 2. 下载页任务卡片没有进度

`_SmoothProgress` 旧版是 `TweenAnimationBuilder`：下载引擎每 200ms
`notifyListeners()` 一次，每次 rebuild 都新建 Tween → 动画反复从头跑，
视觉上进度条一直空着。现在换成 `AnimationController` 的 StatefulWidget，
只有目标百分比变化才 `animateTo`；总大小未知时直接走不确定态动画。

同时新增：**任务添加时间**（今天显示时刻、跨天显示日期）、
**预计剩余时间**（优先按实时网速 / 剩余字节，其次按「已完成比例 vs
已耗时」外推，都没有显示「计算中」）、大号百分比、分片数与已下载字节。

### 3. 公告弹窗

- **不受个性化影响**：固定 `Color(0xFFF7F8FA)` 浅白底 + 深色字，
  不读 `AppState` / `GlassScope` / 主题色 / 品牌色；换深色模式、换主题
  都不会变。
- **加载页就加载**：`_bootstrap()` 在法阵开屏期间并行预取
  （`api.fetchAnnouncement()` → admin/config 多路径 → server-config 兜底），
  并先用本地缓存立刻排队；MainShell 一挂载就弹，无延迟。
- **72 小时不再提示**：勾选写 `announcement_muted_until`，静默期内
  **连公告请求都不发**（`fetchAnnouncement` / 远程 json 的 announcement
  字段 / `_backgroundLoad` 的公告落盘全部跳过）；角色与注册配置照常加载。
- 缓存先弹、网络后到且内容相同不重复弹；内容不同只更新缓存，下次启动生效。

### 4. 下载完成前台消息弹窗

- 原生新增独立高优先级 channel `yetvplus_download_done`
  （`IMPORTANCE_HIGH` + 声音/振动 + heads-up），下载并转译全部完成后
  弹通知，点击回 App；与常驻进度通知互不覆盖。
- App 在前台时同步弹「下载完成」对话框（可一键跳下载页）。
- 整合下载的每集是子任务，`_run(child, announce: false)` 不弹；
  只有整个 ZIP 打包完成由主任务统一提醒一次。

### 5. 首页改版（对齐网页端）

- 上半部 `_HomeCarousel`：**影视海报封面轮换图**，4.5s 自动轮播 +
  手动滑动 + 指示点 + 渐变遮罩 + 片名/年份/评分 + 点击直达详情。
  数据复用当前栏目已加载榜单，不额外发请求。
- 下半部 3 列海报网格、分页/补量/切栏目零重加载逻辑**完全保留**。
- 两行分类栏移除，改为轮换图与网格之间一行间隙右边的
  **`filter_list_rounded` 筛选按钮**（原蓝色图标改掉），点击弹 tips
  气泡（带指向小三角、浅白底）：默认「热门」；大分类
  热门/电影/动漫/电视剧/综艺/纪录片，**只有电影展开子分类**
  （含新增的「动画」「恐怖」等），其他大分类点即应用。

### 6. 加载页 / 云端配置 / 远程背景

- 加载页**每 24 小时显示一次**（`shouldShowSplash`），期间并行：
  拉更新仓库 json → 检查更新（复用同一份，不二次请求）+ 同步背景图
  + 预取公告；步骤文案轮播显示，时长 2.2s。
- `remote_config.dart` 与「检查更新」同源（同一 json、同一组镜像）：
  `bgUrl / backgroundUrl / bg` 取背景直链，`bgVersion / bgHash /
  bgUpdatedAt` 取版本；版本变化或文件缺失才重新下载，下载后**原子覆盖**
  并永久保存在应用私有目录；带 HTTP 200 + JPEG/PNG/WEBP 文件头校验，
  网关错误页不会被当背景图。
- 不再每次启动随机换内置图；用户从相册选过背景则只下载不覆盖。
- 开屏页也优先用已保存的远程图，内置 `bg_default.jpg` 仅首次安装兜底。

**json 字段约定**（沿用现有 `yetvplusupdate.json`，新增 3 个可选字段）：
```json
{
  "versionCode": 4, "versionName": "1.0.3", "apkUrl": "...", "changelog": "...",
  "force": false,
  "bgUrl": "https://.../bg.jpg",
  "bgVersion": "20261210",
  "announcement": "站点公告内容"
}
```
`bgVersion` 变化即重新下载覆盖；不配则用 `bgUrl` 本身当版本标识。
`announcement` 作为服务端 `/api/admin/config` 拿不到时的兜底来源。

### 7. 账号 token 7 天

主动续期周期由 6h / 24h 改为 **7 天**（`kTokenRefreshIntervalMs`），
定时器同步改 `Timer.periodic(Duration(days: 7))`。服务端 access token
若中途过期，仍由第三十七轮的请求级「不带旧 cookie 静默重登 → 重发」
无感兜底，**既不会每 24 小时重置，也不会被踢下线**。

### 8. 说明与限制

- 本次给的 36 个链接（站点、豆瓣代理、采集源、GitHub、图片）在沙盒
  侧全部返回「资源解析服务请求失败」，属出口策略，非源站故障。因此
  **网页端首页源码无法读取**，轮播按「与网页端相似的 banner 形态」实现，
  不是逐像素复刻；若提供 `src/app/page.tsx` 内容可进一步对齐。
- 远程 json 的字段名按常见命名做了多别名兼容，实际字段若不同，把
  `yetvplusupdate.json` 片段发来即可写死。
- 沙盒无 Flutter/Android SDK，未实机编译；Kotlin 原版本轮未改动。

---

## 第三十七轮：24h token 过期真正根治 + 字体回退 1 倍（2026-12-09）

### 现象

升级后过约 24 小时，搜索页仍显示
`搜索失败：FormatException: Unexpected character (at character 1) Access token expired`。
第三十六轮加了「识别过期文本 → 静默重登 → 重发」，但没根治。

### 三个真因

1. **重登请求带着已过期的 Cookie**。`_headers()` 无条件附 `Cookie:`，
   而 `/api/login` 经过同样的中间件：服务端在校验 body **之前**就先
   校验 token，发现过期直接返回 `Access token expired` 纯文本。
   于是 `_silentRelogin()` 永远失败 —— 这是"24 小时之后还是会这样"
   最关键的一环。
2. **重登失败就清 cookie + 切登录页**。`_fireExpired()` 里
   `prefs.logout()` + `onSessionExpired()`，正好把用户踢回登录页。
3. **只在冷启动 / 回前台续期**。App 连续亮屏使用超过 24h（不重启、
   不切后台）时没有任何续期时机，到点必然过期；第三十六轮的
   `refreshSession()` 还要求 `rememberPassword == true`，没勾就没有
   任何凭据可用。

另外豆瓣 CDN 代理（`m.douban.cmliussss.net`）自己的 access token 也
有 TTL，过期同样返回 200 + 纯文本 `Access token expired`；旧版
`_doubanViaProxy` 是**裸 jsonDecode**，FormatException 会冒泡到首页。

### 修复

| 项 | 做法 |
|---|---|
| 重登去 cookie | `_headers({withCookie})`，`login/register` 走 `omitCookie: true`；`_doRelogin()` 先临时摘掉旧 cookie，成功写新 cookie，失败**恢复原 cookie** |
| 绝不踢登录 | `_fireExpired()` 只留诊断标记，删掉 `prefs.logout()` / 回调；登录态只由用户主动退出决定 |
| 凭据 | 登录成功**始终**保存账号密码（勾选只控制登录页是否回填）；主动退出且未勾选时清掉 |
| 6h 定时续期 | 根组件 `Timer.periodic(6h)` 主动 `refreshSession()`，覆盖连续使用 >24h；内部 5min 节流防扎堆 |
| 外部源降级 | 新增 `_decodeExternal()`：豆瓣代理 / 评分 / 自检里所有 `jsonDecode('${resp.data}')` 换掉，token 过期或非 JSON 一律返回 null，由 `douban()` 回退站点接口 |
| 文案 | 过期提示改「连接已过期，正在自动恢复，请重试」；首页不再铺 FormatException 原文 |
| 字体 | 下载页 / 首页 / 搜索页 `textScaler` 全部移除，恢复 **1 倍**；首页分类栏高度回到 44 / 38 |

### 为什么这样能根治 24h

- 每 6 小时换一次 cookie，服务端 TTL 重新计时，永远撞不到 24h 边界
- 即使错过定时窗口，请求撞上过期文本 → 用**不带旧 cookie** 的
  `/api/login` 拿新 token → 原请求自动重发，用户无感
- 万一重登也失败，**不清 cookie、不切页**，只给可重试的中文提示，
  下一次定时 / 回前台 / 冷启动继续尝试
- 豆瓣代理 token 过期与站点登录态彻底解耦，静默回退不报错

---

## 第三十五轮：通知总进度 / 整合可暂停 / 直链 / 记住密码 / 公告（2026-12-09）

### 1. 通知显示总进度，不再是单个任务

`_pushForeground()` 旧版只挑第一个 running/converting 任务，通知栏
显示的是「某一集」的进度。现在聚合所有 running / queued / converting /
zipping / paused 任务，按活跃任务数取平均，网速累加后 `formatSpeed`；
多个任务时标题变成 `YETV PLUS · N 个任务`。与右下角圆环同口径。

### 2. 整合下载为什么不能暂停

旧 `_runBundle(t, use)` 的 `use` 只存在内存里，主任务被 `pause()` 后
子任务 token 没取消、元数据也没落盘，重启 `restore()` 更是直接判
`failed`「请重新创建任务」。三层修复：

- `BundleChild` 持久化 `url / episodeIndex / videoKey / title / poster /
  source / filePath`，`toNewDownload()` 可随时重建子任务
- `pause()` 取消所有 `${id}_cN` token；worker 每取一集前检查主任务
  `paused` 就退出，**不进入压缩**
- `resume()` 对 `isBundle` 直接重跑 `_runBundle(t)`：已完成且文件还在的
  集直接复用 `filePath` 跳过，其余断点续传
- `restore()` 不再判 failed，改为 `paused`「点继续续跑」
- `_activeBundles` 防止重复启动多条流水线

整合下载固定**单线程**（`_bundleConcurrency() => 1`），设置页并发滑块
整体移除；普通下载本来就是 1 线程。

### 3. 直链播放页

- 两个输入框改成登录页 `_field` 同款：圆润矩形 `radius 12` + filled
- `_nameFromUrl()` 从链接末段提取视频名、去 `.mp4/.m3u8/...` 后缀、
  URL 解码，自动填进「视频名称」；用户手动改过后不再覆盖
- `PlayerPage(directLink: true)`：播放页不显示集数区、不显示下载按钮、
  副标题改「直链播放 · 本地通道」
- 普通播放页「下载剧集」→「下载视频」，下载弹窗标题同步改

### 4. 记住密码真的没实现

旧 `_initFields()` 只把「cookie 是否存在」当作 `_remember` 依据，
`_userCtrl/_pwdCtrl` **恒置空**，也从未保存过账号密码。现在：
`Prefs.saveCredentials()` 按勾选状态存/清 `saved_username` /
`saved_password` / `remember_password`；登录成功后写入、取消勾选即清除；
进登录页时回填。cookie 失效再回登录页不用重输。

### 5. 进度条平滑 / 液态玻璃选集 / 浅色按钮

- 下载、转译、压缩、整合子进度统一换成 `_SmoothProgress`
  （`TweenAnimationBuilder` 360ms `easeOutCubic`），不再一格一格硬跳
- 播放页选集原本是普通 `Container` 实色方块，与详情页不同。现在改成
  整块一个 `GlassCard` 背板 + 轻量格子，与详情页同款
- 浅色模式 `blur:0` 按钮旧代码把 `pal.top`（0.74 白）强行覆盖成
  `alpha 0.055`，几乎透明 → 改成浅色 `0.62`，按钮真的变白
- `GlassCard` 新增 `centerContent`，设置页 / 网页设置 / 首页 / 搜索页 /
  管理员顶栏的按钮文字不再偏上

### 6. 播放页缓冲速率

旧 `_onTick()` 无论快慢恒写 `1024*512`（512KB/s）或 0。现在按
`buffered 末端增量 / 真实经过时间` 折算等效字节率（1.5Mbps 码率基准），
再做 0.6/0.4 指数平滑；缓冲不再增长且未在缓冲时归零。

### 7. 公告弹窗不显示（重点）

三个叠加原因：

1. `adminConfig()` 只认 `Config.SiteConfig.Announcement`，其它版本挂在
   `Config.Announcement` / 根 `Announcement` 就取不到；且 `get()` 里
   `jsonDecode` 一失败就被 `catch(_){}` 整段吞掉，返回空公告。
   → `_annFrom()` 多路径递归 + `raw()` 原始文本正则兜底 +
   `serverConfig()` 第二来源。
2. 后台加载在 1.4s 法阵开屏期间就完成，`showAnnouncement()` 通知时
   `MainShell` 还没挂载；虽有 `pendingAnnouncement` 兜底，但旧版把它和
   **持久化 hash** 绑在一起：某次启动写了 hash 而弹窗没出现，之后内容
   不变就永远不弹。→ 改成每次冷启动只要公告非空就排队弹一次，
   hash 只在弹窗真正展示后才写。
3. `_onAnnouncement()` 在 listener 回调里先 `clearAnnouncement()`
   （内部 `notifyListeners`）再 postFrame，容易重入。→ 加
   `_announcementDialogShown` 会话标志，clear/hash/showDialog 全部放进
   postFrame，且弹窗文字改用 `AppColors.textPrimary`（浅色可读）。

### 8. 字体

下载页 / 首页 / 搜索页各自用 `MediaQuery(textScaler: linear(1.5))`
包住本页子树，不影响 Dock、播放器、设置页；首页两排分类栏高度
44/38 → 54/48 适配放大后的文字，避免裁切。

---

## BUILD FAILED：abiFilters 与 splits.abi 冲突（2026-12-08 · 第三十四轮）

### 日志

```
FAILURE: Build failed with an exception.
* Where: Build file '.../android/build.gradle.kts' line: 12
* What went wrong:
A problem occurred configuring project ':app'.
> Conflicting configuration : 'arm64-v8a' in ndk abiFilters
  cannot be present when splits abi filters are set : arm64-v8a
BUILD FAILED in 1m 54s
```

`Where` 指向根 `android/build.gradle.kts:12` 是因为该文件里有
`subprojects { project.evaluationDependsOn(":app") }`，配置阶段提前触发了
`:app` 的评估；**冲突源在 `app/build.gradle.kts` 的
`ndk { abiFilters += listOf("arm64-v8a") }`**。

### 原因

`flutter build apk --split-per-abi` 让 Flutter 插件启用了
`android.splits.abi`（`enable=true; reset(); include(arm64);`），
而 AGP 规定：**`splits.abi` 与 `defaultConfig.ndk.abiFilters` 不能同时
声明同一个 ABI**。第三十三轮为了「非 Flutter 路径兜底」保留了后者，
结果配置阶段直接失败，连 Gradle task 都没真正跑起来。

### 修复

删掉 `app/build.gradle.kts` 里的 `ndk { abiFilters ... }` 整块，ABI 完全
交给 `--split-per-abi`。这个兜底本来就不需要：CI 里 YETVPlusFlutter 工程
只经 `flutter build apk` 构建，双目录工作流的 Kotlin job 用的是 moontv
工程，互不相关。

最终保险仍是构建后的 ABI 自证：解包 APK 查 `lib/`，出现非 arm64 的
`.so` 直接 `::error::` + `exit 1`，不会静默发出 200MB 胖包。

自检加了硬规则：注释以外的代码里出现 `abiFilters` 直接报错，防止改回去。

---

## 为什么 201.6MB 仍是三套 ABI（2026-12-08 · 第三十三轮）

### 日志铁证

```
✓ Built .../app-release.apk (201.6MB)
打包 ABI: arm64-v8a armeabi-v7a x86_64
ABI 数量: 3
15 arm64-v8a / 20 armeabi-v7a / 12 x86_64
```

`.so` 数量**不等**（15/20/12）是关键：说明 `--target-platform android-arm64`
确实生效了——它只减掉了 **Flutter 自身**的引擎 / `libapp.so`（所以 227→201.6MB），
但 `ffmpeg_kit_flutter_new` 的 AAR 自带的三套 `.so` 仍全部进包。

**结论**：`--target-platform` 只控制 Flutter 自己的产物，且 Flutter 插件会
**重新赋值** `defaultConfig.ndk.abiFilters`（覆盖我们写的 `+=`）；无论哪种，
都没让 AGP 过滤 merged jniLibs 里的第三方 AAR。

### 修复：加 `--split-per-abi`

```
flutter build apk --release --no-pub \
    --target-platform android-arm64 --split-per-abi
```

`--split-per-abi` 让 Flutter 插件启用 AGP 的 `splits.abi`，**在打包阶段**
按 ABI 切分，对所有 merged jniLibs（含 AAR 依赖）强制过滤，不再受
`abiFilters` 被覆盖的影响。只给一个 target-platform 时只产出一个：

```
build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
```

### 工作流同步改的点

- 构建命令加 `--split-per-abi`
- 编译后校验 / 签名校验 / 整理产物三处 APK 路径改为**优先探测
  `app-arm64-v8a-release.apk`，回退 `app-release.apk`**，并先打印产物目录清单
- 校验段仍严格解包查 `lib/`：出现非 arm64 的 `.so` → `::error::` + `exit 1`
- 裸 `cp .../app-release.apk` 全部移除

`build.gradle.kts` 的 `abiFilters` 保留作为非 flutter 构建路径的兜底，
启用 splits 时 AGP 会忽略它，最多一条无害 warning。

**预期**：单 ABI + full ffmpeg 约 **85~100MB**。若重跑日志仍显示 3 套 ABI，
说明该 Flutter/AGP 组合忽略了 splitPerAbi，请把「产物目录清单」和
「各 ABI .so 数量」发来，改走方案 B（换轻量 ffmpeg 变体）或构建后
按 ABI 重打包重签名。

---

## 为什么加了 abiFilters 还是 227MB（2026-12-08 · 第三十二轮）

### 真因

`build.gradle.kts` 里的 `ndk { abiFilters += listOf("arm64-v8a") }` **被
Flutter Gradle 插件覆盖了**。工作流跑的是：

```
flutter build apk --release --no-pub
```

`flutter build apk` 不传 `--target-platform` 时默认
`android-arm,android-arm64,android-x64` 三套，Flutter 插件在
`flutter.gradle` 里按它**重新赋值** `defaultConfig.ndk.abiFilters`（赋值，
不是追加）。于是 ffmpeg-kit full 的三套 `.so` 照旧全打进 APK，
体积与优化前一模一样（227MB ≈ 230MB）。

### 修复

两份 Flutter 工作流统一改为：

```
flutter build apk --release --no-pub --target-platform android-arm64
```

不带 `--split-per-abi` 时产物仍是 `app-release.apk`（只是只含 arm64），
上传路径不变。`rust_builder` 与 Rust targets 上一轮已收敛到 arm64，一致。

### CI 自证（避免再靠猜）

构建后新增校验段，解包 APK 打印：

- `===== APK 体积 / ABI 清单 =====`
- `打包 ABI:` / `ABI 数量:` / 各 ABI 的 `.so` 数量
- `APK 体积: N MB`

若 `lib/` 下出现非 `arm64-v8a` 的 `.so` → `::error::` 并 `exit 1`；
体积仍 >130MB → `::warning::`（提示检查 ffmpeg 变体）。
本地用假 APK 做过正反测试：只含 arm64 通过，混入 x86_64 准确报错。

预期单 ABI + full ffmpeg 约 **85~100MB**；若重跑仍明显偏大，说明大头
不在 ABI 数量，需要走方案 B（换轻量 ffmpeg 变体 / MediaMuxer），
届时直接把 CI 日志里的 ABI 清单和体积发来即可判断。

`build.gradle.kts` 的 abiFilters 保留，作为直接 `./gradlew assembleRelease`
（不经 flutter tool）路径的兜底，注释已写明真正生效的是 target-platform。

---

## A+C 包体与启动优化 / cookie / 整合下载 / 直链播放（2026-12-08 · 第三十一轮）

### 方案 A：ABI 瘦身（230MB → 约 85~95MB）

`android/app/build.gradle.kts` 加 `ndk { abiFilters += listOf("arm64-v8a") }`。
AGP 会同时过滤依赖 AAR 内的 jniLibs，所以 `ffmpeg_kit_flutter_new` full 版
的三套 `.so` 只留一套，无需改插件。`rust_builder/build_android.sh` 与两份
工作流的 Rust targets 同步收敛到 `aarch64-linux-android`，省约 2/3 编译时间。
代价：x86_64 模拟器装不上（真机几乎全为 arm64）。

### 方案 C：法阵前台 + 后台静默加载

`SplashPage` 重写为 1.4s 纯品牌法阵（每次冷启动显示），**不发任何网络请求**；
`_RootState._backgroundLoad()` 在主壳起来后静默拉 `server-config` /
`admin/config` / 公告 / 角色，失败全部静默，用上次缓存兜底。开屏期间
`checkUpdate`、权限申请也在后台并行。冷启动不再等两个网络 RTT。

### cookie 被踢的真因（不是 24h TTL）

`api._checkCode` 旧版对**任意** 401 都置 `sessionExpired`，main.dart 每秒轮询
到就 `api.logout()` 清空 cookie。而开屏里 `/api/admin/config` 对普通用户必然
401，于是每 24 小时开屏一次就被踢一次。现在：

- 开屏不联网（拔掉触发源）
- `_checkCode` 只记录 `lastUnauthorized`，不再判登录态过期
- 移除 main.dart 的 401 轮询登出

登录态只由用户主动退出或本地 cookie 被清空才失效。

### 公告弹窗

直接读服务端 `Config.Announcement`（与网页端同源），内容 hash 变化才弹一次，
弹窗为 Luna 玻璃卡片，非站长不显示「网页设置」入口。

### 直链播放 / 设置分栏

Dock「管理」→「直链播放」：填 m3u8/mp4 直链或选本地视频，直接 `PlayerPage`，
不调用站点任何 `/api/*`。原管理面板整体迁入「我的 → 设置 → 网页设置」，
仅 `isManager` 可见可改；Dock 直链播放对所有角色可见。

### 下载

- 普通下载固定 **1 线程**（设置页移除该开关），整合下载并发数默认 **2**（原滑块位置改绑 `bundleConcurrency`，1~8）
- 播放页下载弹窗选多集后右上角出现「整合下载」勾选；提交后下载页**只显示一个任务**但带**多条子进度条**
- 全部完成自动打包 `剧集名(01-12集).zip` 到手机公共 Download 目录。自写零依赖 ZIP store 写入器（`lib/core/zip_writer.dart`，CRC32 + UTF-8 文件名），MP4 已压缩不再 deflate，进度按已写入字节真实计算
- 下载页任何有速度的状态都显示 `formatSpeed`，压缩阶段显示真实 %

### 转译进度不真实的修复

分母改为**过滤广告后 m3u8 的 `#EXTINF` 累加值**（`DownloadTask.durationMs`），
不再苦等 ffmpeg 日志里的 `Duration:`；命令加 `-progress pipe:1`，
`_parseProgressMs` 兼容 `out_time_ms` / `out_time_us` / `time=` 三种来源。
初始即显示 `正在转译… 0%` 且进度条走确定态，不会再「解析时长半天然后直接成功」。

### 其他

全局下载圆环提到 `MaterialApp.builder` 的 Stack（详情页 / 播放页也显示，
仍只在 `fullscreenActive` 横屏时隐藏）；玻璃按钮字号 13→15、下载页按钮 11→13；
法阵文案统一 `YETVPLUS正在加载中`（品牌在前）；清理无用 import 与轮询 timer。

Kotlin 原版本轮同步「默认 1 线程 + 移除设置项」，其余 Flutter 架构特有功能未动。
沙盒无 Flutter / Android SDK，未实机编译。

---

## 控制栏隐藏时纯长按倍速提示（2026-12-06 · 第三十轮）

### 现象与根因

未锁定、控制栏 4s 自动隐藏后，纯长按 0.25s：视频确实快放了，屏幕上
却没有任何「2.0倍播放」提示。

`speedBanner` 的唯一渲染点在

```dart
if (controls) ... 顶部渐变 Row( ... if (speedBanner.isNotEmpty) Text(...) ... )
```

`controls=false` 时**整层不渲染**，而 `_onLongPressStart()` 的
`setPlaybackSpeed(2.0)` 是独立调用的——所以「有倍速、没提示」。

还叠了第二层：系统 `onLongPress` recognizer 在上一轮已移除（改用
`Listener` 自管），GestureDetector 会把长按松手判成一次普通 `tap` →
`_maybeToggle()` 切控制栏。而 Listener 的 `onPointerUp` 先执行、
把 `speedBanner` 清空，tap 随后才把控制栏切出来 —— 提示依旧看不到。

### 修复

1. **独立提示层**：`if (!controls && speedBanner.isNotEmpty)` 挂在根
   Stack，顶部居中胶囊。控制栏显示时仍用原 Row 里的那份，两处互斥不
   重复；控制栏隐藏时这一层照常显示。
2. **抑制误触 tap**：`_suppressNextTap`（永久 bool）换成带时限的
   `_suppressTapUntil`。窗口**从松手时刻**起 400ms —— 长按可能持续
   数秒，从 250ms 触发时刻起算早就过期了；而 tap 一定在 pointer up
   之后判定，从 up 起算必然覆盖得到。
3. 只在真发生过长按/拖动时抑制（`wasGesture`），普通短按仍正常切控制条；
   时间戳到期自动失效，即使 GestureDetector 最终没发 tap 也不会吃掉
   用户下一次真正的单击。

自检新增第三十轮规则（独立提示层、时间戳抑制、松手开窗口、禁止旧 bool
残留），并同步第二十九轮规则里的字段名。

沙盒无 Flutter / Android SDK，未实机编译；Kotlin 原版本轮未动。

---

## 0.25s 长按精确 seek / 锁按钮跟随显隐 / 全屏 85% 暗化（2026-12-06 · 第二十九轮）

### 一、长按 0.25 秒 + 左右滑动精确调进度

**为什么不能用 `GestureDetector`**：系统 `onLongPress` 与
`onHorizontalDragUpdate` 在同一个手势竞技场互斥 —— long press 胜出后
drag 回调根本不再触发，拿不到连续 dx。改用 `Listener` 自管 raw pointer，
不参与竞技，内层的 `onTap` / `onDoubleTap` 照常工作。

| 阶段 | 行为 |
|---|---|
| 按下 | 启动 250ms 计时；期间移动 >10px 直接取消（普通滑动不误触） |
| 250ms 到 | 进入待命，仍临时切 2.0x + 顶部「2.0倍播放」（保留旧行为） |
| 开始左右滑 | 退出 2.0x、冻结当前播放位置 `_seekBaseMs`，按像素换算秒 |
| 滑动中 | 顶部独立胶囊实时显示 `+12s` / `-8s` 及 `目标时间 / 总时长`；**不 seek** |
| 松手 | 一次性 `seekTo(目标)`，提示**立即清空** |

换算：`secPerPx = max(0.2, 总时长秒 / (屏宽 × 4))`，滑过整屏 ≈ 全片 1/4，
短片保底 0.2s/px，保证「精确」而不是一滑到底。提示层独立于 `controls`，
控制条 4s 自动隐藏后照样可见。`_suppressNextTap` 吃掉拖动结束时
GestureDetector 可能误判的 tap，避免控制条被误切。锁定态全部回调置 null。

### 二、全屏右侧锁按钮跟随隐藏和显示

原来挂在根 Stack 的 `if (fullscreen)` 是**无条件常驻**。现在仍挂根 Stack
（定位基准是整屏，右侧留白位置不变），但包 `AnimatedOpacity` +
`IgnorePointer`：跟 `controls` 一起 180ms 淡入淡出，4s 后不可点。锁定时
`_resetHideTimer` 本就不隐藏 controls，按钮保持可见以便解锁。

### 三、全屏壁纸暗化 85%

`AppBackground` 新增 `dimOverride`：全屏（横屏 `contain` 留边会露出壁纸）
传 `0.85`，**替换**而不是叠加用户设置值，精确 85% 且不会
`1-(1-0.85)(1-0.35)=0.9025` 双层复合。竖屏预览页传 null，仍按设置里的
「暗化程度」实时生效。

自检新增第二十九轮规则（状态机各阶段、Listener、禁止系统长按残留、
松手 seek、纯长按保留 2.0x、锁按钮淡入淡出、dimOverride 替换语义）。

沙盒无 Flutter / Android SDK，未实机编译；Kotlin 原版本轮未动。

---

## 切分类零加载（完全修复）/ 去广告 / 多记录 / 下载全套（2026-12-06 · 第二十八轮）

### 一、「切底部分类回来还是重新加载第 2 页」—— 真根因

上一轮把首页状态分槽放进 `_HomePageState`，方向没错，但**槽本身活不下来**：

```dart
IndexedStack(key: ValueKey(_current), index: _indexOf(_current), ...)
```

`_current` 一变，key 就变 → Flutter 销毁整棵子树 → 所有子页 State 重建 →
HomePage 重新 `initState()` → `_load(reset: true)` → 第 2 页清空重拉。

三层保险，这次是进程级的：

1. **去掉 `IndexedStack` 的 key**：`index` 本身就能切页，State 不再被销毁
2. **状态迁到 `HomeTabsStore`（进程级单例）**：即使 State 因换 key、
   热重载、旋转、内存回收后重建，已加载的第 2 页、滚动位置、补量游标
   全都还在；`bind(baseUrl)` 换站点自动失效，退出登录 `clear()`
3. **恢复后必须用户上手才允许续拉**：`jumpTo` 自身会发
   `ScrollUpdateNotification`，旧逻辑会立刻又拉一页。现在置
   `_needsUserScroll = true`，只有收到 `UserScrollNotification` 或
   `dragDetails != null` 才解除

### 二、去广告（默认开启、无开关）

`lib/core/m3u8_ad_filter.dart` 逐条照搬网页端 `filterAdsFromM3U8`：
删 `#EXT-X-DISCONTINUITY`；`#EXTINF:` 后下一行 URL 命中
`sponsor / /ad/ / /ads/ / advert / advertisement / /adjump / redtraffic`
就连两行一起跳过。

- **下载（重点）**：`_downloadPlaylist` **先过滤再解析 segs**，广告分片
  根本不进队列，`concat.txt` 与最终 MP4 都不含广告，任务里显示跳过数
- **播放**：`prepare()` 抓清单 → 过滤 → 把相对分片 / KEY URI / 子清单
  URL 全部绝对化 → 写本地 m3u8 交给播放器；master playlist 会自己抓
  子清单再过滤，避免播放器回源拿到未过滤清单。失败静默回退原始 URL

### 三、观看记录多影视横滑

`putWatchRecord` 旧版用 **OR** 去重（片名相同或 videoKey 相同就删），
聚合源里 videoKey 常退化成同一前缀，结果只剩一部片。改成 **AND** 精确
去重，最多保留 20 部；「我的」页换成 `PageView.builder` 横向卡片，
带海报 / 集数 / 删除 / 点击续看与「共 N 部 · 左右滑动查看」提示。

### 四、下载

| 项 | 实现 |
|---|---|
| 默认线程 | **2**（双版同步），设置仍可调 1~32 |
| 失败重试 | `_withRetry`：首次 + 自动重试 3 次，退避 400/800/1200ms；取消不重试 |
| 后台下载 | Android 前台服务 `DownloadForegroundService` + `POST_NOTIFICATIONS` 运行时申请；通知常驻显示进度与**实时网速** |
| 实时速度 | 下载页 `formatSpeed` + 通知栏 800ms 节流刷新 |
| 转译 100% 仍转圈 | 旧版 `convertMessage` 非空就恒显示 `CircularProgressIndicator`；现在只有 `converting && <100` 才转，完成态静态绿勾 |
| 转译实时进度条 | 进度条加粗到 6px；`ffmpeg_bridge` 增加日志 `time=` 兜底解析，statistics 回调不触发时进度照样动 |
| 持久化 | `toJson()` 补回 `convertPercent/outputPath/concatPath`，重启后离线播放按钮不再消失 |

自检新增第二十八轮规则（IndexedStack 禁止动态 key、store 结构、
7 个广告关键字、下载侧过滤、重试、前台服务 Manifest/Kotlin/Dart、
默认 2、观看记录 AND 去重 + PageView、转译动画条件、ffmpeg 兜底）。

沙盒无 Flutter / Android / Rust SDK，未实机编译；Kotlin 原版本轮只同步
了「默认 2 线程」，去广告与后台通知为 Flutter 版实现。

---

## 选集不凑数 / 首页栏目切回零加载（2026-12-06 · 第二十七轮）

### 一、只有 1 集却多出 4 个空壳

上一轮为修「最后一排右侧缺一格」，无条件按
`pad = (cols - n % cols) % cols` 补占位。截图里只有 1 集、`cols=5`，
于是补出 **4 个空壳**，看起来像凭空多出 4 集。

现在改成**条件补齐**：

| 集数情形 | 处理 |
|---|---|
| `n <= cols`（只有一排） | `pad = 0`，一个占位都不补 |
| 多排但缺口 `> 2` | `pad = 0`，避免 6 集补 4 个空壳 |
| 多排且缺口 `1~2` | 补 1~2 个，保持「最后一排不留缺口」 |

169 集 / cols=5 → 缺口 1 → 补 1，之前的要求仍成立。占位格材质也从
`0.05 / 0.08` 淡化到 `0.022 / 0.04`，只撑网格、不再像真按钮。

### 二、切分类再回来又要重新加载第 2 页

旧版首页只有**一份** `_items / _page / _loading`：切栏目就
`clear() + loading=true`，哪怕命中 24h 缓存也要异步解码并闪一下转圈；
更关键的是**第 2 页数据从未被保存**（缓存 key 带 `_page`，reset 时
`_page=0`），切回来必须重新拉。

现在每个 `(大栏目, 子栏目)` 一套 `_TabState`（items、page、各种
flags、补量游标、**滚动位置**）。切换流程：

1. 保存当前 `_scroll.offset` 到旧槽位
2. `++_generation` 作废旧栏目未返回的结果（避免写进新槽位）
3. 命中 `initialized && items.isNotEmpty` → **纯内存恢复**：
   不读 SharedPreferences、不 jsonDecode、不显示转圈、不发请求、
   不跳回顶部；两帧兜底 `jumpTo` 恢复原滚动位置
4. 只有首次进入（或上次失败且为空）才 `_load(reset: true)`

另加两处保险：恢复后 600ms 内忽略滚动通知触发的 `_loadMore` /
`_maybeAutoFill`（否则 `jumpTo` 自己就会拉一页，正是「切回来又加载」的
观感来源）；`_supplement` / `_fetchSupplement` 补量链全程带 generation
检查，跨栏目不会把标志写回新槽位。槽位用 LRU 保留最近 12 个，防止长期
切换无限占内存。

底部 Dock 用的是 `IndexedStack`，各页本来就不销毁，这次改动覆盖的是
首页内部的大栏目 / 子栏目切换。

自检新增第二十七轮规则（条件补齐四个条件、占位材质、栏目槽结构、
恢复路径、竞态保护、LRU 上限）。

沙盒无 Flutter SDK，未实机编译；Kotlin 原版本轮未动。

---

## 我的页矮卡片错位真修复 / 法阵文案与转速（2026-12-06 · 第二十六轮）

### 一、第 3 / 4 张卡片的「上方白条 + 下方描边」

上轮只把 `InkWell` / `ListTile` 换成 `GlassCard + Row`，没解决。真正原因是
**卡片高度**：前两张是 110~180px 的大卡片，第 3/4 是单行约 62px 的矮卡片，
却同样走「Luna shader 背板 + 自绘 `RefractionEdge` 描边」双层渲染，且自绘
玻璃的顶部弧光按 `height * 0.46` 铺满上半张卡片 —— 在矮卡片上就凝成一条
独立的浅白横条，与下层描边视觉分离，看起来像折射层整体错位。

**前两张用户明确说可以，一行未动**。本轮：

- 第 3/4 改 `blur: 0` → 单层自绘清透玻璃：**没有**
  `ImageFilter.blur`（不是磨砂），保留 Fresnel 边缘光、两道斜向折射带、
  圆角描边；轮廓与高光永远在同一矩形内，不存在双层错位
- `_GlassHighlightPainter` 顶部弧光由 `height*0.46` 收窄成
  `min(height*0.24, 14px)`，alpha 同步降低；「退出登录」等所有单层
  玻璃按钮一起受益，矮控件不再出现粗白条
- 补 `import 'dart:math' as math;`

### 二、法阵文字统一 + 旋转 1.3×

两个页面（启动连接服务器 / 播放缓冲）共用 `MagicTalismanLoader`：

- 盘面转圈的 16 个卦位字由「光影银幕片源剧集…」换成
  **`YETVPLUS正在为您加载中`** 逐字符（8 字母 + 1 分隔空格 + 7 汉字，
  空格只占位不绘制，保持 16 格对称）
- 紧邻法阵的 `message` 两页统一为同一句；播放页原来的「正在解析地址」
  等阶段文案移到 `subLabel`（网速仍优先显示），信息没丢
- `kSpinSpeed = 1.3`：主循环周期 44s → `44/1.3 ≈ 33.85s`，
  `aRunes = t·2π` 随之提速 1.3×；六芒星的 `44/34` 是相对速率比，
  保持不变。呼吸光晕 / 上升光点 / 流光一律用 `kCycleSec` 换算成
  真实秒数，**只转得更快，其余节奏不变**

自检新增第二十六轮规则（文案常量、卦位字、1.3× 周期换算、两页 message、
顶部高光收窄、矮卡片单层数量、前两张不许动）。

沙盒无 Flutter SDK，未实机编译；Kotlin 原版本轮未动。

---

## 跟手拖动 / 速度水滴 / 进度条下移 / 我的页按钮（2026-12-06 · 第二十五轮）

### 一、Dock 长按拖动

旧版 `_onMove` 里直接 `_selectAt()` 切页，选中层用 `AnimatedPositioned`
以 420ms 缓动**自动吸附到按钮标准位** —— 手指在动、胶囊却在追格子，
完全不跟手。

重写 `dock.dart` 的状态机：

| 阶段 | 行为 |
|---|---|
| 长按 350ms | 进入拖动态，`physics` 切 `NeverScrollableScrollPhysics` 避免手势竞技 |
| 拖动中 | `Positioned(left: _dragX - capsuleW/2 - off)` **直接跟手**，零延迟；不切页、不吸附；图标只做「最近项预高亮」 |
| 速度 | `inst = dx/dt`，EMA 平滑成 `px/ms`，`stretch = |vel|*0.62` 归一到 0~1 |
| 松手 | 算最近分类，`_commit()` 用 `easeOutBack` 弹性吸附到标准位，此时才 `onSelect` 切页 |

### 二、真实水滴形变

新增 `_DropletPainter`（自绘，不引入额外 Layer）：

- `stretch≈0` → 标准椭圆胶囊 `RRect(radius 26)`，和之前观感一致
- 移动时走 4 段三次贝塞尔：**前缘凸出** `nose = cw*(0.02+0.16s)`、
  **后缘拖尾** `tail = cw*(0.02+0.20s)`、**垂直收窄** `hh = h/2*(1-0.20s)`
- `dir<0` 时 `canvas.scale(-1,1)` 水平镜像，左右甩动对称
- 顶部另画一道随速度变亮的流动高光；松手后形变随 `_settle` 衰减回 0
- 胶囊 `Positioned` 左右各留 24px 溢出空间 + `Stack(clipBehavior: none)`，
  水滴不会被裁成方块

### 三、锁定进度条

`bottom` 从 `videoBottomInset` → `max(0, videoBottomInset - 12)`（再贴下 12px），
高度 `8 → 4`，thumb `8 → 5`。蓝色最小宽度仍 3px，保证 `duration` 未就绪时也看得见。

### 四、我的页第 3 / 4 按钮错位

前两张卡片正常，后两张用的是 `InkWell` / `ListTile`（Material 组件）+ 自定义
padding，和前两张 `GlassCard(child: Row)` 结构不一致，Material ink 层让
`LiquidGlassCard` 的折射背板相对边框上移，截图中就是那条浮在内容上方的浅白横条。

**前两张一行未动**；后两张改成完全相同的结构：默认 padding + 纯 `Row` +
`GlassCard.onTap`（走 `_GlassShell` 的 `GestureDetector`），不再压 Material 层。

自检新增第二十五轮规则（跟手公式、禁止拖动中切页、禁止
`AnimatedPositioned`、速度形变、InkWell/ListTile 不得回流、进度条尺寸）。

沙盒无 Flutter SDK，未实机编译；Kotlin 原版本轮未动。

---

## 评分命中缓存（72 小时）（2026-12-06 · 第二十四轮）

首页 `/api/douban`（含 CDN 代理直连与站点回退两条路径）本来就返回
`id + rate`，搜索补分却每次都重新请求豆瓣 subject 详情。本轮把它预热成
本地 `id → rate` 缓存，命中后**完全不发网络请求**。

**存储**（`Prefs`，`SharedPreferences` 单个 `rate_cache` JSON）

```
{ "id:37472452": {"r":"8.6","t":1700000000000}, "t:仙逆": {...} }
```

- `rateCacheTtlMs = 72 * 60 * 60 * 1000`，读取时校验 `t`，过期条目自动清除
- `rateCacheSnapshot()` 一次读出全部有效条目，批量命中不重复解析 JSON
- 写入时清理过期项 + 保留最新 1000 条，防止长期积累膨胀
- 只接受 0~10 之间的真实数字，绝不缓存编造值

**流向**

| 环节 | 行为 |
|---|---|
| 首页榜单（代理 / 站点） | `_warmRateCache()` 按 `id` 预热 |
| `/api/search` 自带 rate | `_warmRateCacheFromSearch()` 按 `douban_id` 预热 |
| `lookupRateById` | 先查缓存，命中即返回；查到后写回 |
| `lookupRate(title)` | 先查 `t:片名` 缓存，命中即返回；查到后写回 |
| `lookupRatesForGroups` | 先读快照批量命中，**只有未命中的组才走网络** |

**设置页**：豆瓣数据源卡片新增「评分缓存 N 条 · 72 小时内命中不发请求」
+「清除」按钮；一键检测完成后也会刷新计数。

角标逻辑完全没动，依旧「没有真实分数就不画角标」。

沙盒无 Flutter SDK，未实机编译；Kotlin 原版本轮未动。

---

## /api/search 实测：改用 douban_id 精确补评分（2026-12-06 · 第二十三轮）

用户把 `ytv.ffurry.cc.cd/api/search?q=仙逆` 的原始 JSON 截图发来了，字段
一眼就能定死：

| 字段 | 实测值 | 结论 |
|---|---|---|
| `douban_id` | `37472452` / `36999840` | **每条都带精确豆瓣条目号** |
| `rate` | `""` | 采集源完全不给评分 |
| `vod_remarks` | `"HD国语"` | 只是清晰度标记，没有分数 |
| `vod_id` / `type_name` / `class` / `episodes` | — | 与评分无关 |

所以上一轮「按片名模糊搜豆瓣」不是最准的路径：**直接用 `douban_id`
查 subject 详情**才是。改动：

- `VideoItem` 新增 `doubanId`；`search()` 用 `_extractDoubanId()` 解析
  `douban_id / doubanId / vod_douban_id / dbid / db_id`（只认 5~12 位数字）
- `SearchGroup.doubanIds` 去重聚合：同名合并组可能来自多个采集源，
  逐个试 id，某个源的 id 失效也不影响
- 新增 `lookupRateById()`：走 `rexxar/api/v2/subject/{id}`，读
  `rating.value`；失败/5s 超时静默回退 `lookupRate(title)` 按片名搜
- 新增 `lookupRatesForGroups()`：最多 12 组并发，**先 id 后标题**；
  搜索页改调它，返回仍是 `title → 真实分数`，角标逻辑不用动
- 抽出 `_rateFromMap()` 复用评分解析；`_extractRate()` 的备注兜底正则
  要求带小数点，`"HD国语"` / `"2026"` / `"第148集"` 都不会误判成分数
- 顺手把 `vod_id` 加进 id 候选，避免 `videoKey` 退化成只有 source

**仍然不编造数字**：id 和标题都查不到就不画角标，不会出现「只有星星
没分数」的空旗。

沙盒无 Flutter SDK，未实机编译；Kotlin 原版本轮未动。

---

## 折射固定屏幕 / 搜索评分 / 蓝色进度条（2026-12-06 · 第二十二轮）

### 一、图一~三 / 图五 / 图六：同一个根因，我上一轮改错了坐标空间

上一轮为修「我的页玻璃偏上」，把 `LunaRefraction` 从全局坐标改成了
**卡片局部 `Rect(0,0,w,h)`**。但 widget 级 `BackdropFilter` 的输入是
**整屏 backdrop 纹理**，shader 的 `fragCoord` 是全局/纹理坐标 —— 传局部
Rect 等于把玻璃 SDF 钉在屏幕左上角一个固定矩形里。

于是：卡片滚动走了玻璃留在原地 → 图六「固定在屏幕层面」；卡片超出那个
固定矩形的部分没有折射 → 图一~三的横向分界线、图五右侧缺一小段。三张
截图其实是同一个 bug 的不同表现。

**改法**：适配层不再自己喂 uniform，直接复用 **Luna 核心
`LiquidGlassCard`**（仓库原版，核心文件一行未改）。它的
`RenderLiquidGlassBackdrop` 在 `paint` 里每帧 `getTransformTo(null)` 把
局部几何变换成全局物理像素，显式新建 `BackdropFilterLayer` 把 uniform
推入 scene；并通过 `_ancestorRepaintsOf` 监听 `ScrollPosition`，滚动
relayout 更新 `paintOffset` → 折射零延迟跟随卡片。`frostStrength=0.008`
仍走 1-tap 清晰折射（Snell / Cauchy / Fresnel 全保留，无磨砂）。
自写的 `LunaRefraction` 类**整体删除**，文件只留 `RefractionEdge` 描边。
`GlassThemeHost` 早已包好 `LunaBackdropStyle`，浅色模式自动切 light tone。

### 二、图四：角标只有星星、没有评分数字

上一轮给搜索结果加了 `badgeAllowEmpty`，采集源没评分时就画「只有星」的
空旗。现在改成**只显示真实数字，绝不编造**：

- `Api._extractRate()` 扩展 `vod_score / douban_score / rating.value /
  dbScore / ...`，并从 `vod_remarks / note / desc` 正则提取 `x.x 分`
- `Api.lookupRate()` 用豆瓣 CDN 代理按片名补一个真实评分；
  `lookupRates()` 最多并发补 12 个，5s 超时、失败静默
- 搜索页拿到结果后异步补全并刷新角标；**补不到就不画空角标**

### 三、图七：还是没有蓝色进度条

前两版分别踩了两个坑：`AnimatedSlide` 的位移是相对 child 自身高度的
倍数（4px 的条只动 9.6px）；`AnimatedPositioned` +
`FractionallySizedBox` 在 Stack 宽松约束下 `widthFactor` 取不到有界宽度，
蓝色已播层宽度变成 0。

重做为独立 `_LockedProgress`：`LayoutBuilder` **手算像素宽度**，蓝色层
给 `max(w*p, 3.0)` 最小可见宽度，再加一颗蓝色 thumb 圆点
（`Alignment(-1 + 2*p, 0)`）——哪怕 `duration` 尚未就绪也能看到蓝色。
进入动画用 `TweenAnimationBuilder` 做 **26px 真实像素**的向下滑入，
位置仍贴在 `videoBottomInset`（contain 后的画面下边缘）。

### 四、自检

三根 0 错误。旧规则里「禁止直接使用 Luna shader 组件」「必须存在
`LunaRefraction`」「必须局部 Rect」「必须 AnimatedPositioned」全部反转，
新增第二十二轮规则：必须 `LiquidGlassCard`、自写折射类不得残留、
`frostStrength: 0.008`、搜索页不得再画空角标、进度条必须有
`_LockedProgress` + 蓝色 thumb + 最小宽度。

沙盒无 Flutter SDK，未实机编译；Kotlin 原版本轮未动。

---

## 删底部模糊 / 海报到底 / 锁定双击与进度条 / 选集填满（2026-12-06 · 第二十一轮）

### 一、只删底部那片模糊，海报纵向铺到手机底部

上一轮加的 `DockTransitionFrost`（Dock 上方 96px 逐带递增模糊）在截图里
把最后一排海报糊成一片，用户明确不要。**整层删除**，连
`gradient_frost.dart` 里的类一起移除、`main.dart` 的 import 与挂载点清掉。

同时 `main.dart` 原来用 `Padding(bottom: 76 + 安全区)` 把 `IndexedStack`
的 viewport 截在 Dock 上沿 —— 这正是「海报只显示到 Dock 上面」的根因。
现在内容 `SafeArea(bottom:false)` 全屏铺满，Dock 悬浮在海报之上；
各页面（home / search / downloads / admin / mine）在列表尾部统一加
`dockBottomInset(context)` 作为滚动余量，滚到底时最后一行仍能完整露出，
静止时海报一直延伸到屏幕底部。

### 二、锁定后双击不暂停，未锁照常

`_PlayerSurface` 的 GestureDetector 之前无条件挂 `onDoubleTap` /
`onLongPress` / `onTap`，锁定后双击仍会暂停。现在三者都在 `locked` 时
置 `null`，锁按钮本身在更上层仍可点击解锁；未锁定时双击暂停/播放、
长按 2.0x、单击切控制条全部保留。

### 三、横屏锁定进度条「看不见」的根因

上一轮用 `AnimatedSlide` 的 `Offset(0, 2.4)`：位移是**相对 child 自身高度**
的倍数，4px 高的条只移动 9.6px，且贴在 `bottom:0` 的屏幕最底 —— 横屏
`BoxFit.contain` 时那里是壁纸留边，不是视频画面，等于没显示。

改法：
- 外层 `LayoutBuilder` 按 `ctrl.value.aspectRatio` 算出 contain 后的
  **画面下边缘 inset**，进度条贴在那里，横屏一定看得见
- `AnimatedSlide` → `AnimatedPositioned`（Stack 官方动画）：
  `bottom` 从 `inset + 20` 平滑下移到 `inset`，即从上往下滑到底部吸附
- 高度 4 → 6px，衬底黑 0.58、轨道白 0.30、缓存浅白 0.72、已播主题色，
  四层对比拉满

### 四、选集右侧留一小段空白

`Wrap` 按估算的 `itemW` 摆放，卡片内边距/边框吃掉几像素，最后一列右侧
总差一小截。改用 `GridView.builder` + `SliverGridDelegateWithFixedCrossAxisCount`：
delegate 把 cross axis **精确等分**给每格，右侧零空隙；`shrinkWrap +
NeverScrollableScrollPhysics` 保证嵌在详情页滚动视图里不冲突，
共享玻璃背板 + `RepaintBoundary` 仍在，169 集还是只有 1 个 backdrop layer。

### 五、自检

三根 0 错误。第二十轮里要求 `DockTransitionFrost` 存在的两条规则反转为
「出现即报错」；新增第二十一轮规则：main 不得再截内容 viewport、5 个页面
必须有 `dockBottomInset`、锁定后 `onDoubleTap` 必须为 null、进度条必须
`AnimatedPositioned` + `videoBottomInset`、选集必须 GridView delegate。

沙盒无 Flutter SDK，未实机编译；Kotlin 原版本轮未动。

---

## 我的页玻璃偏上 / Dock 背后过渡 / 勋章归位 / 锁定进度条（2026-12-06 · 第二十轮）

### 一、我的页液态玻璃「偏上」的根因

`luna_refraction.dart` 旧实现用 `RenderBox.localToGlobal` 取**全局屏幕坐标**
塞进 shader 的 `uBarRectPx`。但 widget 级 `BackdropFilter` 的 shader 是按
「被过滤区域自身」求值的，传全局坐标会让玻璃 SDF 整体偏移；卡片越靠下
偏得越多，浅色模式尤其明显。而且 `IndexedStack` 切页不会触发依赖变化，
非当前页卡片可能一直停留在首次布局测到的坐标。

**改法**：只量卡片自身尺寸，uniform 全部用局部 `Rect(0,0,w,h)`。玻璃形状
永远严格贴合卡片，与页面位置、滚动、切页都无关；顺带删掉
`ScrollPosition` 监听和逐帧坐标同步，复杂度反而更低。不可见页测不到尺寸
时限次重试（12 次），退化为无 filter，但 `RefractionEdge` 自绘描边仍在
正确位置，不会白屏也不会偏上。

### 二、Dock：模糊移到背后、选中层去掉硬编码按钮

- 选中叠层原来嵌了一个 `GlassSurface`（自带折射 + 圆形观感），加上坐标
  偏移，看起来像「硬编码的按钮」。现在改成**纯椭圆胶囊**（品牌色淡填充 +
  描边），图标统一由内容层绘制。
- 「由上而下递增模糊」不再糊在 Dock **里部**：新增
  `DockTransitionFrost`，挂在 `main.dart` 的 Stack 里、位于内容之上 Dock
  之下，覆盖 Dock 上方 96px。影视网格向下滚动时逐带模糊并淡出，原本一条
  硬直线切断的过渡变柔和。Dock 内部只保留一层很轻的均匀模糊 + 描边。

### 三、其余

| 项 | 处理 |
|---|---|
| 首页蓝色「复制诊断信息」 | 整段删除，连 `_copyDiag` / `_diag` / `_lastResult` / `services.dart` 导入一起清掉。数据源自检仍在**设置页**，面向用户的界面不再出现开发文字 |
| 搜索结果评分角标 | `SearchGroup.rate` 聚合所有源；解析扩展 `vod_score/score/douban_score/rating/...`；站点确实没给分时角标**只画星不编造数字**（`badgeAllowEmpty`） |
| 勋章圆牌偏下 | 旧 `cy = height - 17`（容器 56 ⇒ 39），按 CSS 改为 `cy = 20 - 9 + 17 = 28`、容器 48，圆牌与双燕尾垂带重新咬合 |
| 横屏锁图标 | 从顶部居中移到**屏幕右侧**（视频右侧留白区域），垂直居中常驻 |
| 锁定进度条 | 之前 2px 纯透明在亮画面上几乎看不见。改成 `AnimatedSlide` 从上方**向下平移吸附到底部**（360ms easeOutBack）+ 淡入；4px + 深色衬底，三层：轨道白22% / 已缓存浅白62% / 已播放主题色 |

### 四、自检

三根 0 错误。新增第二十轮规则：折射层必须局部 Rect 且无 `localToGlobal(`、
`DockTransitionFrost` 必须挂在 main 且 dock 内不得残留 `GradientFrost(`、
选中层不得有 `GlassSurface(`、勋章 `cy`、搜索 `badgeAllowEmpty`、
`AnimatedSlide` 与锁按钮右移、首页不得再出现调试文字。旧的四组规则
（要求首页有诊断文字、要求 Dock 用 GlassSurface）同步改写，避免误报。

沙盒无 Flutter SDK，未实机编译；Kotlin 原版本轮未动。

---

## 两条 fromIndex 编译错误修复 / 撤回 CI 诊断可视化（2026-12-05 · 第十九轮）

### 一、真正的 error（用户补截了日志开头）

```
error - ui/home.dart:542:68 - The method 'fromIndex' isn't defined
       for the type 'RateBadgeStyle'. - undefined_method
error - ui/search.dart:214:70 - The method 'fromIndex' isn't defined
       for the type 'RateBadgeStyle'. - undefined_method
```

**根因**：`fromIndex` 我写在了 `RateBadge`（StatelessWidget）类里，
调用却写成 **`RateBadgeStyle.fromIndex(...)`**（enum 上的静态方法）。
Dart 里静态成员不跨类型继承，enum 上当然找不到 → 两条 `undefined_method`
→ `dart analyze` 退出码 3。

**修法**：改成顶层函数 `rateBadgeStyleFromIndex(int i)`，两个调用点都用它，
不依赖任何「enum 增强 / 静态扩展」的语言版本语义。同时把
`RateBadge.fromIndex` 删掉，避免以后再写错类名。

### 二、按用户要求撤回上一轮的 CI 改动

用户确认「是我没截好」，不需要额外诊断可视化。两份 Flutter 工作流的
`Dart 静态分析` 步骤恢复成原来的简洁版：

```bash
set -o pipefail
dart analyze lib/ --no-fatal-warnings 2>&1 | tee /tmp/dart-analyze.log
```

「输出编译错误明细（失败时）」也恢复原 grep，去掉新增的小写 error 模式
和 `head -40`。自检里的第十九轮规则同步替换成 **fromIndex 防回归**：
禁止 `RateBadgeStyle.fromIndex`、要求顶层函数存在且两处调用都用它。

### 三、自检

三根 0 错误、括号 / YAML / 43 个 run 块 / 相对 import / Luna shader 一致性
全过。沙盒无 Flutter SDK，未实机编译；Kotlin 原版本轮未动。

---

## 退出码 3 修复 / 符阵加载动效与海报角标复刻（2026-12-05 · 第十八轮）

### 一、CI「退出代码 3」只有 1 个 error

日志里密密麻麻，但 `dart analyze lib/ --no-fatal-warnings` 只把 **error**
当致命（warnings / infos 不阻断）。真正的一行是：

```
error - ui/glass/glass_widgets.dart:309:24 -
  The argument type 'Widget?' can't be assigned to the parameter type 'Widget'
  - argument_type_not_assignable
```

`AnimatedBuilder.builder` 的第二参数静态类型是 `Widget?`，即使构造时
传了 `child: inner` 也不会提升为非空；而 `RefractionEdge.child` 要求
`Widget`。已在 builder 内加
`final Widget content = cached ?? const SizedBox.shrink();` 并把两处
`child:` 改用 `content`。

日志其余 30+ 行全是 info：`onHttpClientCreate` deprecated、
`curly_braces_in_flow_control_structures`、`material.dart` deprecated、
`unnecessary_string_interpolations`、Luna 源码自带的 deprecated 提示。
它们不影响 analyze（没带 `--fatal-infos`），也不影响 `flutter build apk`，
为保持「Luna 源码原样」没去动。

### 二、用户想要的动效在哪：确实在仓库里

从 `yegaoteng/MoonTVPlus` 拿到三份源码（GitHub raw 大文件超时，CSS 走
jsDelivr CDN 取到）：

| 文件 | 提供什么 |
|---|---|
| `src/components/LoadingStyle.tsx` | 符阵 DOM：16 卦位字「光影银幕片源剧集播放流媒综艺动漫」、六芒星 SVG、14 颗确定性哈希光点、换阶段 `key={idx}` 闪环/图标 pop、`LoadingErrorStyle` 坏死阵 |
| `src/app/globals.css` | `.mtv-tal-*` 全部几何/动画参数、`.mtv-rate-*` 色板与 clip-path |
| `src/components/VideoCard.tsx` | `rateBadgeStyle` = flag / medal / default、`rateTier`（>=8 暖金 / >=6.5 主题色 / 其余冷灰）、季度徽章 S1 |

**实现方式：按参数用 Dart 重写，未复制任何 TS/CSS 源码文本**（避免许可证
与渲染栈不兼容）。两个新文件：

- `lib/ui/magic_loading.dart`：`MagicTalismanLoader` + `_TalismanPainter`
- `lib/ui/rate_badge.dart`：`RateBadge` + 三款 painter + 源数/来源名/季数徽标

### 三、符阵参数对照（CSS `--mtv-tal-s: 300px` 基准）

| 元素 | 原 CSS | Dart 复刻 |
|---|---|---|
| 细密刻度环 | 0.7deg / 15deg，环带 62%~70% | 24 条短线，44s 自转 |
| 粗刻度环 | 7deg / 18deg，环带 79%~86% | 20 段弧，反向 0.7× 自转 |
| 细线圆 | inset 25/150，opacity .5 | 同 |
| 六芒星 | inset 23/150，34s 自转，stroke 1.4 | 两个正三角形，角速度 ×44/34 |
| 卦位字 | 16 字，44s 自转，字号 12/150*s | 逐字 canvas.rotate，点亮数随阶段 |
| 光点 | 14 颗，bottom 16%，2.6~5s 上升 | 确定性 sin 哈希，同相位公式 |
| 呼吸光晕 | 3s，scale .94↔1.06 | 同一 44s 控制器换算 |
| 闪环 / 图标 | 0.7s / 0.55s 弹性 pop | `stepElapsed` 驱动 |
| 阵心 | 40/150*s，白色 + 辉光 | C 形旋转弧 / 播放三角 / 警告 |
| 播放器蒙层 | `--mtv-tal-s: 116px` | `size: 116` |
| 失败态 | 深紫 #8B5CF6 + 余烬绿 #84CC16，全停 | `dead: true` |

### 四、接入点

- **播放器缓冲层**：`player.dart` 圆形转圈 → 116px 符阵，保留步骤文案与
  实时网速（`subLabel`）
- **启动加载页**：`splash.dart` 108px 圆形图标 → 190px 符阵；两步
  「正在连接服务器 → 加载注册配置」对应卦位逐格点亮；连不上时切坏死阵
  （深紫 + 警告图标 + 停动画），进度条/重试/跳过按钮不变
- **首页海报**：`badge` 从黑色文字胶囊换成评分锦旗/勋章/圆点
- **搜索结果**：右上评分角标 + 左上「N源」源数徽标
- **设置页**：新增「海报角标」卡片，三款可切换（存 Prefs，对应网页端
  `RATE_BADGE_STYLE`）
- `PosterImage` 另支持 `sourceName`（右下来源名）、`season`（左上 S2）

**右下角那个金色皇冠不是网页 UI** —— 三张浏览器截图里它固定在屏幕
右下角同一位置，是截图水印/贴纸，不在 `VideoCard` 里，所以没搬。想做成
App 内的角标说一声，加一个组件即可。

### 五、自检

三根 0 错误。新增规则：`glass_widgets.dart` 必须含 `cached ??` 兜底且
不得再出现 `child: cached,`；符阵/角标组件关键符号、播放器与启动页接入、
设置页开关、Prefs/AppState 字段全部纳入回归。

沙盒无 Flutter SDK，未实机编译；本次仅静态修正 analyze 的 1 个 error。
Kotlin 原版（Compose）本轮未动 —— 符阵是 Impeller/CustomPainter 实现，
两版渲染栈不同，如需原生版同款可另做一版 Canvas 绘制。

---

## 服务端分页最终实测 / 免抓包自检（2026-12-05 · 第十七轮）

### 一、用户实测结论：服务端忽略**全部**分页参数

```
/api/douban?type=movie&tag=热门&page_start=25&page_limit=25
```
返回的仍是 `36847425 / 37168181 / 37296243 …` 那一批，与 `start=24`、
`page=2`、不带参数**完全一致**。至此四组参数（start / page /
page_start / page_limit）全部实测无效 —— 不是参数名猜错，是
`/api/douban` 路由压根没把分页透传上游，或者直接回了一份缓存快照。

**结论：别再在这个接口上试参数了**，App 侧该做的已经做完，剩下只能
改服务端或换数据源。

### 二、"只抓到上一版的链接、没有新的" 怎么理解

你之前抓到的那两条 **就是两页**：

```
start=0  → 第 1 页
start=25 → 第 2 页
```

`start` 从 0 变 25 就是翻页动作，不需要出现"第三条新链接"。
网页端继续滚却没再发请求，常见三个原因（都属正常）：

1. 客户端有内存 TTL 缓存（MoonTVPlus `douban.client.ts` 榜单缓存
   30 分钟 + 合并相同并发请求），滚回已取过的页不会重复请求
2. 只滚了两屏，还没到触发下一次 `start=50` 的阈值
3. DevTools 的 Preserve log / Fetch 过滤没开，XHR 被刷掉了

所以「没有新链接」不等于「网页端也不分页」——两条不同 start 的 URL
已经是分页生效的直接证据。

### 三、我这边的验证受限（如实说明）

沙盒尝试直连 4 个域名（`.net` / `.com` / `m.douban.com` 官方 /
`movie.douban.cmliussss.net`），**全部返回同一个 JSON**：

```json
{"title":"Request denied","status":403,
 "detail":"No policy rule matched the request",
 "reason":"policy_default_denied"}
```

连豆瓣官方域名都是同样格式 ⇒ 这是**沙盒出口的统一策略拦截**，不是
源站/CDN 拒绝，也不能推断你手机网络下代理不可达。所以我无法替你
确认代理可用性，改为让 App 自己把结果吐出来。

### 四、新增「一键检测数据源」——不用再抓包

设置 → **豆瓣数据源** → 「一键检测数据源（不用抓包）」：

- 逐个测 4 个候选（腾讯 CDN / 阿里 CDN / 豆瓣源站 / 你自定义的代理），
  每个分别请求 `start=0` 和 `start=25`
- 再加一组**站点 /api/douban 对照**（`page_start=0` vs `25`），用来
  再次确认服务端行为
- 每条显示：HTTP 码、返回条数、**首条 id**、耗时
- 自动判定：
  - ✅ 分页生效（两次都 200、都有数据、首条 id 不同）
  - ⚠️ 可达但两页相同（服务端忽略 start）
  - ❌ 不可达（403 / 超时 / 解析失败）
- 「复制结果」直接粘贴发我；「套用 xxx」把分页生效的代理一键写入

**请装新包后做这一件事**：设置 → 豆瓣数据源 → 一键检测 → 复制结果发我。
这就替代了抓包，我能据此把代理地址、category/type 映射写死。

### 五、代理全不可达时也不会白屏

`Api.douban()` 直连返回空/异常会自动回退站点 `/api/douban`；此时
`_pagingUnsupported` 置位，上拉改走**跨全部大栏目的补量池**（本轮从
"仅当前栏目其余 tag"扩展到所有大栏目的几十个子标签），每次拉一个
不同榜单合并去重。不是假分页，都是真实的另一批影视；池轮完才显示
「已加载全部」。

诊断信息（首页底部「复制诊断信息」）本轮补上：
「服务端分页: 不支持（四组参数均返回同一页，已实测）」、
「数据源: 直连豆瓣 CDN 代理 / 站点 /api/douban」、
「补量: 已尝试 N 个来源 / 池 N 项」。

### 六、如果只想改服务端

`/api/douban` 的 handler 里读取 `page_start`（或 `start`）并透传上游；
若上游结果整体缓存，至少对缓存数组做
`slice(pageStart, pageStart + pageSize)` 再返回。当前实现直接回整份
快照，任何参数都不起作用。

### 七、自检

三根 0 错误。新增规则：`probeDouban` / `DoubanProbe` /
设置页「一键检测数据源」/ 站点对照组 / `_poolItems` / `_SourceItem`
必须存在。

沙盒无 Flutter SDK，未实机编译；Kotlin 原版本轮未动。

---

## 网页端抓包结论 / 豆瓣直连代理 / Cloudflare 部署报错（2026-12-05 · 第十六轮）

### 一、先拍板：用代理，别改 `/api/douban` 的参数

用户抓到网页端两条真实请求：

```
https://m.douban.cmliussss.net/rexxar/api/v2/subject/recent_hot/movie
  ?start=0&limit=25&category=%E7%83%AD%E9%97%A8&type=%E5%85%A8%E9%83%A8
https://m.douban.cmliussss.net/rexxar/api/v2/subject/recent_hot/movie
  ?start=25&limit=25&category=%E7%83%AD%E9%97%A8&type=%E5%85%A8%E9%83%A8
```

**这说明网页端根本没走 `/api/douban`。** MoonTVPlus 有环境变量
`NEXT_PUBLIC_DOUBAN_PROXY_TYPE`（`direct` / `cors-proxy-zwei` /
`cmliussss-cdn-tencent` / `cmliussss-cdn-ali` / `custom`）。设为
`cmliussss-cdn-*` 时，`douban.client.ts` 的 `shouldUseDoubanClient()`
返回 true，浏览器**直连豆瓣 CDN 代理**，URL 自带 `start` + `limit`，
分页天然生效；只有没配代理时才走服务端 `/api/douban/categories`。

所以「首页只有第一版」是服务端路由丢参数，**改 App 请求 `/api/douban`
的 `start`/`page` 没用**。用户的直觉「用代理的好」是对的。

### 二、还有一个更省事的可能：参数名不对

MoonTV 原版 `src/app/api/douban/route.ts` 构造上游 URL 用的是：

```
https://movie.douban.com/j/search_subjects
  ?type={type}&tag={tag}&sort=recommend&page_limit={pageSize}&page_start={pageStart}
```

服务端很可能只读 **`page_start` / `page_limit`**。用户实测的
`start=24` 与 `page=2` 都无效，未必是「完全忽略分页」，也可能只是
**参数名压根对不上**。请优先验证这一条：

```
{服务器}/api/douban?type=movie&tag=热门&page_start=25&page_limit=25
```
对比 `page_start=0`。若两次不同 → 服务端本来就能分页，只需改参数名，
连第三方代理都不用。

App 回退路径已同时带上 `start` / `page_start` / `page` /
`page_size` / `page_limit` / `limit` 六组参数，命中哪组由服务端决定。

### 三、App 已改为默认直连豆瓣 CDN 代理

`Api.douban()` 现在：

1. 默认请求 `https://m.douban.cmliussss.net/rexxar/api/v2/subject/`
   `recent_hot/{movie|tv}?start=N&limit=N&category=…&type=…`
   - 头带 `Referer: https://m.douban.com/` + 移动端 UA（rexxar 要求）
   - 响应 `{total, items:[{id,title,card_subtitle,pic:{normal,large},rating:{value}}]}`
     → 转成 App 的 `DoubanItem`（`rate` 取 `rating.value`，`year` 从
     `card_subtitle` 正则取 4 位年份）
2. 返回空 / 异常 → **自动回退站点 `/api/douban`**，不会白屏
3. 设置页「豆瓣数据源」可关闭直连、也可换代理地址
4. `_pageSize` 24 → **25**，与抓包的 `limit=25` 对齐，start 步进一致

中文子栏目映射（不确定项上游返回空会自动回退，不会塞错榜单）：

| App 子栏目 | category | type |
|---|---|---|
| 热门 / 最新 / 豆瓣高分 / 冷门佳片 | 同名 | 全部 |
| 经典 / 高分 | 豆瓣高分 | 全部 |
| 华语 / 欧美 / 韩国 / 日本 | 热门 | 同名 |
| 综艺 / 脱口秀 | show | show / show_domestic |
| 美剧 / 英剧 / 日剧 / 韩剧 / 动画 / 纪录片 | tv | tv_american / tv_english / tv_japanese / tv_korean / tv_animation / tv_documentary |

### 四、请帮忙抓这 5 条信息（发我即可把映射表写死）

1. **最关键**：`/api/douban?type=movie&tag=热门&page_start=0&page_limit=25`
   与 `page_start=25` 的返回是否不同（判断参数名问题）
2. 网页端切到「电视剧」大栏目时 Network 里的完整 rexxar URL
3. 切到「动漫」「综艺」「纪录片」大栏目时的完整 URL
4. 切到「最新」「豆瓣高分」子栏目时的完整 URL（确认 category 值）
5. 站点环境变量 `NEXT_PUBLIC_DOUBAN_PROXY_TYPE` 的值

### 五、Cloudflare 部署报错（截图）

日志末段：

```
19:13:11.261 Success: Build command completed
19:13:11.801 Executing user deploy command: npx wrangler deploy
19:13:16.952 sh: 1: wrangler: not found
19:13:16.981 Failed: error occurred while running deploy command
```

**构建本身是成功的**，挂在 deploy 阶段，两个原因叠加：

1. `wrangler` 没装进项目依赖。Cloudflare 官方要求把 Wrangler 装到
   项目本地（`npm i -D wrangler@latest`），`npx` 在 CI 容器里临时拉取
   常因缓存/网络失败，就报 `sh: 1: wrangler: not found`。
2. 更根本：日志里出现 `deploy command` 字段 ⇒ 这是 **Workers 项目**
   （新版「Import a repository」默认建 Workers，不是 Pages）。而构建输出
   是标准 `next build`（First Load JS、Middleware、`(Dynamic)
   server-rendered on demand`），**不是 Worker bundle**。就算装上
   wrangler，`wrangler deploy` 也会因为找不到 `main` 入口继续失败。

**只装 wrangler 只能过第一关**，必须二选一：

**方案 A：改用 Pages（推荐，MoonTVPlus 最省事）**
- 删掉当前 Workers 项目，新建 **Pages** 项目连同一仓库
  （Pages 没有 deploy command 字段，Cloudflare 自己上传产物）
- Build command：`npx @cloudflare/next-on-pages@1`
- Build output directory：`.vercel/output/static`
- 环境变量 `NODE_VERSION=20`；兼容性标志加 `nodejs_compat`
- `wrangler.toml`（可选）：
  ```toml
  name = "moontv-plus"
  compatibility_date = "2025-07-01"
  pages_build_output_dir = ".vercel/output/static"
  ```
- **不要填 deploy command**

**方案 B：保持 Workers + OpenNext**
```bash
npm i -D @opennextjs/cloudflare wrangler@latest
```
```toml
name = "moontv-plus"
main = ".open-next/worker.js"
compatibility_date = "2025-07-01"
compatibility_flags = ["nodejs_compat"]
[assets]
directory = ".open-next/assets"
binding = "ASSETS"
```
- Build command：`npx opennextjs-cloudflare`
- Deploy command：`npx wrangler deploy`
- 提交 `package.json` + `package-lock.json`，确保 wrangler 被安装

**不要**把 `npx wrangler pages deploy` 写进 Workers 项目的 deploy command
（会对 `/pages/projects/...` 报 code 10000 认证错误）。

另：`postbuild` 里那句 `echo 'Build completed - sitemap generation disabled'`
是绕开 sitemap 生成的，与本次失败无关，可保留。

### 六、自检

三根 0 错误。新增规则：直连代理默认开启、`_doubanViaProxy` /
`_proxyParams` / `Referer` / `items` 解析 / 自动回退 / 设置页开关 /
`page_start`+`page_limit` 兼容参数必须存在。

沙盒无 Flutter SDK，未实机编译。Kotlin 原版本轮未动。

---

## 分页实测结论与兜底（2026-12-05 · 第十五轮补）

### 用户实测

浏览器直接请求 `/api/douban`，分别改 `start=24` 与 `page=2`，**两次返回
完全相同的约 20 条**（`36847425` / `37168181` / `37296243` … `37446297`）。
响应为：

```json
{"code":200,"message":"获取成功","list":[...]}
```

`code: 200` 是站点自己的成功码，**不是 HTTP 错误码**，App 的解析逻辑
（`code != 0 && message 含失败字样` 才返回空）能正常读出 `list`，所以
「首页只有第一版」**不是 App 解析或分页代码的 bug**。

**根因**：服务端 `/api/douban` 没有把 `start` / `page` 透传给上游，或者把
结果缓存成了一份写死的榜单快照。App 无论怎么翻页都拿到同一批，去重后
`added.isEmpty`，旧逻辑累计 3 次就判「已加载全部」。

### App 侧能做的兜底（本轮已实现）

不依赖改服务端，让「加载更多」仍能出内容：

1. **首屏自动试探 `page_size=100`**：不少代理认 `page_size` 但不认分页，
   一次请求就能把 20 条变成几十上百条。进首页即异步执行，不阻塞首屏渲染。
2. **自动判定忽略全部参数**：若 `page_size=100` 也只回同一批 ⇒ 判定
   `_pagingUnsupported = true`，省掉之后必然重复的翻页请求（CF 链路慢，
   少一个请求很值）。
3. **分类轮转补量**：上拉时不再傻翻页，依次请求同栏目其余 tag 的
   `start=0`（不同 tag 返回不同片单），合并去重后追加。全部轮完才显示
   「已加载全部（该接口不支持分页，已合并 N 个分类）」。
4. **诊断信息升级**：新增「服务端分页: 不支持（start/page 均返回同一
   页，已实测）」「补量: 已尝试 N 个来源 / page_size=100 已试」。
5. **状态条文案**：`服务端不支持分页 · 上拉继续补充其他分类` /
   `正在从其他分类补充影视…`，不再误报「已加载全部」。

### 用户还能帮忙验证的 4 个 URL

依次打开并对比返回条数/首条 id：

| URL 后缀 | 想验证什么 |
|---|---|
| `?type=movie&tag=热门` | 不带任何分页参数的基线 |
| `?type=movie&tag=热门&page_size=100` | `page_size` 是否生效（生效则 App 首屏自动拿全量） |
| `?type=movie&tag=热门&start=24&page=2&_t=1733400000` | 加时间戳破 CDN 缓存，排除「缓存了第一页」 |
| `?type=movie&tag=最新` | `tag` 是否生效（生效则分类补量能持续出新内容） |

判读：

- `page_size=100` 返回更多 → App 首屏自动命中，无需改服务端
- `tag=最新` 返回不同 → 分类补量有效，上拉能一直出内容
- **四个全一样** → 服务端写死快照，App 侧已到极限，只能改服务端

### 服务端修法（站点是自己的话）

在 `/api/douban` 的处理里读取 `start`（或 `page`）并透传给上游豆瓣榜单
接口的偏移参数；若上游结果已整体缓存，至少按 `start` 对缓存数组做
`skip(start).take(page_size)` 再返回，而不是无视参数直接回整份快照。
具体参数名以所用代理端代码为准。

### 自检

三根 0 错误。新增规则：`_pagingUnsupported` / `_supplement()` /
`_fetchSupplement` / `page_size=100` / `_supplementCursor` /
诊断含「服务端分页:」必须存在，且 `page_size` 试探必须与忽略判定联动。

---

## 恢复 Luna 真折射 + 本轮 7 项实机反馈（2026-12-05 · 第十五轮）

### 先纠正方向：不是「废弃 Luna」，是「不照抄其渲染层」

第十三轮为了避免 UI 错乱，把 shader 全换成 `ImageFilter.blur` —— 稳定但
只是**磨砂**，没有折射。用户明确要的是「和 Luna 一样的折射、有液态玻璃
效果就行」，不是废弃。

本轮做法：

| 层 | 方案 |
|---|---|
| shader | **保留 Luna 原版 `liquid_glass.frag`**（MD5 与仓库一致）：Snell 折射、Cauchy 色散、Fresnel 边缘光、凸透镜放大 |
| filter | `ui.ImageFilter.shader(program.fragmentShader())`，44 个 uniform 布局与 Luna `_resolveShaderFilter` 完全一致 |
| 承载 | **官方 `BackdropFilter` widget**（不是手动 pushLayer），Layer 生命周期交给 engine → 不错位、不裁切、不黑块 |
| 坐标 | `RenderBox.localToGlobal` 的全局屏幕物理像素 + 监听 `ScrollPosition` 逐帧同步 → 滚动时折射跟着走 |
| 磨砂 | `frost = 0.008`（shader 在 `<=0.01` 走 1-tap 清晰采样）；`glassTintAlpha` 压到 0.10，去掉发灰塑料感 |
| Luna 核心 | `lib/luna/liquid_glass_surface.dart` **恢复仓库原版，一行不改**（弹簧物理/配色/开关继续复用） |

`LunaRefraction` 复用同一个 FragmentShader 实例、亚像素抖动不重建 filter、
`ValueListenableBuilder` 缓存 child，滚动时只重建 filter 层，不重排内容。
shader 不支持/加载失败时降级为 0.6 sigma 的透明极轻模糊 + 自绘边缘光，
不会白屏也不会退回磨砂板。

### 其余 6 项

| 问题 | 根因 / 修复 |
|---|---|
| 搜索按钮占满搜索框 | `InputDecorator` 给 suffixIcon 松弛约束，未定宽的 `GlassIconButton` 被撑满。锁死 40×40，search.dart 再包一层固定尺寸 |
| 首页加载更多失败 | ① 代理可能只认 `page` 不认 `start` → `api.douban` 同时传两套；② 分页失败后 `_page` 没回退、`_error` 永久阻塞 → 回退页码 + 显式「重试」；③ 服务端一直回第 1 页 → 连续 3 个重复页给明确提示而非静默停；④ 底部加「复制诊断信息」 |
| Dock 背后是黑的 | `bottomNavigationBar` 是 Scaffold 独立区域，`AppBackground` 覆盖不到。Dock 移到 body Stack 的 `Positioned(bottom:0)`，内容留 76dp 底距 |
| Dock 渐变模糊 | 新增 `GradientFrost`：8 条**互不重叠**的水平带，各自独立 `BackdropFilter`，sigma 0.35→18 递增；叠极轻暗化（深色 0.10 / 浅色 0.045），不是黑底 |
| 观看记录记录失败 | **`putWatchRecord` 全项目从未被调用**（播放器只写了进度）。进播放页/切集时写入；`Prefs.watchRecordsVersion` + `ValueListenableBuilder` 让「我的」页立即刷新 |
| 全屏锁按钮不见 | 锁按钮原本放在 `if (controls) AnimatedOpacity` 里，控件自动收起就没了。移到根 `Stack` 常驻（48×48），锁定态 2px 进度条同样常驻 |
| 倍速按钮难按 | 原点击区约 30×24。改固定 56×44 + `HitTestBehavior.opaque`，菜单项 padding 18×7 → 22×11 |

### 加载更多：你可以这样帮上忙

App 底部已加「复制诊断信息」，点一下粘贴发来即可，内容含：服务器、
`type/tag`、`page/page_size/start/page参数`、已加载条数、最近一次是
「返回 N 条 / 新增 M 条」还是异常、连续重复页数、时间。

若想更进一步，用浏览器直接开一次：
```
{服务器}/api/douban?type=movie&tag=热门&page_size=24&start=24&page=2
```
把返回内容前几百字发我，并对比 `start=0` 那次是否相同。这能一步判定：

- 两次完全一样 → 服务端/代理忽略分页参数或缓存了结果，App 侧无法修，
  需要改服务端分页或换代理
- 第 2 页返回空 → 该 tag 确实只有一页，属正常
- 直接 500/超时 → Cloudflare 链路问题，与分页逻辑无关

另外告知站点是 MoonTV / LibreTV 的哪个版本，我可以直接按它的分页约定
（`page` / `start` / `pg`）写死，不用再双参数试探。

### 自检

三根 0 错误。新增规则：必须有 `luna_refraction.dart`（shader filter、
44 uniform、ScrollPosition 同步、frost 0.008）、适配层禁止 `ImageFilter.blur`、
禁止再改 Luna 核心坐标、Dock 禁止回 `bottomNavigationBar`、搜索按钮必须
40×40、播放器必须调 `putWatchRecord`、锁按钮常驻、倍速 56×44、
首页必须有诊断/重试、`api.dart` 必须传 `page`。

沙盒无 Flutter SDK，未实机编译；`ImageFilter.shader` /
`isShaderFilterSupported` / `FragmentShader.setFloat` / `dispose` 均按
Flutter 3.50 官方文档与 Luna 自身用法逐项核对。

---

## CI 修复：ScrollBehavior 覆写签名（2026-12-05 · 第十四轮）

### 报错

```
error • main.dart:39:10 - '_NoOverscrollBehavior.buildOverscrollIndicator'
('Widget Function(BuildContext, Widget, AxisDirection)') isn't a valid
override of 'ScrollBehavior.buildOverscrollIndicator'
('Widget Function(BuildContext, Widget, ScrollableDetails)'). - invalid_override
```

`dart analyze lib/ --no-fatal-warnings` 只报这 **1 个 error**，其余 138 条
全是 info/warning（Flutter 3.50 的 `material.dart` 弃用提示、`withOpacity`
等），不致命。日志里那一长串不是几十个错误。

### 根因

第十二轮为修「滑到顶/底短暂变黑」加的 `_NoOverscrollBehavior`，覆写
`buildOverscrollIndicator` 时用了**旧版签名** `AxisDirection axisDirection`。
Flutter **3.50.x** 把第三个参数改成了 `ScrollableDetails details`（SDK 源码
`scroll_configuration.dart:178` 可查）。`invalid_override` 是编译期错误，
analyze 直接退出，后面的 `flutter build apk` 步骤全部跳过。

### 修复

```dart
@override
Widget buildOverscrollIndicator(
        BuildContext context, Widget child, ScrollableDetails details) =>
    child;
```

- 不再 import `package:flutter/widgets.dart`：3.50.2 的 `material.dart`
  第 204 行已 `export 'widgets.dart'`，多导一次只会产生 `unused_import`。
- `getScrollPhysics` 仍是 `const ClampingScrollPhysics()`，未改动。
- 自检新增硬性规则：签名必须含 `ScrollableDetails details`、禁止回流
  `AxisDirection axisDirection`、禁止多余的 `widgets.dart` 导入。

三根自检 0 错误。沙盒无 Flutter SDK，未实机编译；签名已按 3.50.2 SDK
源码与官方文档逐项核对。

---

## 稳定适配层（2026-12-05 · 第十三轮）

### 界面完全乱掉的根因

第十二轮为了修「滚动时玻璃背景不跟随文字」，**直接改了 Luna 核心渲染层**
`lib/luna/liquid_glass_surface.dart`：把 `getTransformTo(null)` 换成
`canvas.getTransform() × translate(offset)`，并在 filter 变化时把
`_clipLayerHandle.layer = null` 强制重建。这破坏了 Luna 的
`BackdropFilterLayer` / `ClipRectLayer` 复用关系——同一个 Layer 对象被挂到
不同的父 layer 上，加上 `pushClipRect(Offset.zero & size)` 的裁剪与滚动
offset 不再匹配，于是出现：

- 卡片框架丢失、按钮被裁一半（clip 区域错位）
- 设置页 / 详情页出现大块纯黑（shader 采样区被移出屏幕，输出黑色）
- 文字与控件重叠、布局错乱（Layer 复用失效后合成树残留旧 transform）
- 滑到顶/底短暂「变回黑色主题」（overscroll 把内容拉离屏幕，露出一帧
  深色 canvas；同时 backdrop 采样为空输出黑块）

### 做法：不照抄 Luna 渲染层，做独立适配

按「不要完全照抄 Luna 源码，要做适配；复杂度可以高，看用户体验」重做：

1. **Luna 核心恢复仓库原版，一行不改**（`getTransformTo(null)` 版本，
   与 `_luna/` 备份仅差 import 路径）。弹簧物理、配色体系、
   `LunaGlassSwitch` 继续复用，但**不再把 shader backdrop 用于业务界面**。
2. **`lib/ui/glass/glass_widgets.dart` 重写为稳定适配层**：
   - 底层用 Flutter 官方 `BackdropFilter(ui.ImageFilter.blur)`。它由 engine
     按 Layer 当前位置自动采样，滚动 / 缩放 / 深浅切换永远同步；采样为空
     时返回**透明**而非黑色，从根上消灭黑块与错位。
   - 视觉层是自绘 `_GlassHighlightPainter`：Fresnel 风格边缘光、顶部弧光、
     两道斜向折射带、底部暗边——适配 Luna 观感，不是复制 shader。
   - 按压用 spring `AnimationController` 只驱动高光强度，
     **不 push 任何 TransformLayer / OpacityLayer**，不会把玻璃与壁纸隔开；
     `AnimatedBuilder` 缓存 child，按压不重排。
   - 小按钮 `blur: 0`（纯装饰玻璃，零 GPU 层、绝不会被裁切），
     大卡片 / Dock / 登录卡片 / 选集背板才开真实模糊，兼顾帧率。
   - 深浅两套配色由 `GlassScope` 驱动，切换立即生效。
3. **滑到顶/底变黑**：`MaterialApp` 加全局 `_NoOverscrollBehavior`
   （官方 `ClampingScrollPhysics` + 去掉边界 glow），`Theme` 的
   `canvasColor` / `cardColor` / `scaffoldBackgroundColor` 全部透明，
   `AppBackground` 始终在 Stack 最底层。四重保险，边界不再露深色底。
4. **观感一致性**：输入框填充改成深浅两套半透玻璃（管理页公告框不再是
   不透明白板），登录按钮文字交给 `DefaultTextStyle`，浅色模式自动变深色。

### 自检

三根 0 错误。规则已改为：Luna 渲染层**必须保持原版**（禁止再出现
`canvas.getTransform()`）、适配层必须用官方 `BackdropFilter` 且禁止直接
引用 `LiquidGlassCard` / `LiquidGlassBackdrop` / `LiquidGlassCircleButton`、
主工程必须有全局禁 overscroll、Theme 必须全透明。

沙盒无 Flutter SDK，未实机编译；`BackdropFilter` / `ClampingScrollPhysics` /
`ScrollBehavior.buildOverscrollIndicator` 均为 Flutter 长期稳定 API。

---

## 彻底清除旧图层 + 修复滚动坐标（2026-12-05 · 第十二轮）

### 三个真正的根因

第十轮把实色容器清掉后，玻璃仍然变成**方正色块 / 黑条 / 背景不跟随滚动**，
原因不在旧 UI，而在**渲染树里还有一堆非 Luna 图层**：

| # | 根因 | 表现 |
|---|---|---|
| 1 | `ElasticIn` 用 `Opacity + Transform.scale/translate` 包住几乎每张卡片；且 `TweenAnimationBuilder` 每次 rebuild 都会**重播动画**（tween 每次新建），滚动时图层一直插在树里。`main.dart` 的两处 `AnimatedSwitcher`、`elasticRoute`、`admin/home/detail` 的 `AnimatedSwitcher` 同理 | `OpacityLayer` / `TransformLayer` 把玻璃卡片与 `AppBackground` 隔开，`BackdropFilterLayer` 采不到壁纸 → **纯色方块 / 黑条**（设置页横条、详情页选集黑块） |
| 2 | Luna 原版 `RenderLiquidGlassBackdrop._resolveShaderFilter` 用 `getTransformTo(null)` 算全局物理坐标。但 Flutter 的 viewport 滚动是**用 paint offset 平移列表项**，不进 transform 链 | 滚动时 shader 里的坐标不变 → **只有文字上滑，按钮背景固定在之前的位置**（数据源 / 1-100 集按钮） |
| 3 | 选集 `LayoutBuilder` 用 `box.maxWidth` 算列宽，但 `GlassCard` 内部还有 8+8 内边距 | `Wrap` 溢出、每行少一格 → **集数排版错乱** |

### 本轮改动（完全移除旧代码，只剩 Luna 液态玻璃）

- **`ElasticIn` 变为空壳**（`build => child`），移除 `Opacity` / 三个 `Transform` / `TweenAnimationBuilder`。
- **移除全部旧图层包裹**：`main.dart` 的启动切换与整页 `AnimatedSwitcher`、`elasticRoute` 的 `FadeTransition+ScaleTransition`、`home/admin/mine/detail` 的 `AnimatedSwitcher`（含详情页海报与选集两处）。路由与页面切换直接渲染，渲染树里只剩 Luna 自己的层。
- **修 Luna 渲染层坐标来源**：`paint` 取 `context.canvas.getTransform()` 并显式叠加本次 `offset`（canvas 变换不含 paint offset，滚动位移只走 offset 参数），得到完整的 local→picture 矩阵后传给 `_resolveShaderFilter`，替换 `getTransformTo(null)`；其余乘 `_dpr` 的换算完全不变。滚动时 `barCenterPx` 随之变化 → filter 与新 `BackdropFilterLayer` 重建 → 玻璃严格贴合文字。
- **坐标变化时连 `ClipRectLayer` 一起重建**（置 `_clipLayerHandle.layer = null`），避免旧 transform 留在合成树里形成滚动后的黑条。
- **列宽扣除 16px 内边距**（`cardInset`），`Wrap` 不再溢出。
- **按钮恢复圆润**：首页栏目 20/18、设置刷新率/搜索历史/管理 tab/详情分段与源切换 16、选集背板 18、格子 12；`GlassScope` 霜化 0.42→0.50、边缘光 0.72→0.88，`GlassCard` 静止 `focus` 0.05→0.16。纯折射（`fillOpacity=0`）不变。

> 注：`shaders/liquid_glass.frag` 与 Luna 仓库的 MD5 仍一致，本轮只改了
> Dart 渲染层的**坐标来源**，未改 shader，也未改任何自绘玻璃材质。

### 自检

三根 0 错误；新增规则：6 个页面禁止 `AnimatedSwitcher` / `FadeTransition` /
`ScaleTransition` / `TweenAnimationBuilder` / 裸 `Opacity`；Luna 渲染层必须含
`canvas.getTransform()`、禁止 `getTransformTo(null)`、必须重建 `ClipRectLayer`；
选集必须含 `cardInset`。

---

## CI 构建失败修复（2026-12-05 · 第十一轮）

GitHub Actions `Dart 静态分析` 步骤报 `195 issues found` 并失败。
其中**只有 2 个 error 是致命的**：

```
error - ui/settings.dart:88:40 - Undefined name 'kThemePresets'
error - ui/settings.dart:92:41 - Undefined name 'kThemePresets'
```

根因：第十轮全量重写 `settings.dart` 时漏掉了 `import '../core/models.dart';`
（`kThemePresets` 定义在那里）。CI 用 `dart analyze lib/ --no-fatal-warnings`，
warning 与 info 都不致命，所以这两个 `undefined_identifier` 直接让流水线退出。

修复：

| 类别 | 处理 |
|---|---|
| 2 个 error | `settings.dart` 补 `import '../core/models.dart';` |
| 5 个 warning | 删 `core/update.dart` 的 `dart:io`、`ui/player.dart` 未用字段 `_seeking`、`ui/splash.dart` 的 `widgets.dart`、`ui/widgets.dart` 的 `theme.dart` 与 `glass/glass_widgets.dart` |
| 2 个 info | `_pickBg` 在 await 前取 `AppState`；清除记录后改用 `context.mounted` |

**其余 ~188 条 info 无需处理**：Flutter 3.50 把
`package:flutter/material.dart` 标为 deprecated（建议 `material_ui`）、
`withOpacity` 建议 `withValues`、`onHttpClientCreate` 建议 `createHttpClient`、
`WillPopScope` 等；Luna 源码本身也带同样的 info。它们既不影响
`dart analyze`（不带 `--fatal-infos`），也不影响 `flutter build apk`，
且为保持「完全使用 Luna 仓库源码」不改其 import。

自检新增防回归规则：`kThemePresets` 必须有 `core/models.dart`、
5 个已清理的 unused import 不许回流、`_seeking` 不许回归。

---

## 完全清除旧版实色 UI（2026-12-05 · 第十轮）

### 为什么滑到顶部会闪出黑块 / 灰白块

两张截图其实是**深色 / 浅色模式**下同一批旧版实色容器：

- `settings.dart` 的 `_card`、`admin.dart` 的 `_card`、`login.dart` 登录卡片，
  都是自写的 `Container(color: c.surface.withOpacity(0.85~0.88))`；
- `mine.dart` / `downloads.dart` 调用的旧 `glassCard(color: ...)`，被适配层映射成
  Luna 的 `LiquidGlassCard.fillOpacity=0.28`，等于又盖了一层实色；
- 深色模式 `AppColors.surface` 近黑 → 图里的**纯黑块**；浅色模式偏白 → **灰白块**。
- 加上 `main.dart` 每次滚动调 `LiquidGlassFastMotion.enter()`，Luna 在
  `_isFastTransitionActive` 时把 `frostStrength` **强制归零**，玻璃退化成均匀半透明
  色块 → 这就是「滑动时短暂显示之前的那个纯色」。
- 设置页顶部的黑块来自 Material `AppBar`；Dock 的黑块来自选中胶囊与
  `accentTint` 的实色染色。

### 本轮做法：只留 Luna 现在的 UI

- **删除** `glassCard()` 旧函数、`GlassRefractionBackdrop`、`GlassScrollScope`、
  `GlassSettingCard`、自写的 `GlassElasticPress/GlassReveal/GlassPageRoute`，
  `glass_motion.dart` 变成纯 `export` Luna 源码。
- **适配层 `glass_widgets.dart` 重写**：所有 `LiquidGlassCard` 的 `fillOpacity`
  恒为 `0.0`（纯折射）；`color` 参数只用于把选中态的 `focus` / `rimIntensity`
  调亮，绝不盖实色。
- **main.dart 移除** `NotificationListener` / `_scrolling` /
  `LiquidGlassFastMotion.enter-exit`，只保留 `GlassThemeHost` +
  `LiquidGlassShaderCache.preloadAll()`。滚动坐标同步完全交给 Luna 自带的
  `Scrollable.maybeOf(context).position` 逐帧 repaint。
- **所有页面**换成 Luna 玻璃：设置页卡片 / 顶栏 / 刷新率按钮 / 开关、
  管理页 tab / 开关、登录卡片、搜索历史、我的页、下载页、详情页源切换，
  以及播放页下载弹层。全项目已无 `ChoiceChip` / `ActionChip` / `AppBar` /
  `SwitchListTile` / `c.surface.withOpacity(0.8x)` / `glassCard(`。
- Dock 去掉 `accentTint` 染色，选中胶囊实色降到 0.06。

### 其余修复

| 项 | 改动 |
|---|---|
| 向下拉只显示第 1 页就「已加载全部」 | 触底条件原为 `pixels >= maxScrollExtent-120`，内容不足一屏时 `maxScrollExtent=0` 恒成立 → 一次滚动连发 3 次请求、3 次重复页判成到底。改 `maxScrollExtent>0 && extentAfter<=120` + 350ms 节流；且**只有接口返回空列表**才累加空页计数（连续 2 次才到底），返回重复页继续翻（上限 20 页） |
| 选集页卡顿 | 原来 169 集 = 169 个 `LiquidGlassCard`（169 个 GPU backdrop 层）+ 169 个 FutureBuilder。改成**整块共享 1 个 Luna 玻璃背板** + 轻量格子 + `RepaintBoundary`；`Prefs.allProgress()` 一次遍历批量读进度，整个网格只有 1 个 FutureBuilder。播放页下载弹层同样改共享背板 |
| 分段行按钮「固定、不跟文字」 | 横向 `ListView` 改 `SingleChildScrollView + Row`，每个按钮 `IntrinsicWidth` + `mainAxisSize.min`，宽度严格贴合文字，整行随页面滚动 |
| 剧集按钮观看进度 | 顶部横向进度轨 `left:0,right:0`（**宽度填满按钮**），已看部分按 p 着色；按钮内部另按 p 从左填充高度 |
| 深色模式首页顶部按钮文字 | 深色一律白色，浅色保持原样 |
| 应用设置顶部黑块 / Dock 黑块 | 见上 |

### 自检

三根 0 错误；新增第十轮回归规则：禁止 `fillOpacity != 0` / 滚动降级层 /
`glassCard(` / 普通 Chip·AppBar·SwitchListTile，要求 `allProgress`、
共享背板（`GlassCard(` 出现次数 ≤3）、`extentAfter` + `apiEmpty`、深色白字。

---

## 完全改用 Luna 源码 UI（2026-12-05 · 第九轮）

### 为什么滑动会变成第 1 张图那样

之前自写的 `RenderLiquidGlass` 把**全局物理坐标**写进 shader uniform，
但滚动时 Flutter 只平移 layer、不重新 paint，uniform 还是旧的 → 折射形状
与背景错位；我上一轮加的「滚动降级矢量材质」又太淡（白色 0x10），
叠上去整张卡片发白、文字看不清。两者叠加就是截图里滑一下就糊掉的效果。

### 现在：直接用 Luna 仓库源码，不再自写

从 `https://github.com/younai666/luna` 原样引入（仅改 `package:luna/...`
导入路径为本地相对路径）到 `lib/luna/`：

| 文件 | 作用 |
|---|---|
| `liquid_glass_surface.dart` | `LiquidGlassBackdrop` / `LiquidGlassCard` / `LiquidGlassCircleButton` / `LiquidGlassShaderCache` / `LiquidGlassTransformScope` / `LiquidGlassFastMotion` |
| `luna_theme.dart` | `LunaBackdropStyle` 深浅适配 |
| `luna_glass_motion.dart` | `LunaElasticPress` / `LunaSpringValue` 弹性 |
| `luna_glass_switch.dart` | 玻璃开关 |
| `luna_floating_navigation_dock.dart` | 玻璃 Dock 组件 |
| `luna_soft_scroll_edges.dart` | 滚动边缘溶解 |
| `luna_action_capsule.dart` / `luna_liquid_droplet_button.dart` | 玻璃胶囊 / 液滴按钮 |
| `luna_cute_controls_shim.dart` | 从 Luna 原样摘出的 `LunaGlassCardDivider`（唯一外部依赖符号） |

`shaders/liquid_glass.frag` 与 `shaders/soft_scroll_edge.frag` 与 Luna 仓库
**MD5 完全一致**。`lib/ui/glass/glass_widgets.dart` 已退化为薄适配层，
把旧的 `GlassCard/GlassButton/GlassIconButton/GlassSwitch/GlassSurface`
映射到 Luna 原版组件；自写的 `glass_surface.dart`、`glass_shader.dart`
已删除。

**滚动不错位的正解来自 Luna 自己**：`RenderLiquidGlassBackdrop` 每帧用
`getTransformTo(null)` 算物理坐标，并自动把
`Scrollable.maybeOf(context).position` 加进 repaint 列表；滚动期间再通过
`LiquidGlassFastMotion` 从 11-tap 霜化降到 1-tap，停下自动恢复。

**深浅模式**：`GlassThemeHost` 挂 Luna 的 `LunaBackdropStyle`
（深色 `solidColor=null` → ambient 暗晶体；浅色给暖白 → light 亮晶体 +
深字），完全用 Luna 自带的适配逻辑。

所有卡片、按钮、剧集按钮、分段按钮、下载按钮、Dock 选中叠层都由 Luna
组件渲染，带真实 Snell 折射 + Cauchy 色散 + Fresnel 边缘光。
**播放器控制条按钮按要求仍是纯图标，不带背景**（`_plainPlayerIcon`）。

> Rust 技术栈（`rust/` crate、`lib/core/rust_glass.dart`、CI 里的
> `cargo-ndk` 三 ABI 编译）保留在框架里。但 Luna 的 uniform 计算是 Dart
> 内联，玻璃渲染按你的要求完全交给 Luna 源码，不再走自写 FFI 路径。

### 本轮其余修复

| 项 | 改动 |
|---|---|
| 右下角「已完成」点一下消失 | 点击清掉完成态任务，圆环因无任务自动隐藏 |
| Dock 超出屏幕 | 内容 `SingleChildScrollView` 横向可滑；每项最小 72dp；补系统导航条内边距 |
| 滑动叠层改椭圆 | 选中胶囊 `radius: 26`（椭圆胶囊），随横向滚动实时跟随 |
| 登录页转圈被拉长 | busy 态 `Center + SizedBox(20×20) + AspectRatio(1)` |
| 首页滑到底不加载 | `NotificationListener` 触底自动请求；连续 3 空页才判「已加载全部」；底部常驻状态条；上限 20 页 |
| 顶部两排按钮 | 大栏目 / 子栏目改 Luna `LiquidGlassCard` |
| 下载页无离线播放按钮 | 完成态**始终**显示按钮；文件缺失给 SnackBar 提示 |
| 锁定后 2px 条无蓝色/缓冲 | `FractionallySizedBox` 补 `alignment: Alignment.centerLeft`（之前从中间展开） |
| 双击暂停/播放 | `GestureDetector.onDoubleTap` |
| 长按倍速 | 默认 **2.0x**（原 3.0），顶部显示「2.0倍播放」，松手恢复 |
| 横屏按钮重排 | 锁按钮上移到屏幕宽度中间的顶部；横屏按钮移到最右（原锁位）；原横屏位改倍速按钮，向上弹 0.25~3.0x |
| 横屏左上返回 | `_onWillPop` 恢复竖屏后 `return true`，直接回详情页 |
| 选集右边缺一排 | `LayoutBuilder` 算列数 + 自适应宽度，最后一排补同款玻璃占位 |
| 剧集按钮无折射 | 选集 / 分段 / 源切换全改 Luna 玻璃组件 |

### 自检

三根 0 错误；新增回归规则：Luna 源码文件齐全、适配层不得出现自写渲染、
`GlassThemeHost`、Dock 横滑与椭圆、双击/倍速/2px alignment、选集补齐、
登录 1:1、圆环 clearCompleted。

---

## 实机反馈修复（2026-12-05 · 第八轮：卡顿 / 背景 / 续加载 / 下载）

### 1. 卡 + 背景遮罩 + 两个圆形暗斑 + 滑动错位（同一个根因）

`GlassRefractionBackdrop` 旧实现是「整屏薄晶体 shader + 3 颗 14s 无限漂移的
液滴」，每帧重绘 4 次全屏 `BackdropFilterLayer(ImageFilter.shader)`：

- 全屏 frost 相当于给背景蒙灰 → 截图里的「遮罩」；
- 液滴就是首页/我的页看到的两个大圆；
- 每帧 GPU 全屏 shader → 明显掉帧（Luna 只在控件上做折射，不这么用）。

现在该类精简为**不绘制**，只透传 child；卡片 / Dock / 按钮仍是完整的
Snell 折射 + Cauchy 色散 + Fresnel 边缘光。

**滑动错位的真因**：`BackdropFilterLayer` 的 shader uniform 存的是全局物理坐标，
而滚动时 Flutter 只平移 layer、不重新 paint，uniform 还是旧的 → 折射形状与背景
错位；停手后重新 paint 才对齐，正好符合「一滑就错位、不滑正常」。
新增 `GlassPerfScope`：`NotificationListener<ScrollNotification>` 在滚动期间把
所有玻璃卡片临时降级为矢量材质，滚动结束 180ms 后恢复完整 shader（此时会
重新 paint 取到新坐标）。图标按钮 / 文字按钮 / 描边按钮 / 开关液滴改为
`lightweight` 常驻矢量，进一步砍掉 GPU pass。

### 2. 背景遮罩

`bgDim` 默认从 0.35 改为 **0**（用 `containsKey` 判断，老用户没手动拖过滑杆
也是 0），`AppBackground` 只在 `dim > 0` 时才叠黑层。设置里的「暗化程度」仍
实时生效，只是默认不再蒙灰。Kotlin 原版同步（0.55 → 0）。

### 3. 首页「没有续加载」

数据不足一屏时 `maxScrollExtent == 0`，列表根本滚不动，scroll listener
永远不触发 → 看起来不会加载下一页。新增 `_maybeAutoFill()`：布局完成后若
仍撑不满一屏就自动补页（最多 8 页，接口返回空页即停 `_noMore`）。
「请求下一页」的加载动画从网格里的一个格子改成**整行底部居中**。

### 4. 播放窗口按钮背景

控制条的返回 / 播放暂停 / 全屏 / 锁定 / 解锁全部换成纯图标
`_plainPlayerIcon`，不再带圆形玻璃底，与进度条同一图层。

### 5. 下载圆环

`dl.tasks.isEmpty` → 不显示（不再常驻）；全部完成 → 绿色满环 + 圆心
「已完成」，不再只写 100%；全屏播放仍隐藏。两版同步。

### 6. 下载页离线播放

完成态且存在本地 mp4 时出现「离线播放」，直接用 `VideoPlayerController.file`
/ `file://` Uri 播放，跳过移动数据确认、选集与下载入口。两版同步。

### 7. ffmpeg 转 mp4 片尾出现片头画面（两个叠加原因）

1. **分片被重复写入**：`.part` 用 `FileMode.append`，中断恢复后前 N 个分片
   已在文件里，写入循环又从 0 开始写一遍 → `.ts` 里片头片段重复。改为每次
   `delete()` + `FileMode.write`。
2. **TS 时间戳回绕**：多个分片按字节拼成 `merged.ts`，每个分片自带从
   0/1.4s 重新开始的 PCR/PTS，`-c copy` 遇到回退时间戳会把片头帧排到片尾。
   改为生成 `concat.txt`（`file '0.seg'` …），ffmpeg 用
   `-f concat -safe 0 -i concat.txt`，由 concat demuxer 按分片 duration
   累加时间戳；`-c copy` 不重编码，编码/分辨率/帧率/音轨全部原样保留。
   分片目录保留到转译成功后才删除。Kotlin 原版同步。
   
顺带补了 `DownloadTask.toJson` 漏写 `outputPath / convertPercent / ...`
的问题——重启后完成态任务的离线播放按钮曾因此消失。

### 自检规则

`tools/check_all.py` 新增 9 项回归检查：整屏折射背景不得复活、必须含滚动
感知 / lightweight、默认 dim=0、首页 `_maybeAutoFill`、圆环隐藏与绿色
「已完成」、`FileMode.write` + concat 清单、ffmpeg `-f concat`、离线播放
按钮、播放控制条不得残留 `GlassIconButton`。已反向测试。

---

## 构建后自动发布 Release（2026-12-05）

### 行为

| 场景 | 结果 |
|---|---|
| push 到任意分支 | 构建成功 → 自动发一个 **prerelease**，tag = `v{版本}-build.{run_number}` |
| push `v*` tag | 直接用该 tag 发 **正式 Release** |
| Pull Request | 只构建上传 artifact，**不发布**（fork 的 GITHUB_TOKEN 只读） |
| 手动 `workflow_dispatch` | 可填 `tag` 指定、可把 `publish` 选 `false` 只构建不发 |

实现用 runner 自带的 `gh` CLI（不引第三方 action，少一个网络依赖）：

- tag 已存在 → `gh release upload --clobber` 覆盖同名 APK，不报错
- tag 不存在 → `gh release create --generate-notes`，自动创建 tag
- 自动 tag 含 `-build.` → 自动加 `--prerelease`，不会把正式版刷掉
- 发布结果写进 Job Summary（tag / 链接 / 文件名与大小）

### 必须做一次的权限设置

工作流里已写 `permissions: contents: write`，但**仓库级设置可能把它压成只读**。
去 `Settings → Actions → General → Workflow permissions` 选
**Read and write permissions**，否则 `gh release create` 会 403。

### 可选：联动 App 内「检查更新」

App 读的是 `https://raw.githubusercontent.com/gjgffugf/update/main/yetvplusupdate.json`，
在**另一个仓库**。发布步骤末尾带了一个默认关闭的同步块：

1. 在仓库 `Settings → Secrets and variables → Actions` 加
   `UPDATE_REPO_TOKEN`（对 `gjgffugf/update` 有写权限的 PAT）
2. 之后每次发布自动生成并推送：

```json
{
  "versionCode": 3,
  "versionName": "1.0.2",
  "apkUrl": "https://github.com/.../releases/download/<tag>/<apk>",
  "changelog": "v1.0.2 自动构建 #42",
  "force": false
}
```

没配 token 就跳过，**不影响 Release**。三份工作流都带了这个块，但只建议在
**其中一个仓库**配 token，避免两处同时写同一份 JSON 互相覆盖。
任何同步失败都只发 `::warning::`，不会让已完成的 Release 失败。

### 双目录工作流

新增 `publish` job，`needs: [kotlin, flutter]`，用
`actions/download-artifact@v4` 的 `pattern: YETVPlus-*-APK` +
`merge-multiple: true` 把两版 APK 汇到一起，校验至少 2 个 APK 后才发布。
任意一个构建 job 失败 → publish 整体跳过。

### 自检规则

`tools/check_all.py` 新增：含 `gh release create` 必须有
`permissions: contents: write` 与 `GH_TOKEN`、发布步骤必须排在编译之后、
必须排除 `pull_request` 且带 `success()`、`publish` job 的 needs 必须含两个构建
job。另外所有 `run:` 块都过了 `bash -n` 语法检查。

---

## CI 修复记录（2026-12-05 · 第七次：dart analyze 参数非法）

### 现象

「拉取依赖」成功（5s），紧接着「Dart 静态分析」0s 失败：

```
Cannot negate option "--no-fatal-infos".
Usage: dart analyze [arguments] [<directory>]
  --fatal-infos               Treat info level issues as fatal.
  --[no-]fatal-warnings      Treat warning level issues as fatal. (defaults to on)
Error: Process completed with exit code 64.
```

后面的「编译 Release APK」「校验 Release 签名」都是 **0s + ⊘ 跳过**，
「输出编译错误明细」显示「（无构建日志）」——因为根本没开始构建。

### 根因

上一轮给 CI 加静态分析时写了：

```bash
dart analyze lib/ --no-fatal-warnings --no-fatal-infos
```

`--fatal-infos` 只有**正向形式**（infos 默认就不阻断），**不支持 `--no-` 否定**；
只有 `--fatal-warnings` 支持 `--[no-]`。我照着后者照猫画虎写了个不存在的参数，
dart 命令解析阶段就退出 64。**这不是 Dart 代码错误，是 CI 脚本参数错误**。

### 修法

```bash
dart analyze lib/ --no-fatal-warnings 2>&1 | tee /tmp/dart-analyze.log
```

infos 默认非 fatal，不需要任何参数；`--no-fatal-warnings` 让 lint 警告不误阻断，
只有 error 级别（含真实编译错误）才让步骤失败——正好达到「提前抓编译错误」的目的。

### 顺带两处

1. **失败明细步骤兼容分析日志**：之前只找 `/tmp/flutter-build.log`，analyze
   挂掉时显示「（无构建日志）」等于白加。现在依次读
   `/tmp/dart-analyze.log` 和 `/tmp/flutter-build.log`，grep 关键词里补上
   `error •`（analyzer 格式）与 `Cannot negate`。
2. **自检规则**：`tools/check_all.py` 扫描每个工作流的非注释行，
   出现 `--no-fatal-infos` 直接报 E；带 `dart analyze` 却没
   `--no-fatal-warnings` 报 W。规则按行跳过 `#` / `//` 注释，
   避免文档里提到这个参数做警示时误报。已反向测试：注回非法参数 →
   exit 1；恢复 → 0 错误。

### 需要留意

修好后 `dart analyze` 会**第一次真正执行**。上一轮修的
`BackdropFilterLayer` 等 Dart 改动此前因 analyze 参数错误没被编译验证过，
如果 analyzer 报出真实编译错误，会在这里立刻带行号暴露出来（比等 7 分钟
构建快得多），把日志贴来即可。

日志里 `Upgrading analysis_options.yaml to exclude build and platform
directories.` 和 `12 packages have newer versions incompatible` 都是
Flutter 3.50 pub get 的正常输出，不是错误。

---

## CI 修复记录（2026-12-05 · 第六次：Dart kernel_snapshot 失败）

### 现象

Rust 引擎编译通过（53s、三 ABI `.so` 齐全），但
`Target kernel_snapshot_program failed: Exception` →
`:app:compileFlutterBuildRelease` 里 flutter tool 退出 1，7m23s 后失败。

### 根因

`lib/ui/glass/glass_surface.dart` 把 `BackdropFilterLayer` 写成了
`ui.BackdropFilterLayer(...)`。这个类定义在 **`package:flutter/rendering.dart`**
（framework 层），**不在 `dart:ui`**；dart:ui 里对应的是
`BackdropFilterEngineLayer`。所以这是纯编译期错误，与 shader、Rust、
签名、镜像都无关 —— 日志里前面所有步骤全绿也印证了这一点。

### 雪上加霜：Flutter 3.50 改了构造参数

| 版本 | `BackdropFilterLayer` 构造 |
|---|---|
| 3.47.9（Luna 用的） | `({ui.ImageFilter? filter, BlendMode blendMode = srcOver})` |
| **3.50.1 / 3.50.2（本 CI）** | `({this._filter, this._blendMode = srcOver})` |

3.50 的参数名带下划线，外部库**根本无法传命名参数**。所以即使只去掉
`ui.` 前缀、保留 `filter:`，在 3.50.2 依然编译失败 —— 不能直接照抄 Luna。

框架自身 `RenderBackdropFilter.paint` 的写法是无参构造 + 公开 setter：
```dart
layer ??= BackdropFilterLayer();
layer!.filter = effectiveFilter;
layer!.blendMode = _blendMode;
context.pushLayer(layer!, super.paint, offset);
```

### 修法（跨 3.47 / 3.50.1 / 3.50.2 通用）

```dart
inner.pushLayer(
  BackdropFilterLayer()
    ..filter = filter
    ..blendMode = ui.BlendMode.srcOver,
  super.paint,
  innerOffset,
);
```

`filter` / `blendMode` 两版的公开 setter 都在，无参构造两版都合法，
不依赖任何具体小版本的参数名。`ci_align.sh` 以后跟着 stable 升级也不会再挂。

### 防止再等 7 分钟

两个 Flutter 工作流新增：

1. **「Dart 静态分析」**（`dart analyze lib/ --no-fatal-warnings
   --no-fatal-infos`），放在编译前，几秒内就能把 undefined class /
   类型不匹配这类编译错误报出来；
2. **「输出编译错误明细（失败时）」**：`flutter build ... 2>&1 | tee
   /tmp/flutter-build.log`，失败时 grep `Error|error:|Exception|Target
   ... failed` 并 tail 末尾 80 行。之前截图里第 2~20 行被折叠，
   真正的 Dart 报错看不到，这次直接铺开。

`tools/check_all.py` 同步加 3 条硬规则：`ui.BackdropFilterLayer`、
`BackdropFilterLayer(filter:`、无参构造却没 `..filter =`。
已做反向测试：注入旧写法 → 准确报 2 错并 exit 1；恢复 → 0 错误。

### 顺带核对过的 API（3.50.2 均存在）

`WidgetState`（enum，`widget_state.dart`）、`AnimationController`
（`duration` 可空）、`ui.ImageFilter.shader(FragmentShader)`（engine
`lib/ui/painting.dart`，要求首个 uniform 为 vec2 = uSize，与 Luna shader
一致）、`RenderProxyBoxWithHitTestBehavior`（abstract 但无抽象成员，
concrete 子类可直接实例化）、`pushClipRRect` / `pushLayer` 签名。

---

## 液态玻璃 UI 复刻 + Rust 性能层（2026-12-05）

### 来源与授权

按 `younai666/luna` 的 MIT 实现复刻（仓库：
https://github.com/younai666/luna）：

- `shaders/liquid_glass.frag` — **逐字复制** Luna 的物理折射 shader：
  C2 平滑最小值 SDF、Snell 折射、Cauchy RGB 色散、9-tap Vogel 盘微霜、
  环境耦合 Fresnel 边缘光、双弧 studio 高光、手指按压液滴与毛细涟漪。
- `shaders/soft_scroll_edge.frag` — 逐字复制的软滚动边 shader。
- `shaders/LICENSE_LUNA` 保留 MIT 版权与许可声明。

### UI 全量玻璃化

| 位置 | 组件 |
|---|---|
| 全局背景 | `GlassRefractionBackdrop`：整屏薄晶体 + 3 颗简谐漂移的液滴，背景本身参与折射 |
| 底部 Dock | `GlassSurface` 包整条栏 + 选中胶囊；350ms 长按放大、实时拖动切页逻辑不变 |
| 卡片 | `glassCard()` 统一返回 `GlassCard`（我的 / 下载 / 设置 / 管理页全部生效） |
| 设置卡片 | `GlassSettingCard`（分组标题 + 图标 + 玻璃岛） |
| 按钮 | `GlassButton / GlassTextButton / GlassOutlinedButton / GlassIconButton` 全量替换原有 Material 按钮 |
| 开关 / 滑块 | `GlassSwitch / GlassSlider`（液滴滑块 + 玻璃轨道） |
| 输入框 | `inputDecorationTheme` 薄霜玻璃底 + 液态描边 |
| 动效 | `GlassElasticPress`（spring 按压回弹）、`GlassReveal`、`GlassPageRoute`、`ElasticIn` |
| 作用域 | `GlassScope` 提供品牌色 / 明暗 / 霜化强度，与个性化主题共存不冲突 |

渲染路径复刻 Luna 的 `BackdropFilterLayer(ImageFilter.shader)`：
`RenderLiquidGlass.paint` 用 `localToGlobal` 把 widget 全局物理坐标算准，
填 44 个 uniform 后由 GPU 采样背景折射。若某台设备的引擎不支持
`ImageFilter.shader`，自动降级为矢量玻璃卡片（半透明 + 上缘高光），不会白屏。

### Rust 技术栈（优化液态玻璃性能）

新增 `rust/` crate `yetv_glass`（纯 std、零第三方依赖）：

- 把原本每帧在 Dart 里做的 `sin/cos/pow/exp2`、光照向量旋转、
  Fresnel 曲线、touch ripple 衰减全部挪到 Rust；
- 256 点指数曲线 LUT 查表代替 `powf`；
- Dart 侧 `lib/core/rust_glass.dart` 用 `dart:ffi` 直连，**零拷贝**：
  `calloc` 只在初始化申请一次结构体 + 44 个 double，`asTypedList(44)`
  是同一块原生内存的视图，Rust 直接写入，Dart 只 `shader.setFloat`；
- 没打进 `.so` 时自动回退纯 Dart 计算（桌面端 / 单元测试不会崩）。

构建：`rust_builder/build_android.sh` 用 `cargo-ndk` 编译
`arm64-v8a / armeabi-v7a / x86_64` 三 ABI 的 `libyetv_glass.so`
到 `android/app/src/main/jniLibs/`，由 `flutter build apk --release` 打进包。
选 FFI 直连而非 flutter_rust_bridge codegen：去掉生成物与 crates.io
依赖解析，CI 更快（此前遇到 429 限流），性能收益完全一致。

本地构建：
```bash
bash rust_builder/build_android.sh
flutter pub get
flutter build apk --release --no-pub
```

### 构建只出 release

三份工作流（单仓 Flutter / 双目录合并 / Kotlin 原版）都删除了
debug 编译与 debug 产物整理，只保留 `flutter build apk --release --no-pub`
或 `./gradlew assembleRelease`。Flutter job 新增「配置 Rust 工具链」
与「编译 Rust 液态玻璃引擎」两步，并保证 NDK 已安装。
JDK 21（AGP 9.3.1 lint）、全局禁用 `lintVital*`、固定签名库等前几轮
修复全部保留。

### 自检新增规则（`tools/check_all.py`）

- Rust 源码括号平衡、C ABI 导出符号与 Dart FFI 绑定一致性、
  `GlassGeometry` 两侧字段数一致、44 uniform 常量；
- 两个 shader 文件 / MIT 声明 / pubspec `shaders:` 与 `ffi:` 声明；
- `lib/ui/*.dart` 不得残留 Material 原生按钮与 Slider；玻璃组件 import 齐全；
- `main.dart` 必须有 `GlassScope` / 折射背景 / shader 预编译；
- 所有工作流不得出现 `assembleDebug` / `--debug` / `app-debug.apk`，
  Flutter 工作流必须包含 Rust 编译步骤。

### 已知限制

沙盒没有 Flutter / Android / Rust SDK，本轮为源码交付，未实机编译。
shader 是 Luna 同款 `#version 460 core` + `#include <flutter/runtime_effect.glsl>`，
依赖 Impeller 的 shader-backed backdrop filter；引擎不支持时走降级路径。
若 CI 报 `ImageFilter.shader` 不可用，把 `glass_surface.dart` 的
`try` 分支关掉即可（组件会自动用矢量玻璃卡片）。

---

## CI 修复记录（2026-12-02 · 第五次：Release lintVital 崩溃）

### 现象（Debug 已成功，只有 Release 挂）

```
FAILURE: Execution failed for task ':image_picker_android:lintVitalAnalyzeRelease'
> Unexpected failure during lint analysis (this is a bug in lint ...)
  Message: 'java.lang.Object java.util.List.removeLast()'
  Stack: NoSuchMethodError: JavaDocParser.parseDataItem(JavaDocParser.kt:117)
  The crash seems to involve the detector com.android.tools.lint.checks.CommentDetector
```

### 根因

`java.util.List.removeLast()` 是 **JDK 21** 才加入的 API
（`SequencedCollection`）。AGP 9.3.1 自带的 lint 工具按 JDK 21 编译，
而 CI 当时跑在 **JDK 17.0.21** 上 → `NoSuchMethodError`。日志自己也写明
「this is a bug in lint or one of the libraries it depends on」。

注意崩溃 task 是 **`:image_picker_android:lintVitalAnalyzeRelease`**，属于
**第三方插件库模块**——app 模块的 `lint { }` 配置管不到它，所以必须全局处理。
`lintVital` 只是 release 打包前的静态检查，对产物 APK 没有任何功能影响，
Debug 构建也不跑它（所以 Debug 能过、Release 挂）。

### 修法（双保险）

1. **CI JDK 17 → 21**（治本）：单仓 Flutter 工作流与双目录工作流的
   `flutter` job 都改用 Temurin 21；Gradle 9.5.0 / AGP 9.3.1 /
   KGP 2.4.20 / Flutter 3.50 均支持 JDK 21。`app` 模块的
   `sourceCompatibility = 17` 不变（那是字节码目标，与运行 Gradle 的 JDK 无关）。
   **Kotlin 原版 job 仍是 JDK 17**（AGP 8.1.4 官方要求 17，不动）。
2. **全局禁用 `lintVital*`**（保险）：根 `android/build.gradle.kts` 里

   ```kotlin
   allprojects {
       tasks.matching { it.name.startsWith("lintVital") }.configureEach {
           setEnabled(false)
       }
   }
   ```

   `tasks.matching` 是 live 集合 + `configureEach` 懒配置，能覆盖 AGP
   后续才注册的 task（`lintVitalAnalyzeRelease` / `lintVitalReportRelease` /
   `lintVitalRelease` 都以 `lintVital` 开头）。app 模块另加
   `lint { checkReleaseBuilds = false; abortOnError = false }` 双保险。
   顺带省掉 release 构建约 1~2 分钟的 lint 分析时间。

### 顺带

- `android/mirrors.init.gradle` 的重建分支改为逐个 try 添加
  `google()/mavenCentral()/gradlePluginPortal()`，某个扩展方法不存在不再
  让整体降级；只读仓库容器的提示改为「跳过注入（settings 中已配镜像，
  不影响解析）」，避免日志里「注入失败」被误判为构建错误。
  本轮日志里 429 已不再出现，依赖全部解析成功，能走到 lintVital 阶段。
- `Caught exception: Already watching path: .../android` 是 flutter tool
  文件监听重复注册的无害提示，不影响构建。

### 防再犯：自检新增两条硬规则

`tools/check_all.py` 现在校验：Flutter 版根构建脚本必须含
`lintVital` + `setEnabled(false)`；Flutter 工作流必须
`java-version: 21`。已做反向测试：把两处改回去 → 自检准确报 2 错并
exit 1；恢复 → 0 错误。

---

## CI 修复记录（2026-12-02 · 第四次：Android 资源链接失败）

### 现象（编译已走到资源打包阶段，前几轮修复均生效）

```
FAILURE: Execution failed for task ':app:processDebugResources'
> Android resource linking failed
  mipmap-anydpi-v26/ic_launcher.xml:4:
    error: resource drawable/ic_launcher_foreground not found.
  mipmap-anydpi-v26/ic_launcher_round.xml:4:
    error: resource drawable/ic_launcher_foreground not found.
  error: failed linking file resources.
```

### 根因

自适应图标 XML 引用 `@drawable/ic_launcher_foreground`，但 Flutter 版把
`ic_launcher_foreground.png` 只放在了 **`assets/`**（Flutter asset 目录），
`android/app/src/main/res/drawable/` 里没有。Android 资源链接器完全看不到
Flutter assets —— 两者是两套独立资源体系。Kotlin 原版当时放在
`res/drawable/`，所以只有 Flutter 版挂。

### 修法

把同一张 PNG（432×432，与原版 md5 完全一致）补进
`android/app/src/main/res/drawable/ic_launcher_foreground.png`。
`assets/` 里那份保留（Flutter 侧仍可用），不冲突。

### 防再犯：自检升级

`tools/check_all.py` 的 res 检查从「同名不同扩展名冲突」扩展为
**「XML 资源引用完整性」**：扫描所有 res XML 的
`@drawable/ @mipmap/ @color/ @string/ @style/ @xml/ @dimen/ @array/`
引用，逐一核对定义是否存在（drawable 与 mipmap 互通、values 内按
`name="..."` 匹配）。已做反向测试：临时移走前景图 → 自检准确报
「XML 引用缺失 @drawable/ic_launcher_foreground」并 exit 1；放回 → 0 错误。

### 顺带：构建提速

日志里 8m46s 主要耗在 `Unzipping android-ndk-r28c` 与
`Installing CMake 3.22.1`。工作流缓存现在同时覆盖
`$ANDROID_HOME/ndk`、`ndk-bundle`、`cmake`，key 升到 v2。
这些是 AGP 9 首次运行的自动安装，不是错误；缓存建立后下次会跳过。

---

## CI 修复记录（2026-12-02 · 第三次：Gradle 依赖 429 限流 + 全量自检）

### 现象（这次不是代码错误）

```
BUILD FAILED in 30s
Error resolving plugin [id: 'dev.flutter.flutter-plugin-loader', version: '1.0.0']
> Could not resolve all artifacts for configuration 'classpath'
  > Could not resolve org.jetbrains.kotlin:kotlin-stdlib:2.3.20
  > Could not resolve org.jetbrains.kotlin:kotlin-gradle-plugins-bom:2.2.20
  > Repository Gradle Central Plugin Repository is disabled due to earlier error
  > Received status code 429 from server: Too Many Requests
```

日志里 `Retrying Gradle Build: #1, wait time: 100ms` 是 Flutter 自带的重试，
100ms 对 429 毫无意义；仓库被连续 429 后 Gradle 会临时禁用它，于是连锁全挂。

### 根因

Flutter 3.50 把 `$FLUTTER_ROOT/packages/flutter_tools/gradle` 作为
**included build（项目 `:gradle`）** 编译，它自己的 `buildscript classpath`
要解析 kotlin-dsl 相关依赖。主工程 `settings.gradle.kts` 的
`pluginManagement.repositories` **对 included build 不生效**，所以即使主工程
已经配了阿里云镜像，它仍然直连 `plugins.gradle.org` / `repo.maven.apache.org`，
GitHub Actions 共享出口 IP 被限流 → 429。

### 修法（三层）

1. **`android/mirrors.init.gradle`**：CI 注入到
   `$GRADLE_USER_HOME/init.d/mirrors.gradle`。Gradle init script 对**每个 build
   （含 included build）**都会执行，用 `beforeProject` / `settingsEvaluated`
   把镜像前置到 `buildscript.repositories` / `pluginManagement.repositories` /
   `dependencyResolutionManagement.repositories`；原有仓库保留兜底，不清空。
2. **镜像顺序按实测排**：本环境实测 `mirrors.cloud.tencent.com/nexus/repository/maven-public/`
   对上面两个 pom 返回 **200**，而官方源 / 阿里云 / 华为返回 403/429，
   所以腾讯第一、阿里云（gradle-plugin / google / public）次之、华为兜底。
   主工程与 Kotlin 原版的 settings 也加了同一镜像作额外保险。
3. **超时与退避**：`$GRADLE_USER_HOME/gradle.properties` 写入
   `connectionTimeout=60000` / `socketTimeout=120000` /
   `repository.max.retries=10` / `initial.backoff=2000`，幂等写入不累积重复键。

init script 所有操作都包在 try/catch 里：即使某个 Gradle 版本不允许
`add(index, repo)`，也会退化成重建仓库或干脆保留原配置，**绝不会让构建挂掉**。

### 全量自检（本次新增）

`tools/check_all.py` —— 不依赖 Flutter / Android SDK 的静态检查器，
CI 每次编译前自动跑（`python3 tools/check_all.py .`），覆盖：

| 维度 | 检查项 |
|---|---|
| Dart 22 文件 | 括号平衡、import 路径存在性、package 引用是否声明、**String 误用 Iterable 方法**、asset 引用 |
| Kotlin 23 文件 | 括号、重复/冲突 import、`@Composable` 误挂、`by` 委托导入、媒体/动画包路径 |
| 资源 | `res/` 同名不同扩展名冲突、Flutter `assets/` 目录与声明 |
| Gradle | wrapper / AGP / KGP / compileSdk / applicationId / 签名库 |
| Manifest | INTERNET 权限、MainActivity 声明 |
| 一致性 | 两版包名与版本号一致 |
| 工作流 | YAML 解析、步骤顺序、**禁止现场生成密钥**、429 配置、`--no-pub` |

本次全仓库实跑：**0 错误**，仅 2 条无害警告（`local.properties` 含本机 SDK 路径，
打包时已排除）。自检脚本也修正了三类误报：通配符 import、全限定调用、
`assets/` 目录声明与 `${}` 动态路径。

### 本地想跑全量自检

```bash
python3 tools/check_all.py .
```

---

## CI 修复记录（2026-12-02 · Gradle 工具链代差）

### 现象

```
:gradle:compileKotlin
CopyFlutterAssetsTask.kt:74 Unresolved reference: filePermissions
                        :75 Unresolved reference: user
                        :76 Unresolved reference: read
                        :77 Unresolved reference: write
BUILD FAILED in 1m 4s
```

`:gradle:compileKotlin` 编译的是 **Flutter SDK 自己**的
`packages/flutter_tools/gradle`（included build），不是 app 代码。
它用的 Gradle 版本来自工程的 `android/gradle/wrapper/gradle-wrapper.properties`。

### 根因

`ConfigurableFilePermissions` 这套 DSL 是 **Gradle 8.3+** 才有的，而工程 wrapper
还锁在 **8.2**（上一轮从 Kotlin 原版复制过来的）。CI 拉的是 `stable-3.50.1`，
代差过大，Flutter 工具链自身就编译不过。另外 Flutter 3.50 还有强校验：

| 组件 | 3.50 最低 | 3.50 模板默认 | 工程旧值 |
|---|---|---|---|
| AGP | 9.1.1 | **9.3.1** | 8.1.4 |
| Gradle | 9.3.1 | **9.5.0** | 8.2 |
| KGP（应用时） | 2.4.10 | 2.4.20 | 1.9.10 |
| JDK | 17 | 17 | 17 ✓ |

### 已改

- wrapper → `gradle-9.5.0-all.zip`（腾讯镜像已实测 HEAD 200；官方源兜底）
- `settings.gradle.kts` → AGP 9.3.1；**显式声明 KGP 2.4.20 `apply false`**（见下方 12-02 补充）
- `app/build.gradle.kts` → 移除 `kotlin-android` 插件与 `kotlinOptions` 块，
  `compileSdk` / `targetSdk` → 35，保留 legacy `android {}` DSL（3.50 默认
  `android.newDsl=false`，这些写法仍可用）
- `gradle.properties` → 移除 AGP 9 可能不再支持的 `android.enableJetifier`
- 工作流 SDK 组件补 `platforms;android-35` / `build-tools;35.0.0`

> **为什么模块里移除 `kotlin-android`**：AGP 9 默认启用 built-in Kotlin，会直接拒绝
> 模块级 `kotlin-android` 插件。移除后 `MainActivity.kt` 由 AGP 内置 Kotlin 编译。
> 注意这与 settings 里 `apply false` 声明 KGP 版本是两回事：后者只把插件版本
> 放进 classpath，不会应用到任何模块，也不会触发 AGP 的拒绝逻辑。

### 防再犯：`android/ci_align.sh`

三份工作流的 Flutter job 在编译前都会跑它：

1. 直接采用 `$FLUTTER_ROOT/packages/flutter_tools/gradle/gradle-wrapper.properties`
   —— 这正是编译 `CopyFlutterAssetsTask.kt` 需要的 Gradle 版本，最精准
2. 从 `gradle_utils.dart` 读官方模板 AGP / Gradle / KGP 版本，patch 工程配置
   （常量改名或读不到时回退到 3.50 默认值 9.3.1 / 9.5.0 / 2.4.20）
3. `compileSdk` 至少 35
4. 探测腾讯镜像是否有同名 Gradle 包，有则加速、没有回退官方源

本地也能跑：`bash android/ci_align.sh`。以后 stable 再升级，不用手改版本。

### 如果想钉 Flutter 版本（不推荐）

`flutter-action` 里加 `flutter-version: '3.47.x'` 可以回到 AGP 8.x 一代。
但**必须同时**把 `org.jetbrains.kotlin.android` 声明和 `id("kotlin-android")`
插件加回来——AGP 8 没有内置 Kotlin。本工程已按 3.50 的 built-in Kotlin
配置，钉旧版本反而更容易失配，建议保持 `channel: stable` + 对齐脚本。

### 说明

沙盒没有 Flutter SDK / Android SDK，以上依据 Flutter 官方
「Raised minimum Android build tool versions」文档与本地模拟（含 SDK 模板
缺失时的回退）完成，未实机编译。重跑若出现新的报错，把日志贴来即可。

---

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
