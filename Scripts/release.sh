#!/bin/bash
# Packages OpenFuse.app and publishes it as a GitHub release, in the same
# fixed-asset-name format as anypaste so /releases/latest/download/ works.
#
#   Scripts/release.sh 0.13.0
#
# Assets:
#   install-openfuse-macos.sh
#   OpenFuse-macos.zip
#   OpenFuse-macos.zip.sha256
set -Eeuo pipefail

cd "$(dirname "$0")/.."

VERSION="${1:?usage: Scripts/release.sh <version, e.g. 0.13.0>}"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "version must look like 0.12.3, got: $VERSION" >&2
  exit 1
fi
REPO="kaiwenyao/openfuse"
TAG="v$VERSION"

Scripts/package-release.sh

APP="build/OpenFuse.app"
APP_VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
if [ "$APP_VERSION" != "$VERSION" ]; then
  echo "release version $VERSION does not match built app version $APP_VERSION." >&2
  echo "Bump CFBundleShortVersionString in Scripts/Info.plist, then retry." >&2
  exit 1
fi

# The installer re-signs with each user's persistent local identity; the
# published bundle must stay ad-hoc signed and pass deep verification.
codesign --verify --deep --strict "$APP"
requirement=$(codesign -d -r- "$APP" 2>/dev/null | sed -n 's/^#\{0,1\} *designated => //p')
case "$requirement" in
  *cdhash*) ;;
  *) echo "release app must be ad-hoc signed, got: $requirement" >&2; exit 1 ;;
esac

NOTES="build/release-notes.md"
{
  echo "## 安装或升级"
  echo
  echo "复制这一行到「终端」并回车（应用内「设置 → 关于」也可查看新版本并复制命令）："
  echo
  echo '```bash'
  echo "curl -fsSL https://github.com/$REPO/releases/latest/download/install-openfuse-macos.sh | bash"
  echo '```'
  echo
  echo "自动下载最新版本、核对 SHA-256 并安装，来源和观看记录都会保留。升级也用同一行。仅支持 Apple 芯片。"
  echo
  echo "## 更新内容"
  echo
  awk -v ver="## $VERSION" '
    index($0, ver " ") == 1 || index($0, ver " —") == 1 || $0 == ver { found = 1; next }
    found && /^## / { exit }
    found { print }
  ' CHANGELOG.md
} > "$NOTES"

gh release create "$TAG" \
  --repo "$REPO" \
  --title "${2:-OpenFuse $VERSION}" \
  --notes-file "$NOTES" \
  build/OpenFuse-macos.zip \
  build/OpenFuse-macos.zip.sha256 \
  build/install-openfuse-macos.sh

echo "== verifying published assets =="
for asset in install-openfuse-macos.sh OpenFuse-macos.zip OpenFuse-macos.zip.sha256; do
  curl -fsIL --proto '=https' --proto-redir '=https' \
    "https://github.com/$REPO/releases/latest/download/$asset" >/dev/null \
    && echo "  ok  $asset" || { echo "  FAIL $asset" >&2; exit 1; }
done

echo "released $TAG"
