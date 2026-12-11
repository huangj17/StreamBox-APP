#!/bin/sh
# Xcode 构建步骤「Embed rqbit」：把 tool/fetch_rqbit.sh 下载的 rqbit 放进
# StreamBox.app/Contents/MacOS，用 Helper.entitlements（只有 app-sandbox + inherit）
# 单独签名，之后 Xcode 再签整个 App。没下载时只给警告，App 照常构建、运行，
# 磁力播放提示缺少组件。
set -eu

SRC="${SRCROOT}/rqbit/rqbit"
LICENSE_SRC="${SRCROOT}/rqbit/LICENSE-rqbit.txt"
DEST_DIR="${TARGET_BUILD_DIR}/${EXECUTABLE_FOLDER_PATH}"
DEST="${DEST_DIR}/rqbit"
LICENSE_DEST="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/LICENSE-rqbit.txt"

if [ ! -f "$SRC" ]; then
  rm -f "$DEST" "$LICENSE_DEST"
  echo "warning: 没有找到 rqbit（先在 client/ 下运行 tool/fetch_rqbit.sh macos），这次构建的磁力播放不可用"
  exit 0
fi

mkdir -p "$DEST_DIR"
install -m 755 "$SRC" "$DEST"
if [ -f "$LICENSE_SRC" ]; then
  mkdir -p "$(dirname "$LICENSE_DEST")"
  install -m 644 "$LICENSE_SRC" "$LICENSE_DEST"
fi

if [ "${CODE_SIGNING_ALLOWED:-YES}" = "NO" ]; then
  exit 0
fi
if [ "${ENABLE_HARDENED_RUNTIME:-NO}" = "YES" ]; then
  set -- --options runtime
else
  set --
fi
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$@" \
  --entitlements "${SRCROOT}/Runner/Helper.entitlements" "$DEST"
