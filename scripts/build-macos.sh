#!/bin/bash
set -euo pipefail

usage() {
    cat >&2 <<'USAGE'
Usage: bash scripts/build-macos.sh <build-directory> [--universal] [--store <build-number>]

Builds an ad hoc signed <build-directory>/FreezeCut.app for this Mac's architecture.
  --universal             Include Apple Silicon and Intel
  --store <build-number>  Build for the Mac App Store
USAGE
    exit 2
}

fail() {
    echo "$*" >&2
    exit 1
}

build_dir=
build_number=
architectures=$(uname -m)
while [[ $# -gt 0 ]]; do
    case "$1" in
        --universal) architectures="arm64 x86_64" ;;
        --store)
            [[ ${2:-} =~ ^[1-9][0-9]*$ ]] || usage
            build_number=$2
            shift
            ;;
        -* | '') usage ;;
        *)
            [[ -z $build_dir ]] || usage
            build_dir=$1
            ;;
    esac
    shift
done
[[ -n $build_dir ]] || usage
[[ $(uname -s) == Darwin ]] || fail "Building FreezeCut.app requires macOS."

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
version=$(sed -n 's/^project(FreezeCut VERSION \([0-9.]*\) LANGUAGES CXX)$/\1/p' "$root/CMakeLists.txt")
[[ -n $version ]] || fail "Could not read the FreezeCut version from CMakeLists.txt."

mkdir -p -- "$build_dir"
build_dir=$(cd -- "$build_dir" && pwd -P)
output="$build_dir/FreezeCut.app"
if [[ -e $output || -L $output ]]; then
    existing_id=$(plutil -extract CFBundleIdentifier raw -o - "$output/Contents/Info.plist" 2>/dev/null || true)
    [[ ! -L $output && $existing_id == io.github.xopoko.Frameline ]] \
        || fail "Not replacing $output: it is not a FreezeCut build."
fi

# SwiftPM otherwise records the minimum macOS version as the SDK, which makes AppKit use legacy behavior.
minimum_macos=$(plutil -extract LSMinimumSystemVersion raw -o - "$root/resources/FreezeCutInfo.plist.in")
sdk_version=$(xcrun --sdk macosx --show-sdk-version)
swift_build=(swift build --package-path "$root/macOS" --scratch-path "$build_dir/swiftpm"
    --cache-path "$build_dir/swiftpm/cache" --configuration release --product FreezeCut
    -Xlinker -platform_version -Xlinker macos -Xlinker "$minimum_macos" -Xlinker "$sdk_version")
for architecture in $architectures; do
    swift_build+=(--arch "$architecture")
done
if [[ -n $build_number ]]; then
    swift_build+=(-Xswiftc -DAPP_STORE)
fi
"${swift_build[@]}"
products=$("${swift_build[@]}" --show-bin-path)

umask 022
work=$(mktemp -d "$build_dir/.freezecut-build.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
bundle="$work/FreezeCut.app"
resources="$bundle/Contents/Resources"
executable="$bundle/Contents/MacOS/FreezeCut"
plist="$bundle/Contents/Info.plist"
mkdir -p -- "$bundle/Contents/MacOS" "$resources/i18n"

cp -X -- "$products/FreezeCut" "$executable"
for architecture in $architectures; do
    lipo "$executable" -verify_arch "$architecture" || fail "The executable is missing $architecture."
done
dependencies=$(otool -L "$executable" | awk '/^[[:space:]]/ && $1 !~ /^(\/System\/Library|\/usr\/lib)\// { print $1 }')
[[ -z $dependencies ]] || fail "The app must only link system libraries. Found: $dependencies"

# Leave out debug paths and Xcode library paths from the build machine.
strip -S "$executable" 2>/dev/null
otool -l "$executable" | awk '$1 == "path" && $2 !~ /^(\/usr\/lib\/|@)/ { sub(/^ *path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print }' \
    | sort -u | while IFS= read -r rpath; do
        install_name_tool -delete_rpath "$rpath" "$executable" 2>/dev/null
    done

cp -X -- "$root/resources/FreezeCutInfo.plist.in" "$plist"
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "${build_number:-$version}" "$plist"
cp -X -- "$root/LICENSE" "$root/resources/FreezeCut.icns" "$resources/"
# The catalogs are shared with Windows and Linux. Bundle only the messages this app uses.
xcrun swift "$root/scripts/filter-macos-translations.swift" "$root/macOS/Sources" "$resources/i18n" "$root"/resources/i18n/*.json

# System permission prompts use the macOS language, independently of the in-app choice.
prompt=$(plutil -extract NSScreenCaptureUsageDescription raw -o - "$plist")
for catalog in en "$root"/resources/i18n/*.json; do
    language=$(basename -- "$catalog" .json)
    text=$prompt
    if [[ $language != en ]]; then
        text=$(plutil -extract "${prompt//./\\.}" raw -o - "$catalog") \
            || fail "Missing screen capture prompt translation in $language.json"
    fi
    strings="$resources/$language.lproj/InfoPlist.strings"
    mkdir -- "$resources/$language.lproj"
    plutil -create xml1 "$strings"
    plutil -insert NSScreenCaptureUsageDescription -string "$text" "$strings"
done

codesign --force --sign - --timestamp=none "$bundle"
codesign --verify --deep --strict "$bundle"

if [[ -e $output ]]; then
    mv -- "$output" "$work/previous.app"
fi
mv -- "$bundle" "$output"
echo "Built $output ($version${build_number:+, App Store build $build_number}, $architectures)"
