#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> [1/5] 清理已移除虚拟屏方案的历史遗留文件..."
rm -rf "$ROOT_DIR/DeskBridge/Bridging"
rm -f "$ROOT_DIR/DeskBridge/Services/Display/VirtualHiDPIManager.swift"

echo "==> [2/5] 运行 DeskBridgeCore 单元测试与高频压测 (swift test)..."
swift test

echo "==> [3/5] 编译 Release 并打包 .dmg / .zip / .sha256..."
chmod +x "$ROOT_DIR/scripts/release.sh"
"$ROOT_DIR/scripts/release.sh"

PLIST_PATH="$ROOT_DIR/DeskBridge/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST_PATH")"
DIST_DIR="$ROOT_DIR/dist"
APP_PATH="$ROOT_DIR/build/ReleaseArchive/Build/Products/Release/DeskBridge.app"

echo "==> [4/5] 校验发布包 SHA-256..."
(cd "$DIST_DIR" && /usr/bin/shasum -a 256 -c "DeskBridge-v${VERSION}.zip.sha256")
(cd "$DIST_DIR" && /usr/bin/shasum -a 256 -c "DeskBridge-v${VERSION}.dmg.sha256")

echo "==> [5/5] 启动 Release 应用执行 20 秒稳态内存 (< 100 MB) 与 CPU (<= 1.0%) 门禁压测..."
pkill -x DeskBridge >/dev/null 2>&1 || true
sleep 1

open -n "$APP_PATH"

APP_PID=""
for _ in {1..30}; do
  APP_PID="$(pgrep -x DeskBridge | head -n 1 || true)"
  if [ -n "$APP_PID" ]; then
    break
  fi
  sleep 0.2
done

if [ -z "$APP_PID" ]; then
  echo "FAIL: DeskBridge Release 进程未能启动"
  exit 1
fi

cleanup_app() {
  [ -n "${APP_PID:-}" ] && kill "$APP_PID" >/dev/null 2>&1 || true
}
trap cleanup_app EXIT

sample_metrics() {
  local label="$1"
  local fp_line=""
  local phys_mb=""
  if command -v footprint >/dev/null 2>&1; then
    fp_line="$(footprint "$APP_PID" 2>/dev/null | grep -E "phys_footprint|Footprint:" | head -n 1 || true)"
    if [ -n "$fp_line" ]; then
      phys_mb="$(echo "$fp_line" | awk '
        {
          for (i = 1; i <= NF; i++) {
            if ($i ~ /^[0-9]+(\.[0-9]+)?$/) {
              val = $i;
              unit = $(i+1);
              if (unit ~ /^KB/i) { printf "%.2f", val / 1024.0; exit }
              if (unit ~ /^MB/i) { printf "%.2f", val; exit }
              if (unit ~ /^GB/i) { printf "%.2f", val * 1024.0; exit }
            }
          }
        }
      ')"
    fi
  fi

  local ps_out
  ps_out="$(ps -p "$APP_PID" -o rss=,%cpu= | awk '{printf "%.2f %.2f", $1/1024.0, $2}')"
  local rss_mb="${ps_out%% *}"
  local cpu_pct="${ps_out##* }"

  if [ -z "$phys_mb" ]; then
    phys_mb="$rss_mb"
  fi

  echo "$label | PID=$APP_PID | phys_footprint=${phys_mb} MB | RSS=${rss_mb} MB | CPU=${cpu_pct}%"
  EVAL_PHYS_MB="$phys_mb"
  EVAL_CPU_PCT="$cpu_pct"
}

MAX_PHYS_MB="0.00"
STEADY_CPU_FAIL=0
MEM_FAIL=0

for idx in 1 2 3 4; do
  case "$idx" in
    1) sleep 2; LABEL="T+2s " ;;
    2) sleep 4; LABEL="T+6s " ;;
    3) sleep 6; LABEL="T+12s" ;;
    4) sleep 8; LABEL="T+20s" ;;
  esac

  if ! kill -0 "$APP_PID" 2>/dev/null; then
    echo "FAIL: DeskBridge 进程在 $LABEL 意外退出"
    exit 1
  fi

  sample_metrics "$LABEL"

  if awk "BEGIN {exit !($EVAL_PHYS_MB >= 100.0)}"; then
    MEM_FAIL=1
  fi
  if awk "BEGIN {exit !($EVAL_PHYS_MB > $MAX_PHYS_MB)}"; then
    MAX_PHYS_MB="$EVAL_PHYS_MB"
  fi

  if [ "$idx" -ge 3 ]; then
    if awk "BEGIN {exit !($EVAL_CPU_PCT > 1.0)}"; then
      STEADY_CPU_FAIL=1
    fi
  fi
done

echo "------------------------------------------------------------"
echo "峰值物理内存: ${MAX_PHYS_MB} MB (门禁: < 100.0 MB)"

if [ "$MEM_FAIL" -ne 0 ]; then
  echo "FAIL: 物理内存占用达到或超过 100 MB 门禁！"
  exit 1
fi
if [ "$STEADY_CPU_FAIL" -ne 0 ]; then
  echo "FAIL: 稳态空闲 CPU 超过 1.0% 门禁！"
  exit 1
fi

echo "PASS: DeskBridge Release 内存 (< 100 MB) 与空闲 CPU (<= 1.0%) 压测全部通过！"
