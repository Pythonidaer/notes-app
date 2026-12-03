#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

derived="$PWD/macos/.derived/dev"
app="$derived/Build/Products/Development/Notes Dev.app"
binary="$app/Contents/MacOS/Notes Dev"

build() {
    xcodebuild -project macos/Notes.xcodeproj -scheme "Notes Dev" \
        -destination 'platform=macOS' -derivedDataPath "$derived" "$@"
}

case "${1:-}" in
    app|seed|reset|update)
        build build
        /usr/bin/codesign --verify --strict "$app"
        /usr/bin/codesign -d --entitlements :- --xml "$app" 2>/dev/null |
            /usr/bin/plutil -convert json -o - - |
            node -e 'const actual = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
                const allowed = ["com.apple.security.app-sandbox", "com.apple.security.device.microphone",
                    "com.apple.security.network.client", "com.apple.security.files.user-selected.read-only"];
                if (Object.keys(actual).length !== allowed.length || !allowed.every(key => actual[key] === true)) {
                    throw new Error("Notes Dev refused to start with unexpected code-signing entitlements.");
                }'
        ;;
    test)
        npm run test:editor
        npm run build
        derived="$PWD/macos/.derived/dev-tests"
        build -parallel-testing-enabled NO test
        exit
        ;;
    *) exit 2 ;;
esac

case "$1" in
    app)
        "$binary" --check-dev-library
        case "${2:-}" in
            "") /usr/bin/open -a "$app" ;;
            # Compatibility spelling. Ordinary launches now use the same selection policy.
            --modern-file-transcription) /usr/bin/open -a "$app" --args --modern-file-transcription ;;
            *) echo "Unknown Notes Dev launch option: $2" >&2; exit 2 ;;
        esac
        ;;
    seed) "$binary" --seed-dev-library ;;
    update) "$binary" --update-dev-library ;;
    reset) "$binary" --reset-dev-library ;;
esac
