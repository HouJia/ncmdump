#!/bin/bash
set -euo pipefail
if [[ $# -ne 2 || ! -x "$1" || "$2" != *.app || -e "$2" ]]; then
  printf '用法：bash build.sh 已校验的ncmdump路径 新应用路径.app\n' >&2
  exit 2
fi
source_dir=$(cd -- "$(dirname -- "$0")" && pwd)
if ! command -v go >/dev/null; then
  printf '构建 QQ 音乐解码器需要 Go 1.23.3 或更新版本。\n' >&2
  exit 2
fi
app=$2
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
app=$(cd -- "$app" && pwd)
resources="$app/Contents/Resources"
cp "$1" "$app/Contents/Resources/ncmdump"
upstream=$(cd -- "$(dirname -- "$1")" && pwd)
if [[ -f "$upstream/LICENSE.txt" ]]; then cp "$upstream/LICENSE.txt" "$app/Contents/Resources/"; fi
if [[ -d "$upstream/licenses" ]]; then cp -R "$upstream/licenses" "$app/Contents/Resources/"; fi
cp "$source_dir/../server.py" "$source_dir/../media_core.py" "$source_dir/../index.html" "$source_dir/../formats.json" "$resources/"
(
  cd "$source_dir/../qmc"
  go mod download golang.org/x/crypto
  CGO_ENABLED=0 go build -mod=readonly -trimpath -ldflags='-s -w' -o "$resources/qmc-decode" .
  mkdir "$resources/qmc-licenses"
  cp codec/LICENSE "$resources/qmc-licenses/Unlock-Music.txt"
  crypto=$(go list -mod=readonly -m -f '{{.Dir}}' golang.org/x/crypto)
  cp "$crypto/LICENSE" "$resources/qmc-licenses/Go-crypto.txt"
  cp "$crypto/PATENTS" "$resources/qmc-licenses/Go-crypto-PATENTS.txt"
  cp "$(go env GOROOT)/LICENSE" "$resources/qmc-licenses/Go.txt"
)
cp "$source_dir/assets/github-mark.png" "$source_dir/assets/author-avatar.png" "$source_dir/assets/OCTICONS-LICENSE" "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.hjs.media-workbench</string>
<key>CFBundleName</key><string>音乐解密转换</string>
<key>CFBundleDisplayName</key><string>音乐解密转换</string>
<key>CFBundleAlternateNames</key>
<array>
  <string>网易</string>
  <string>网易云</string>
  <string>网易云音乐</string>
  <string>NetEase</string>
  <string>NetEase Cloud Music</string>
  <string>NCM</string>
  <string>QQ音乐</string>
  <string>QQ 音乐</string>
  <string>QQ Music</string>
  <string>qqmusic</string>
  <string>QMC</string>
</array>
<key>MDItemKeywords</key><string>网易, 网易云, 网易云音乐, NetEase, NetEase Cloud Music, NCM, QQ音乐, QQ 音乐, QQ Music, qqmusic, QMC</string>
<key>CFBundleExecutable</key><string>MediaWorkbench</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>MusicConvert.icns</string>
<key>CFBundleDocumentTypes</key>
<array>
  <dict>
    <key>CFBundleTypeExtensions</key><array><string>ncm</string></array>
    <key>CFBundleTypeName</key><string>NetEase Cloud Music Audio File</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
  </dict>
</array>
<key>CFBundleVersion</key><string>8</string>
<key>CFBundleShortVersionString</key><string>0.1.7</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
/usr/bin/python3 - "$app/Contents/Info.plist" "$resources/formats.json" <<'PY'
import json
import plistlib
import sys
from pathlib import Path

plist, manifest = map(Path, sys.argv[1:])
data = plistlib.loads(plist.read_bytes())
data["CFBundleDocumentTypes"].append({
    "CFBundleTypeExtensions": json.loads(manifest.read_text())["qq"],
    "CFBundleTypeName": "QQ Music Audio File",
    "CFBundleTypeRole": "Viewer",
    "LSHandlerRank": "Alternate",
})
plist.write_bytes(plistlib.dumps(data, sort_keys=False))
PY
cache=$(mktemp -d)
trap 'rm -rf -- "$cache"' EXIT
swift -module-cache-path "$cache" "$source_dir/make-icon.swift" "$cache/MusicConvert.iconset"
iconutil -c icns "$cache/MusicConvert.iconset" -o "$app/Contents/Resources/MusicConvert.icns"
swiftc -module-cache-path "$cache" -swift-version 5 -target "$(uname -m)-apple-macos14.0" -O "$source_dir/main.swift" -o "$app/Contents/MacOS/MediaWorkbench"
codesign --force --sign - "$app"
