#!/bin/zsh
set -eu

cd -- "${0:A:h:h}"

adhoc=false
if [[ "${1:-}" == "--adhoc" ]]; then
    adhoc=true
fi

identity=${BILIDROPWATCH_SIGN_IDENTITY:-Apple Development}
if [[ "$adhoc" == true ]]; then
    identity="-"
fi

configuration=${BILIDROPWATCH_CONFIGURATION:-Release}
derived_data=${BILIDROPWATCH_DERIVED_DATA:-DerivedData}
app=$derived_data/Build/Products/$configuration/BiLiDropWatch.app

xcodegen generate
xcodebuild -project BiLiDropWatch.xcodeproj -scheme BiLiDropWatch -configuration "$configuration" \
    -derivedDataPath "$derived_data" ENABLE_DEBUG_DYLIB=NO build

codesign --force --sign "$identity" --timestamp=none "$app"

if [[ "$identity" != "-" ]]; then
    team=$(codesign --display --verbose=4 "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
    if [[ ! "$team" =~ '^[A-Z0-9]{10}$' ]]; then
        print -u2 "The signing identity must belong to an Apple developer team (or pass --adhoc for unsigned local builds)."
        exit 1
    fi
fi

codesign --verify --strict "$app"
