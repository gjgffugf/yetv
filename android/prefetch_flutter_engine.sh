#!/usr/bin/env bash
# 预取 io.flutter:flutter_embedding_release 到本地 Maven 仓库（第四十五轮）
#
# 背景：CI 解析 :connectivity_plus:releaseCompileClasspath 时，
#   https://storage.flutter-io.cn/download.flutter.io/...
#   https://download.flutter.io/...
# 都返回 522（Cloudflare 连接超时 / 源站不可达）。522 不是 429 限流，
# 加 HTTP 重试只会把构建拖到 5 分钟以上；而且 Gradle 会依次打遍所有
# 仓库，任何一次 522 都要等超时。
#
# 做法：编译前用 curl 从多个候选镜像取 pom + aar，写成本地 maven 仓库。
# gradle 里用 exclusiveContent 把 io.flutter 组**只**绑定到本地仓库，
# 那些 522 域名一个都不会被打到。任一镜像成功即可；全失败只警告，
# 由根 build.gradle.kts 的远程仓库继续兜底，不阻断构建。
#
# 版本号来自 Flutter SDK 的 bin/internal/engine.version（40 位 commit hash），
# Flutter Gradle 插件用的正是 1.0.0-<hash>，无需猜版本。

set -u

FLUTTER_BIN="$(command -v flutter || true)"
if [ -z "$FLUTTER_BIN" ]; then
  echo "::warning::PATH 里没有 flutter，跳过引擎 AAR 预取（交给远程仓库兜底）"
  exit 0
fi
ROOT="$(cd "$(dirname "$FLUTTER_BIN")/.." && pwd)"

EV=""
for F in "$ROOT/bin/internal/engine.version" "${FLUTTER_ROOT:-}/bin/internal/engine.version"; do
  if [ -f "$F" ]; then
    EV="$(tr -d '\r\n[:space:]' < "$F")"
    break
  fi
done
if [ -z "$EV" ]; then
  echo "::warning::读不到 engine.version，跳过引擎 AAR 预取"
  exit 0
fi
VER="1.0.0-$EV"
echo "Flutter engine: $VER"

OUT="${RUNNER_TEMP:-/tmp}/yetv-flutter-engine-maven"
REL="io/flutter/flutter_embedding_release/$VER/flutter_embedding_release-$VER"
mkdir -p "$OUT/io/flutter/flutter_embedding_release/$VER"
rm -f "$OUT/$REL.pom" "$OUT/$REL.aar" "$OUT/$REL.module"

# 顺序：GCS（flutter-action 本身就从这里下 SDK，可达性最好）→ 中国官方
# 镜像 → CF 前端 → 高校镜像。任一命中即停。
SOURCES="
https://storage.googleapis.com/download.flutter.io
https://storage.flutter-io.cn/download.flutter.io
https://download.flutter.io
https://mirrors.tuna.tsinghua.edu.cn/flutter/download.flutter.io
https://mirrors.ustc.edu.cn/flutter/download.flutter.io
https://mirrors.cloud.tencent.com/flutter/download.flutter.io
"

fetch() {
  SRC="$1"; EXT="$2"; DST="$3"
  curl -f -sS -L --connect-timeout 8 --max-time 90 \
       --retry 1 --retry-delay 1 \
       -H 'User-Agent: YETVPlus-CI/1.0' \
       "$SRC/$REL.$EXT" -o "$DST" 2>/dev/null || return 1
  [ -s "$DST" ] || return 1
  if [ "$EXT" = "aar" ]; then
    # AAR 必须是 zip（前两字节 PK），防止把 522 的 HTML 错误页当成功
    [ "$(head -c 2 "$DST" | od -An -tx1 | tr -d ' \n')" = "504b" ] || return 1
  else
    grep -q '<project' "$DST" 2>/dev/null || return 1
  fi
  return 0
}

for SRC in $SOURCES; do
  echo "尝试引擎镜像: $SRC"
  OK=1
  for EXT in pom aar; do
    if ! fetch "$SRC" "$EXT" "$OUT/$REL.$EXT"; then
      OK=0
      break
    fi
  done
  if [ "$OK" -eq 1 ]; then
    # Gradle Module Metadata 是可选的；有就一并放进去
    fetch "$SRC" module "$OUT/$REL.module" || rm -f "$OUT/$REL.module"
    echo "✓ 引擎 AAR 已落地本地 Maven: $SRC"
    ls -lh "$OUT/$REL.pom" "$OUT/$REL.aar"
    if [ -n "${GITHUB_ENV:-}" ]; then
      echo "YETV_FLUTTER_ENGINE_MAVEN=$OUT" >> "$GITHUB_ENV"
    fi
    echo "本地仓库路径: $OUT"
    exit 0
  fi
  rm -f "$OUT/$REL.pom" "$OUT/$REL.aar" "$OUT/$REL.module"
done

echo "::warning::所有引擎镜像均不可达（522/超时），保留远程引擎仓库兜底"
exit 0
