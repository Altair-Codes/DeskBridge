#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

PLIST_PATH="$ROOT_DIR/DeskBridge/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST_PATH")"
TAG="v${VERSION}"
DIST_DIR="$ROOT_DIR/dist"

echo "==> [1/4] 执行全量测试、Release 打包、DMG/ZIP 生成与 20 秒 < 100 MB 压测..."
chmod +x "$ROOT_DIR/scripts/stress-benchmark.sh" "$ROOT_DIR/scripts/release.sh"
"$ROOT_DIR/scripts/stress-benchmark.sh"

ZIP_FILE="$DIST_DIR/DeskBridge-${TAG}.zip"
ZIP_SHA_FILE="$DIST_DIR/DeskBridge-${TAG}.zip.sha256"
DMG_FILE="$DIST_DIR/DeskBridge-${TAG}.dmg"
DMG_SHA_FILE="$DIST_DIR/DeskBridge-${TAG}.dmg.sha256"

for artifact in "$ZIP_FILE" "$ZIP_SHA_FILE" "$DMG_FILE" "$DMG_SHA_FILE"; do
  if [ ! -f "$artifact" ]; then
    echo "Error: 缺少发版产物 $artifact"
    exit 1
  fi
done

echo "==> [2/4] 提交改动并打标签 ${TAG}..."
if [ -n "$(git status --porcelain)" ]; then
  git add -A
  git commit -m "release: DeskBridge ${TAG} (native HiDPI & low-footprint optimization)"
else
  echo "工作区无未提交改动，跳过 commit。"
fi

if ! git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null; then
  git tag -a "$TAG" -m "DeskBridge ${TAG}"
else
  echo "本地标签 ${TAG} 已存在，直接沿用。"
fi

echo "==> [3/4] 推送 main 分支与标签 ${TAG} 到 origin..."
git push origin main
git push origin "$TAG"

echo "==> [4/4] 发布 GitHub Release ${TAG}..."
NOTES="## DeskBridge ${TAG}

### 主要更新
- **修复 Apple Silicon 下 2K / 1080p / 带鱼屏 HiDPI 不生效问题**：针对 macOS 热插拔不重载 Override 且 Apple Silicon DCP 硬件管线忽略超原生像素 \`scale-resolutions\` 的限制，恢复并升级硬件加速 2× 渲染管线（同时注册 2×/1× 缓冲并锁定物理面板原生像素与目标刷新率），点击列表即可秒级切换 \`2560×1440\`、\`2048×1152\`、\`1920×1080\` 等 2× HiDPI，免密码、免插拔、免重启；同时支持启动/唤醒/热插拔自动恢复与旧版残留 Override 一键清理。
- **保留 4K/5K 原生单管线优先策略**：对本身已开放实用级原生 HiDPI 的高分显示器继续走系统单管线直切，零额外开销。
- **低占用门禁校验**：稳态物理内存保持在 100 MB 以内，附带 \`DeskBridge-${TAG}.zip\`（应用内热更新包）与 \`DeskBridge-${TAG}.dmg\` 及各自 SHA-256 摘要文件。"

if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  if gh release view "$TAG" >/dev/null 2>&1; then
    gh release upload "$TAG" "$ZIP_FILE" "$ZIP_SHA_FILE" "$DMG_FILE" "$DMG_SHA_FILE" --clobber
    gh release edit "$TAG" --latest --title "DeskBridge ${TAG}" --notes "$NOTES"
  else
    gh release create "$TAG" "$ZIP_FILE" "$ZIP_SHA_FILE" "$DMG_FILE" "$DMG_SHA_FILE" \
      --latest \
      --title "DeskBridge ${TAG}" \
      --notes "$NOTES"
  fi
  echo "PASS: 已发布 GitHub Release ${TAG}，现在可在本地 v1.0.0 点击「检查更新」体验应用内热更新。"
else
  echo "WARNING: 未检测到已登录的 GitHub CLI (gh)。代码与标签 ${TAG} 已推送。"
  echo "请登录 gh (`brew install gh && gh auth login`) 后重新执行，或在 GitHub Releases 页面手动上传以下 4 个文件："
  ls -lh "$ZIP_FILE" "$ZIP_SHA_FILE" "$DMG_FILE" "$DMG_SHA_FILE"
fi
