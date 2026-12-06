#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

command=${1:-}
fixture=
existing_bundle=

running_gui() {
    /bin/ps -axo pid=,comm= | /usr/bin/awk '/\.app\/Contents\/MacOS\/Notes Dev$/' |
        while IFS= read -r process; do
            pid=$(printf '%s\n' "$process" | /usr/bin/awk '{print $1}')
            case "$(/bin/ps -p "$pid" -o args=)" in
                ""|*"Notes Dev --check-dev-library"*|*"Notes Dev --seed-dev-library"*|*"Notes Dev --reset-dev-library"*|*"Notes Dev --update-dev-library"*) continue ;;
            esac
            printf '%s\n' "$process"
        done
}

if [ "$command" = app ]; then
    shift
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --fixture) fixture=${2:?Specify a Notes Dev fixture directory name.}; shift ;;
            --bundle) existing_bundle=${2:?Specify a signed Notes Dev bundle.}; shift ;;
            --modern-file-transcription) ;; # The current policy already selects the on-device engine.
            *) echo "Unknown Notes Dev launch option: $1" >&2; exit 2 ;;
        esac
        shift
    done

    running=$(running_gui)
    if [ -n "$running" ]; then
        if [ "$(printf '%s\n' "$running" | wc -l | tr -d ' ')" -ne 1 ]; then
            printf 'Multiple Notes Dev instances already exist. Inspect these before switching:\n%s\n' "$running" >&2
            exit 1
        fi
        pid=$(printf '%s\n' "$running" | /usr/bin/awk '{print $1}')
        executable=$(printf '%s\n' "$running" | /usr/bin/sed 's/^[[:space:]]*[0-9][0-9]*[[:space:]]*//')
        printf 'Activating Notes Dev PID %s at %s. The requested build and fixture were not switched.\n' "$pid" "$executable"
        /usr/sbin/lsof -a -p "$pid" -Fn 2>/dev/null | /usr/bin/sed -n 's/^n\(.*\/notes\.sqlite\)$/Open database: \1/p'
        exec /usr/bin/open -a "${executable%/Contents/MacOS/Notes Dev}"
    fi

fi

build() {
    xcodebuild -project macos/Notes.xcodeproj -scheme "Notes Dev" \
        -destination 'platform=macOS' -derivedDataPath "$derived" "$@"
}

case "$command" in
    app|seed|reset|update)
        if [ -n "$existing_bundle" ]; then
            app=$(cd "$existing_bundle" && pwd -P)
        else
            # Keep each build from replacing an executable another instance may have mapped.
            mkdir -p "$PWD/macos/.derived"
            derived=$(mktemp -d "$PWD/macos/.derived/dev-launch.XXXXXX")
            app="$derived/Build/Products/Development/Notes Dev.app"
            build build
        fi
        binary="$app/Contents/MacOS/Notes Dev"
        [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")" = com.pythonidaer.notes.swift.dev ]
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

case "$command" in
    app)
        set --
        if [ -n "$fixture" ]; then set -- --dev-fixture "$fixture"; fi
        printf 'Requesting signed Notes Dev bundle %s\n' "$app"
        checked=$("$binary" --check-dev-library "$@")
        if [ -n "$fixture" ]; then
            case "$checked" in
                "Notes Dev database: "*"/Library/Application Support/$fixture/fixture/notes.sqlite") ;;
                *) echo 'This bundle did not confirm the requested Notes Dev fixture.' >&2; exit 1 ;;
            esac
        fi
        printf '%s\n' "$checked"
        if [ "$#" -eq 0 ]; then /usr/bin/open -n -a "$app"
        else /usr/bin/open -n -a "$app" --args "$@"; fi
        ;;
    seed) "$binary" --seed-dev-library ;;
    update) "$binary" --update-dev-library ;;
    reset) "$binary" --reset-dev-library ;;
esac
