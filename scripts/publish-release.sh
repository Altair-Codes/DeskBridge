#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

PLIST_PATH="$ROOT_DIR/DeskBridge/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST_PATH")"
TAG="v${VERSION}"
DIST_DIR="$ROOT_DIR/dist"

echo "==> [1/4] 执行全量测试、Release 打包、DMG/ZIP 生成与 20 秒 < 100 MB 压测..."
export DESKBRIDGE_REQUIRE_PERSISTENT_SIGNING="${DESKBRIDGE_REQUIRE_PERSISTENT_SIGNING:-1}"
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
- **BetterDisplay 同款原分辨率无损原生 HiDPI 引擎（零虚拟屏、零镜像、不改变原有分辨率）**：
  - 彻底移除 \`CGVirtualDisplay\` 与 \`CGConfigureDisplayMirrorOfDisplay\` 硬件镜像方案及一切启动自动切屏逻辑，根绝鼠标缩小或焦点异常问题。
  - 修复 \`DisplayOverridePlistBuilder\` 二进制编码：每条 16 字节 HiDPI 声明严格配对同尺寸 8 字节渲染缓冲声明（如 \`[5120, 2880]\`），自动识别并升级旧版不完整配置。
  - 新增 \`SkyLightDisplayService\`：读取被公开 API 隐藏的原分辨率 \`2× HiDPI\` 模式（如 2K 屏 \`2560×1440 @ 2x\`），支持双屏安全软重连激活与 \`IOMobileFramebuffer\` 真实硬件像素识别，实现在原有分辨率一像素不变的前提下开启原生 Retina 清晰度。
- **安装包与热更新**：附带 \`DeskBridge-${TAG}.zip\` 与 \`DeskBridge-${TAG}.dmg\` 及各自 SHA-256 校验文件。"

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
