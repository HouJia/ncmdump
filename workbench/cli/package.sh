#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 3 ]]; then
  printf '用法：package.sh {darwin-arm64|linux-arm64|linux-amd64} ncmdump目录 输出目录\n' >&2
  exit 2
fi
platform=$1
case "$platform" in
  darwin-arm64|linux-arm64|linux-amd64) ;;
  *) printf '不支持的目标平台：%s\n' "$platform" >&2; exit 2 ;;
esac

cli=$(cd -- "$(dirname -- "$0")" && pwd)
workbench=$(cd -- "$cli/.." && pwd)
project=$(cd -- "$workbench/.." && pwd)
upstream=$(cd -- "$2" && pwd)
mkdir -p -- "$3"
output=$(cd -- "$3" && pwd)
version=$("$cli/hjs-music" --version)
name="hjs-music-cli-v${version#hjs-music }-$platform"
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
root="$stage/$name"

mkdir -p "$root/bin" "$root/lib/engines" "$root/licenses/ncmdump" "$root/licenses/qmc" "$root/skills"
cp "$cli/hjs-music" "$root/bin/"
cp "$cli/install.sh" "$cli/README.md" "$root/"
cp "$workbench"/{music_cli.py,media_core.py,formats.json} "$root/lib/"
cp -R "$project/skills/hjs-music-convert-zh-cn" "$root/skills/"
cp "$project/LICENSE.txt" "$root/licenses/product.txt"
cp "$upstream/ncmdump" "$root/lib/engines/"
cp "$upstream/LICENSE.txt" "$root/licenses/ncmdump/"
if [[ -d "$upstream/licenses" ]]; then
  cp -R "$upstream/licenses/." "$root/licenses/ncmdump/"
fi

(
  cd "$workbench/qmc"
  go mod download golang.org/x/crypto
  GOOS="${platform%-*}" GOARCH="${platform#*-}" CGO_ENABLED=0 \
    go build -mod=readonly -trimpath -ldflags='-s -w' -o "$root/lib/engines/qmc-decode" .
  cp codec/LICENSE "$root/licenses/qmc/Unlock-Music.txt"
  crypto=$(go list -mod=readonly -m -f '{{.Dir}}' golang.org/x/crypto)
  cp "$crypto/LICENSE" "$root/licenses/qmc/Go-crypto.txt"
  cp "$crypto/PATENTS" "$root/licenses/qmc/Go-crypto-PATENTS.txt"
  cp "$(go env GOROOT)/LICENSE" "$root/licenses/qmc/Go.txt"
)

tar -C "$stage" -czf "$output/$name.tar.gz" "$name"
printf '%s\n' "$output/$name.tar.gz"
