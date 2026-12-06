#!/usr/bin/env bash
# Builds the 桨板曲线 web version and packs it with the laptop launcher:
#   tool/build_web.sh <version> <out dir>
# -> <out dir>/paddle-web-<version>.zip containing paddle-web/{web/, serve.py, 打开桨板曲线网页版.bat, 说明.txt}
set -euo pipefail
cd "$(dirname "$0")/.."
ver=${1:?version}; out=${2:?out dir}
flutter build web --release --no-web-resources-cdn --pwa-strategy=none --no-wasm-dry-run
stage=$(mktemp -d)/paddle-web
mkdir -p "$stage"
cp -r build/web "$stage/web"
rm -f "$stage/web/flutter_service_worker.js"
cp web_launcher/serve.py web_launcher/打开桨板曲线网页版.bat web_launcher/说明.txt "$stage/"
echo "$ver $(git rev-parse --short HEAD)" > "$stage/web/BUILD.txt"
mkdir -p "$out"
(cd "$(dirname "$stage")" && rm -f "$out/paddle-web-$ver.zip" && zip -qr "$out/paddle-web-$ver.zip" paddle-web)
echo "$out/paddle-web-$ver.zip"
