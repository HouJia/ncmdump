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
<key>CFBundleName</key><string>音乐文件转换</string>
<key>CFBundleDisplayName</key><string>音乐文件转换</string>
<key>CFBundleExecutable</key><string>MediaWorkbench</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>MusicConvert.icns</string>
<key>CFBundleVersion</key><string>5</string>
<key>CFBundleShortVersionString</key><string>0.1.4</string>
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
