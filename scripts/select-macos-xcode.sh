#!/bin/bash
set -euo pipefail

# Test the compiler itself. Local Xcode installs and GitHub runners use different bundle names.
while IFS= read -r app; do
    developer="$app/Contents/Developer"
    [[ -x "$developer/usr/bin/xcodebuild" ]] || continue
    if DEVELOPER_DIR="$developer" xcrun swift --version 2>&1 | grep -Eq 'Swift version 6\.4([. ]|$)'; then
        echo "DEVELOPER_DIR=$developer" >> "${GITHUB_ENV:?Run this step in GitHub Actions}"
        echo "Selected $app"
        exit 0
    fi
done < <(find /Applications -maxdepth 1 -type d -name 'Xcode*.app' ! -iname '*beta*' ! -iname '*candidate*' | sort -Vr)

echo '::error::FreezeCut needs Xcode with Swift 6.4.'
exit 1
