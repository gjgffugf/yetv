#!/usr/bin/env bash
# 对齐 Flutter SDK 官方 Android 工具链。
#
# 背景：flutter build apk 会把 $FLUTTER_ROOT/packages/flutter_tools/gradle
# 作为 included build 编译（日志里的 :gradle:compileKotlin）。它用的 Gradle
# 版本来自工程的 android/gradle/wrapper/gradle-wrapper.properties。
# 如果工程 wrapper 停在 8.2，而 Flutter 3.50 的 CopyFlutterAssetsTask.kt
# 用了 Gradle 8.3+ 的 ConfigurableFilePermissions DSL，就会报：
#   Unresolved reference: filePermissions / user / read / write
# 这不是 app 代码错误，是工具链代差。
#
# 本脚本在编译前把 wrapper / AGP / compileSdk 对齐到当前 Flutter SDK 的
# 官方模板版本，以后 stable 再升级也不会失配。本地也可直接跑：
#   bash android/ci_align.sh
set -euo pipefail

ROOT="${FLUTTER_ROOT:-}"
if [ -z "$ROOT" ]; then
  BIN="$(command -v flutter || true)"
  if [ -z "$BIN" ]; then
    echo "::error::找不到 flutter，请设置 FLUTTER_ROOT"
    exit 1
  fi
  ROOT="$(dirname "$(dirname "$(readlink -f "$BIN")")")"
fi
export FLUTTER_ROOT="$ROOT"
echo "FLUTTER_ROOT=$ROOT"
flutter --version

# 1) 直接采用 Flutter 官方给 FGP 自带的 wrapper ——
#    这正是编译 CopyFlutterAssetsTask.kt 需要的 Gradle 版本，最精准。
FGP="$ROOT/packages/flutter_tools/gradle/gradle-wrapper.properties"
if [ -f "$FGP" ]; then
  cp "$FGP" android/gradle/wrapper/gradle-wrapper.properties
  echo "✓ 已采用 Flutter 官方 FGP wrapper"
else
  echo "::warning::未找到 $FGP，沿用工程内 wrapper"
fi

# 2) 从 gradle_utils.dart 读官方模板版本，patch 工程配置
python3 - <<'PY'
import os, re
root = os.environ["FLUTTER_ROOT"]
utils = os.path.join(root, "packages/flutter_tools/lib/src/android/gradle_utils.dart")
txt = open(utils, encoding="utf-8").read() if os.path.exists(utils) else ""

def const(names, default):
    for name in names:
        m = re.search(r"(?:const|final)\s+%s\s*=\s*'([^']+)'" % re.escape(name), txt)
        if not m:
            m = re.search(r"%s\s*=\s*'([^']+)'" % re.escape(name), txt)
        if m:
            return m.group(1)
    return default

agp = const(["templateAndroidGradlePluginVersion", "androidGradlePluginVersion"], "9.3.1")
gradle = const(["templateDefaultGradleVersion", "defaultGradleVersion"], "9.5.0")
kgp = const(["templateKotlinGradlePluginVersion", "templateKotlinVersion", "kotlinVersion"], "2.4.20")
print("官方模板版本：AGP=%s  Gradle=%s  KGP=%s" % (agp, gradle, kgp))

p = "android/settings.gradle.kts"
s = open(p, encoding="utf-8").read()
s = re.sub(r'id\("com\.android\.application"\) version "[^"]+"',
           'id("com.android.application") version "%s"' % agp, s)
# 兼容仍显式声明 KGP 的旧骨架；本工程已移除（AGP 9 用内置 Kotlin）
if re.search(r'id\("org\.jetbrains\.kotlin\.android"\)', s):
    s = re.sub(r'id\("org\.jetbrains\.kotlin\.android"\) version "[^"]+"',
               'id("org.jetbrains.kotlin.android") version "%s"' % kgp, s)
else:
    # 显式声明（apply false）可让 Flutter 校验器读到 2.4.20，
    # 避免它只读到 AGP 内置 2.4.10 而报 "will soon be dropped"。
    s = re.sub(r'(id\("com\.android\.application"\) version "[^"]+" apply false)',
               r'\1\n    id("org.jetbrains.kotlin.android") version "%s" apply false' % kgp, s, count=1)
open(p, "w", encoding="utf-8").write(s)

wp = "android/gradle/wrapper/gradle-wrapper.properties"
w = open(wp, encoding="utf-8").read()
m = re.search(r'gradle-[\d.]+-(all|bin)\.zip', w)
kind = m.group(1) if m else "all"
official = "https\\://services.gradle.org/distributions/gradle-%s-%s.zip" % (gradle, kind)
w = re.sub(r'distributionUrl=.*', 'distributionUrl=' + official, w)
open(wp, "w", encoding="utf-8").write(w)

bp = "android/app/build.gradle.kts"
b = open(bp, encoding="utf-8").read()
def bump(mm):
    return mm.group(0).replace(mm.group(1), str(max(int(mm.group(1)), 36)))
b = re.sub(r'compileSdk\s*=\s*(\d+)', bump, b)
b = re.sub(r'targetSdk\s*=\s*(\d+)', bump, b)
open(bp, "w", encoding="utf-8").write(b)
print("✓ 已对齐 settings.gradle.kts / wrapper / compileSdk")
PY

# 3) 国内镜像探测：镜像有同名 Gradle 包就换上，没有就保留官方源
python3 - <<'PY'
import re, urllib.request
p = "android/gradle/wrapper/gradle-wrapper.properties"
s = open(p, encoding="utf-8").read()
m = re.search(r'distributionUrl=.*?gradle-([\d.]+)-(all|bin)\.zip', s)
if not m:
    print("::warning::未解析到 Gradle 版本，保持原 URL")
    raise SystemExit(0)
ver, kind = m.group(1), m.group(2)
mirror = "https://mirrors.cloud.tencent.com/gradle/gradle-%s-%s.zip" % (ver, kind)
official = "https://services.gradle.org/distributions/gradle-%s-%s.zip" % (ver, kind)
ok = False
try:
    req = urllib.request.Request(mirror, method="HEAD")
    with urllib.request.urlopen(req, timeout=15) as r:
        ok = (r.status == 200)
except Exception:
    ok = False
url = mirror if ok else official
s = re.sub(r'distributionUrl=.*',
           'distributionUrl=' + url.replace("https://", "https\\://"), s)
open(p, "w", encoding="utf-8").write(s)
print("distributionUrl -> %s  (%s)" % (url, "腾讯镜像" if ok else "官方源"))
PY

echo "--- 最终对齐结果 ---"
grep distributionUrl android/gradle/wrapper/gradle-wrapper.properties
grep 'id("com.android.application") version' android/settings.gradle.kts
grep -E 'compileSdk|targetSdk' android/app/build.gradle.kts
