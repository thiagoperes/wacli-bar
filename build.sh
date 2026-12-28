#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="$PWD/build"
app="$out/Wacli Bar.app"
if [[ -L "$app" || -L "$out" ]]; then echo "Use a fresh build directory." >&2; exit 1; fi
mkdir -p "$out/helper-all" "$out/AppIcon.iconset" "$out/deps"
archive="$out/deps/universal.tar.gz"
if [[ ! -e "$archive" ]]; then
    curl -fsSL --retry 2 -o "$archive.part" https://github.com/openclaw/wacli/releases/download/v0.31.0/wacli_0.31.0_universal_darwin_all.tar.gz
    mv "$archive.part" "$archive"
fi
echo "70767039c627c7e2213289151b143f70bd4caef7cde89888f8ceeedfc1e07a42  $archive" | shasum -a 256 -c -
tar -xzf "$archive" -C "$out/helper-all"
codesign --verify --strict --all-architectures -R='anchor apple generic and certificate leaf[subject.OU] = "FWJYW4S8P8"' "$out/helper-all/wacli"
stage=$(mktemp -d "$out/package-XXXXXX")
bin="$stage/Wacli Bar.app/Contents"
mkdir -p "$bin/MacOS" "$bin/Resources" "$bin/Helpers"
cp "$out/helper-all/wacli" "$bin/Helpers/"
cp "$out/helper-all/LICENSE" "$bin/Resources/wacli-LICENSE.txt"
cp Info.plist "$bin/"
swiftc Mark.swift Icon.swift -o "$out/makeicon"
"$out/makeicon" "$out/AppIcon.iconset"
iconutil -c icns "$out/AppIcon.iconset" -o "$bin/Resources/AppIcon.icns"
compile_arch() {
    local arch=$1
    mkdir -p "$out/$arch"
    local flags=(-O -whole-module-optimization -target "$arch-apple-macos15.0" -file-prefix-map "$PWD"=/WacliBar -file-compilation-dir /WacliBar)
    swiftc "${flags[@]}" -parse-as-library ConfirmSend.swift -o "$out/$arch/ConfirmSend"
    swiftc "${flags[@]}" Access.swift MCP/*.swift -o "$out/$arch/wacli-mcp"
    swiftc "${flags[@]}" -D LOCAL_HTTP Access.swift MCP/*.swift HTTP/*.swift Connections.swift Setup.swift Client.swift Model.swift Mark.swift Devices.swift Panel.swift Main.swift -o "$out/$arch/WacliBar"
}
compile_arch arm64 &
arm=$!
compile_arch x86_64 &
intel=$!
wait "$arm"
wait "$intel"
for component in MacOS/WacliBar Helpers/ConfirmSend Helpers/wacli-mcp; do
    exe=${component##*/}
    lipo -create "$out/arm64/$exe" "$out/x86_64/$exe" -output "$bin/$component"
done
codesign --force -s - --options runtime -i local.waclibar.confirm "$bin/Helpers/ConfirmSend"
codesign --force -s - --options runtime -i local.waclibar.mcp "$bin/Helpers/wacli-mcp"
codesign --force -s - --options runtime "$stage/Wacli Bar.app"
codesign --verify --deep --strict --all-architectures --verbose=2 "$stage/Wacli Bar.app"
if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
mv "$stage/Wacli Bar.app" "$app"
echo "$app"
