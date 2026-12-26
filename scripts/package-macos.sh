#!/bin/bash
set -euo pipefail

if [[ $# != 2 || "$2" != *.dmg ]]; then
    echo "Usage: bash scripts/package-macos.sh <build-directory> <output.dmg>" >&2
    exit 2
fi

build_dir=$(cd -- "$1" && pwd -P)
if [[ ! -d "$build_dir/FreezeCut.app" ]]; then
    echo "Build FreezeCut.app first: bash scripts/build-macos.sh $1" >&2
    exit 1
fi
mkdir -p -- "$(dirname -- "$2")"
output_dir=$(cd -- "$(dirname -- "$2")" && pwd -P)
output="$output_dir/$(basename -- "$2")"
if [[ -e "$output" || -L "$output" ]]; then
    echo "Output already exists: $output" >&2
    exit 1
fi

work=$(mktemp -d "$output_dir/.freezecut-package.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
stage="$work/stage"
bundle="$stage/FreezeCut.app"
executable="$bundle/Contents/MacOS/FreezeCut"
mkdir -- "$stage"
ditto "$build_dir/FreezeCut.app" "$bundle"

architectures=$(lipo -archs "$executable")
codesign --verify --deep --strict "$bundle"
if [[ " $architectures " == *" $(uname -m) "* ]]; then
    "$executable" --version
else
    echo "Built for $architectures. Runtime smoke test requires that architecture."
fi

ln -s /Applications "$stage/Applications"
image="$work/FreezeCut.dmg"
for attempt in 1 2 3; do
    if hdiutil create -fs HFS+ -format UDZO -volname FreezeCut -srcfolder "$stage" "$image" >"$work/create.log" 2>&1; then
        cat "$work/create.log"
        break
    fi
    cat "$work/create.log" >&2
    if [[ "$attempt" == 3 ]] || ! grep -q 'Resource busy' "$work/create.log"; then
        exit 1
    fi
    rm -f -- "$image"
    sleep "$((attempt * 3))"
done
hdiutil verify "$image"
ln -- "$image" "$output"
echo "Created $output"
