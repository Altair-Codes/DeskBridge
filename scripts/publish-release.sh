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
- **纯系统原生 HiDPI**：采用标准 macOS Display Override 注入方案解锁原生分辨率 HiDPI，支持自定义逻辑分辨率、一键还原原始 LoDPI 与卸载还原，彻底移除高开销镜像方案。
- **深度性能与内存治理**：优化触控板滚轮直通路径、降低后台 I2C/平滑队列抢占、滑块拖动与防抖落盘分离、异步化色彩描述文件枚举，稳态物理内存压缩在 100 MB 以内。
- **热更新验证产物**：同时附带 \`DeskBridge-${TAG}.zip\`（应用内热更新校验包）与 \`DeskBridge-${TAG}.dmg\`（首次拖拽安装镜像）及各自 SHA-256 摘要文件。"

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
