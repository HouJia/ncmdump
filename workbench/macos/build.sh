#!/bin/bash
set -euo pipefail
if [[ $# -ne 2 || ! -x "$1" || "$2" != *.app || -e "$2" ]]; then
  printf '用法：bash build.sh 已校验的ncmdump路径 新应用路径.app\n' >&2
  exit 2
fi
source_dir=$(cd -- "$(dirname -- "$0")" && pwd)
app=$2
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$1" "$app/Contents/Resources/ncmdump"
upstream=$(cd -- "$(dirname -- "$1")" && pwd)
if [[ -f "$upstream/LICENSE.txt" ]]; then cp "$upstream/LICENSE.txt" "$app/Contents/Resources/"; fi
if [[ -d "$upstream/licenses" ]]; then cp -R "$upstream/licenses" "$app/Contents/Resources/"; fi
cp "$source_dir/../server.py" "$source_dir/../index.html" "$app/Contents/Resources/"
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
</array>
<key>MDItemKeywords</key><string>网易, 网易云, 网易云音乐, NetEase, NetEase Cloud Music, NCM, QQ音乐, QQ 音乐, QQ Music, qqmusic</string>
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
<key>CFBundleVersion</key><string>7</string>
<key>CFBundleShortVersionString</key><string>0.1.6</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
cache=$(mktemp -d)
trap 'rm -rf -- "$cache"' EXIT
swift -module-cache-path "$cache" "$source_dir/make-icon.swift" "$cache/MusicConvert.iconset"
iconutil -c icns "$cache/MusicConvert.iconset" -o "$app/Contents/Resources/MusicConvert.icns"
swiftc -module-cache-path "$cache" -swift-version 5 -target "$(uname -m)-apple-macos14.0" -O "$source_dir/main.swift" -o "$app/Contents/MacOS/MediaWorkbench"
codesign --force --sign - "$app"
