#!/bin/zsh
set -euo pipefail

cd -- "$(cd -- "$(dirname -- "$0")/.." && pwd)"

skip_tests=false
for arg in "$@"; do
    case "$arg" in
        --skip-tests)
            skip_tests=true
            ;;
        *)
            printf '%s\n' "Unknown option: $arg (supported: --skip-tests)" >&2
            exit 1
            ;;
    esac
done

# Verify version consistency across project.yml, AppMetadata fallback, and git tag (when tagged).
project_version=$(sed -nE '/^[[:space:]]*MARKETING_VERSION:/{ s/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"?([^"[:space:]]+)"?[[:space:]]*$/\1/p; q; }' project.yml)
project_build=$(sed -nE '/^[[:space:]]*CURRENT_PROJECT_VERSION:/{ s/^[[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*"?([^"[:space:]]+)"?[[:space:]]*$/\1/p; q; }' project.yml)
metadata_version=$(awk '/static var currentVersion/,/}/ { if (match($0, /\?\?[[:space:]]*"[^"]+"/)) { s = substr($0, RSTART, RLENGTH); gsub(/^\?\?[[:space:]]*"|"$/, "", s); print s; exit } }' App/AppMetadata.swift)
metadata_build=$(awk '/static var currentBuild/,/}/ { if (match($0, /\?\?[[:space:]]*"[^"]+"/)) { s = substr($0, RSTART, RLENGTH); gsub(/^\?\?[[:space:]]*"|"$/, "", s); print s; exit } }' App/AppMetadata.swift)

if [[ -z "$project_version" || -z "$project_build" ]]; then
    printf '%s\n' "Failed to parse MARKETING_VERSION / CURRENT_PROJECT_VERSION from project.yml." >&2
    exit 1
fi
if [[ -n "$metadata_version" && "$project_version" != "$metadata_version" ]]; then
    printf '%s\n' "Version mismatch: project.yml MARKETING_VERSION ($project_version) != App/AppMetadata.swift ($metadata_version)." >&2
    exit 1
fi
if [[ -n "$metadata_build" && "$project_build" != "$metadata_build" ]]; then
    printf '%s\n' "Build mismatch: project.yml CURRENT_PROJECT_VERSION ($project_build) != App/AppMetadata.swift ($metadata_build)." >&2
    exit 1
fi

if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    head_tag=$(git describe --tags --exact-match 2>/dev/null || true)
    if [[ -n "$head_tag" ]]; then
        tag_version="${head_tag#v}"
        tag_version="${tag_version#V}"
        if [[ "$tag_version" != "$project_version" ]]; then
            printf '%s\n' "Version mismatch: git tag '$head_tag' != project.yml MARKETING_VERSION ($project_version)." >&2
            exit 1
        fi
    fi
fi

if [[ "$skip_tests" == false ]]; then
    swift test --package-path Core
fi

BUILD_ROOT=""
staging=""
cleanup() {
    if [[ -n "$BUILD_ROOT" ]]; then
        rm -rf "$BUILD_ROOT"
    fi
    if [[ -n "$staging" ]]; then
        rm -rf "$staging"
    fi
}
trap cleanup EXIT

if [[ -n "${BILIDROPWATCH_RELEASE_DERIVED_DATA:-}" ]]; then
    derived_data="$BILIDROPWATCH_RELEASE_DERIVED_DATA"
else
    BUILD_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/bilidropwatch-release-build.XXXXXX")
    derived_data="$BUILD_ROOT/DerivedData"
fi
app=$derived_data/Build/Products/Release/BiLiDropWatch.app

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
xcodebuild -project BiLiDropWatch.xcodeproj -scheme BiLiDropWatch -configuration Release \
    -arch arm64 -derivedDataPath "$derived_data" ENABLE_DEBUG_DYLIB=NO build

# Ad-hoc signature with Hardened Runtime: no personal Apple ID / certificate metadata ends up in the public build.
sign_app_bundle "$app" "-"
codesign --verify --strict "$app"

details=$(codesign --display --verbose=2 "$app" 2>&1)
if ! grep -q "Signature=adhoc" <<< "$details"; then
    printf '%s\n' "Expected an ad-hoc signature." >&2
    exit 1
fi
if ! grep -qE '^CodeDirectory .*flags=.*runtime' <<< "$details"; then
    printf '%s\n' "Expected Hardened Runtime flag on ad-hoc signature." >&2
    exit 1
fi
if grep -q "^Authority=" <<< "$details"; then
    printf '%s\n' "Build carries a personal signing authority; refusing to package." >&2
    exit 1
fi

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
if [[ "$version" != "$project_version" ]]; then
    printf '%s\n' "Built Info.plist version ($version) does not match project.yml ($project_version)." >&2
    exit 1
fi
dmg_name="BiLiDropWatch-${version}-arm64.dmg"

rm -rf dist
mkdir -p dist
staging=$(mktemp -d "${TMPDIR:-/tmp}/bilidropwatch-release-staging.XXXXXX")

ditto "$app" "$staging/BiLiDropWatch.app"
ln -s /Applications "$staging/Applications"

hdiutil create -volname "BiLiDropWatch" -srcfolder "$staging" -ov -format UDZO "dist/$dmg_name"
hdiutil verify "dist/$dmg_name"

(cd dist && shasum -a 256 "$dmg_name" > SHA256SUMS.txt)

printf 'Created dist/%s\n' "$dmg_name"
cat dist/SHA256SUMS.txt
