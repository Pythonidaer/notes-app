#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

command=${1:-}
fixture=
existing_bundle=
review_only=no

running_gui() {
    /bin/ps -axo pid=,comm= | /usr/bin/awk '/\.app\/Contents\/MacOS\/Notes Dev$/' |
        while IFS= read -r process; do
            pid=$(printf '%s\n' "$process" | /usr/bin/awk '{print $1}')
            args=$(/bin/ps -p "$pid" -o args=)
            case "$args" in
                ""|*"Notes Dev --check-dev-library"*|*"Notes Dev --seed-dev-library"*|*"Notes Dev --reset-dev-library"*|*"Notes Dev --update-dev-library"*|*"Notes Dev --prepare-dev-library"*) continue ;;
                *" --review-changes "*) [ "$review_only" = yes ] || continue ;;
                *) [ "$review_only" = no ] || continue ;;
            esac
            printf '%s\n' "$process"
        done
}

case "$command" in
app|seed|prepare)
    shift
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --fixture) fixture=${2:?Specify a Notes Dev fixture directory name.}; shift ;;
            --bundle) existing_bundle=${2:?Specify a signed Notes Dev bundle.}; shift ;;
            --review-changes) echo "Open File > Review Changes in the regular Notes Dev app." >&2; exit 2 ;;
            --modern-file-transcription) [ "$command" = app ] || exit 2 ;;
            *) echo "Unknown Notes Dev option: $1" >&2; exit 2 ;;
        esac
        shift
    done
    ;;
esac

if [ "$review_only" = yes ]; then
    if [ -z "$fixture" ] || [ -z "$existing_bundle" ]; then
        echo "Review Changes requires an explicit signed bundle and disposable fixture." >&2
        exit 2
    fi
fi

open_database_for_pid() {
    /usr/sbin/lsof -a -p "$1" -Fn 2>/dev/null | sed -n 's/^n\(.*\/notes\.sqlite\)$/\1/p' | sort -u
}

running=$(running_gui)
if [ "$command" = app ] && [ -n "$running" ]; then
    if [ "$(printf '%s\n' "$running" | wc -l | tr -d ' ')" -ne 1 ]; then
        echo "Multiple Notes Dev instances exist. Inspect them before switching." >&2
        exit 1
    fi
    executable=$(printf '%s\n' "$running" | sed 's/^[[:space:]]*[0-9][0-9]*[[:space:]]*//')
    running_bundle=${executable%/Contents/MacOS/Notes Dev}
    if [ -n "$existing_bundle" ]; then
        requested_bundle=$(cd "$existing_bundle" && pwd -P)
        if [ "$requested_bundle" != "$running_bundle" ]; then
            printf 'Notes Dev bundle mismatch. Running: %s\nRequested: %s\nQuit normally before switching.\n' \
                "$running_bundle" "$requested_bundle" >&2
            exit 1
        fi
    fi
    existing_bundle=$running_bundle
fi

build() {
    xcodebuild -project macos/Notes.xcodeproj -scheme "Notes Dev" \
        -destination 'platform=macOS' -derivedDataPath "$derived" "$@"
}

case "$command" in
    app|seed|reset|update|prepare)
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
                    "com.apple.security.network.client", "com.apple.security.network.server", "com.apple.security.files.user-selected.read-only"];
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
        if [ "$review_only" = yes ] && [ -n "$running" ]; then
            # The review window holds an exclusive lock on the already validated fixture.
            pid=$(printf '%s\n' "$running" | awk '{print $1}')
            database=$(open_database_for_pid "$pid")
        else
            checked=$("$binary" --check-dev-library "$@")
            database=${checked#Notes Dev database: }
        fi
        case "$database" in
            /*/Library/Containers/com.pythonidaer.notes.swift.dev/Data/Library/Application\ Support/*/fixture/notes.sqlite) ;;
            *) echo "Notes Dev did not report a validated sandbox database." >&2; exit 1 ;;
        esac
        if [ -n "$fixture" ]; then
            case "$database" in
                */Library/Application\ Support/"$fixture"/fixture/notes.sqlite) ;;
                *) echo "Notes Dev did not confirm the requested fixture." >&2; exit 1 ;;
            esac
        fi

        if [ -z "$running" ]; then
            if [ "$review_only" = yes ]; then
                regular=$(review_only=no running_gui)
                if [ -n "$regular" ]; then
                    regular_pid=$(printf '%s\n' "$regular" | awk 'NR == 1 { print $1 }')
                    if [ "$(open_database_for_pid "$regular_pid")" = "$database" ]; then
                        echo "Choose a different fixture for the standalone review window." >&2
                        exit 1
                    fi
                fi
                /usr/bin/open -n -a "$app" --args --review-changes "$@"
            elif [ "$#" -eq 0 ]; then
                /usr/bin/open -n -a "$app"
            else
                /usr/bin/open -n -a "$app" --args "$@"
            fi
        fi
        attempts=0
        while [ "$attempts" -lt 40 ]; do
            current=$(running_gui)
            case "$current" in
                *'
'*) echo "Multiple Notes Dev instances exist." >&2; exit 1 ;;
            esac
            if [ -n "$current" ]; then
                current_binary=$(printf '%s\n' "$current" | sed 's/^[[:space:]]*[0-9][0-9]*[[:space:]]*//')
                [ "$current_binary" = "$binary" ] || {
                    printf 'Notes Dev executable mismatch. Running: %s\nRequested: %s\n' "$current_binary" "$binary" >&2
                    exit 1
                }
                pid=$(printf '%s\n' "$current" | awk '{print $1}')
                mapped_inode=$(/usr/sbin/lsof -a -p "$pid" -d txt -Fin 2>/dev/null |
                    awk -v path="n$binary" '/^i/ { inode = substr($0, 2) } $0 == path { print inode; exit }')
                if [ -z "$mapped_inode" ] || [ "$mapped_inode" != "$(/usr/bin/stat -f '%i' "$binary")" ]; then
                    echo "Notes Dev mapped executable differs from the signed bundle on disk. Quit normally before relaunching." >&2
                    exit 1
                fi
                open_database=$(open_database_for_pid "$pid")
                if [ -n "$open_database" ]; then
                    [ "$open_database" = "$database" ] || {
                        printf 'Notes Dev fixture mismatch. Open: %s\nRequested: %s\nQuit normally before switching.\n' "$open_database" "$database" >&2
                        exit 1
                    }
                    printf 'Verified Notes Dev PID %s\nExecutable: %s\nOpen database: %s\n' "$pid" "$binary" "$database"
                    if [ "$review_only" = yes ]; then
                        exec /usr/bin/osascript -l JavaScript - "$pid" <<'JXA'
function run(argv) {
    ObjC.import("AppKit");
    const application = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(argv[0]));
    application.activateWithOptions(0);
}
JXA
                    fi
                    exec /usr/bin/open -a "$app"
                fi
            fi
            attempts=$((attempts + 1))
            sleep .25
        done
        echo "Notes Dev did not open the validated database. Check the app window before continuing." >&2
        exit 1
        ;;
    seed|prepare)
        set --
        if [ -n "$fixture" ]; then set -- --dev-fixture "$fixture"; fi
        "$binary" "--$command-dev-library" "$@"
        ;;
    update) "$binary" --update-dev-library ;;
    reset) "$binary" --reset-dev-library ;;
esac
