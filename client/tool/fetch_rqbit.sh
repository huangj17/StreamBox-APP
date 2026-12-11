#!/usr/bin/env bash
# 下载电脑版磁力播放用的 rqbit（固定版本 + sha256），放到打包时会带上的位置：
#   macOS   → macos/rqbit/rqbit      （Xcode「Embed rqbit」复制进 StreamBox.app/Contents/MacOS 并签名）
#   Windows → windows/rqbit/rqbit.exe（CMake install 复制到 streambox.exe 旁边）
# 两个目录都在 .gitignore 里。没下载时照常能构建、运行，只是磁力播放提示缺少组件。
#
# 用法：tool/fetch_rqbit.sh macos|windows   （在 client/ 下运行；Windows 上用 Git Bash）
set -euo pipefail

VERSION=9.1.0
BASE="https://github.com/ikatson/rqbit/releases/download/v${VERSION}"
LICENSE_URL="https://raw.githubusercontent.com/ikatson/rqbit/v${VERSION}/LICENSE"
LICENSE_SHA256=6e6c6641a80b24c933a77886da6091f617131f925a24e593fcc1ccc47fb0a8a5

case "${1:-}" in
  macos)
    ASSET=rqbit-osx-universal
    SHA256=de978a3ddd9732181745a76d054faccd4df3e3caaae98e487292fea6637f1f73
    DEST_DIR=macos/rqbit
    DEST_NAME=rqbit
    ;;
  windows)
    ASSET=rqbit.exe
    SHA256=9fb0c0dbe63ea7ca04611039e0244e570d115e79d3a0d4ac2bba22b9d80f3cbc
    DEST_DIR=windows/rqbit
    DEST_NAME=rqbit.exe
    ;;
  *)
    echo "用法：$0 macos|windows" >&2
    exit 2
    ;;
esac

cd "$(dirname "$0")/.."

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

# 下载到临时文件、校验通过再放到 [dest]
fetch() {
  local url=$1 sum=$2 dest=$3
  if [[ -f "$dest" && "$(sha256_of "$dest")" == "$sum" ]]; then
    echo "已是最新：$dest"
    return
  fi
  local tmp
  tmp=$(mktemp)
  trap 'rm -f "$tmp"' RETURN
  echo "下载 $url"
  curl -fsSL --retry 3 --retry-delay 2 -o "$tmp" "$url"
  local got
  got=$(sha256_of "$tmp")
  if [[ "$got" != "$sum" ]]; then
    echo "sha256 不匹配：$url" >&2
    echo "  期望 $sum" >&2
    echo "  实际 $got" >&2
    exit 1
  fi
  mkdir -p "$(dirname "$dest")"
  mv "$tmp" "$dest"
}

fetch "$BASE/$ASSET" "$SHA256" "$DEST_DIR/$DEST_NAME"
chmod 755 "$DEST_DIR/$DEST_NAME"
fetch "$LICENSE_URL" "$LICENSE_SHA256" "$DEST_DIR/LICENSE-rqbit.txt"
chmod 644 "$DEST_DIR/LICENSE-rqbit.txt"
echo "rqbit $VERSION → $DEST_DIR/$DEST_NAME"
