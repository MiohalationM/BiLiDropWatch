#!/bin/zsh
set -euo pipefail

cd -- "$(cd -- "$(dirname -- "$0")/.." && pwd)"

adhoc=false
for arg in "$@"; do
    case "$arg" in
        --adhoc)
            adhoc=true
            ;;
        *)
            printf '%s\n' "Unknown option: $arg (supported: --adhoc)" >&2
            exit 1
            ;;
    esac
done

identity=${BILIDROPWATCH_SIGN_IDENTITY:-Apple Development}
if [[ "$adhoc" == true ]]; then
    identity="-"
fi

configuration=${BILIDROPWATCH_CONFIGURATION:-Release}
derived_data=${BILIDROPWATCH_DERIVED_DATA:-DerivedData}
app=$derived_data/Build/Products/$configuration/BiLiDropWatch.app

sign_app_bundle() {
    local app_path="$1"
    local sign_identity="$2"
    local main_exec
    main_exec=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$app_path/Contents/Info.plist" 2>/dev/null || printf '%s' "BiLiDropWatch")

    if [[ -d "$app_path/Contents/Frameworks" ]]; then
        while IFS= read -r -d '' bin; do
            local desc
            desc=$(file -b "$bin")
            if [[ "$desc" == *Mach-O* ]]; then
                codesign --force --options runtime --sign "$sign_identity" --timestamp=none "$bin"
            fi
        done < <(find "$app_path/Contents/Frameworks" -type f \( -name "*.dylib" -o -perm +111 \) -print0)

        while IFS= read -r -d '' nested; do
            codesign --force --options runtime --sign "$sign_identity" --timestamp=none "$nested"
        done < <(find "$app_path/Contents/Frameworks" -depth \( -name "*.framework" -o -name "*.xpc" -o -name "*.app" \) -print0)
    fi

    if [[ -d "$app_path/Contents/MacOS" ]]; then
        while IFS= read -r -d '' bin; do
            if [[ "$(basename -- "$bin")" != "$main_exec" ]]; then
                local desc
                desc=$(file -b "$bin")
                if [[ "$desc" == *Mach-O* ]]; then
                    codesign --force --options runtime --sign "$sign_identity" --timestamp=none "$bin"
                fi
            fi
        done < <(find "$app_path/Contents/MacOS" -maxdepth 1 -type f -perm +111 -print0)
    fi

    codesign --force --options runtime --sign "$sign_identity" --timestamp=none "$app_path"
}

xcodegen generate
xcodebuild -project BiLiDropWatch.xcodeproj -scheme BiLiDropWatch -configuration "$configuration" \
    -derivedDataPath "$derived_data" ENABLE_DEBUG_DYLIB=NO build

sign_app_bundle "$app" "$identity"

details=$(codesign --display --verbose=4 "$app" 2>&1)
if ! grep -qE '^CodeDirectory .*flags=.*runtime' <<< "$details"; then
    printf '%s\n' "Expected Hardened Runtime flag on signed app." >&2
    exit 1
fi

if [[ "$identity" != "-" ]]; then
    team=$(sed -n 's/^TeamIdentifier=//p' <<< "$details")
    team_pattern='^[A-Z0-9]{10}$'
    if [[ ! "$team" =~ $team_pattern ]]; then
        printf '%s\n' "The signing identity must belong to an Apple developer team (or pass --adhoc for unsigned local builds)." >&2
        exit 1
    fi
fi

codesign --verify --strict "$app"
