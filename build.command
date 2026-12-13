#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p .build
FLAGS=(-target "$(uname -m)-apple-macosx14.0" -warnings-as-errors)
# Some Command Line Tools installs contain two declarations of SwiftBridging.
# Mask the duplicate for this compiler invocation only.
INC="$(xcode-select -p)/usr/include/swift"
if [[ -f "$INC/bridging.modulemap" && -f "$INC/module.modulemap" ]] && grep -q "module SwiftBridging" "$INC/module.modulemap" && grep -q "module SwiftBridging" "$INC/bridging.modulemap"; then
    touch .build/empty
    printf '{"version":0,"roots":[{"type":"file","name":"%s/bridging.modulemap","external-contents":"%s/.build/empty"}]}\n' "$INC" "$PWD" > .build/swift-overlay.json
    FLAGS+=(-vfsoverlay "$PWD/.build/swift-overlay.json" -Xcc -ivfsoverlay -Xcc "$PWD/.build/swift-overlay.json")
fi
if [[ "${1:-}" == "test" ]]; then
    swiftc "${FLAGS[@]}" Sources/{Workspace,LocalWriter,ModelWriter,XReader}.swift Tests/*.swift -o .build/test-shiju
    .build/test-shiju
    exit 0
fi
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/shiju-build.XXXXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/拾句.app"
mkdir -p .build/Shiju.iconset "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc "${FLAGS[@]}" Sources/*.swift -o .build/Shiju
swiftc "${FLAGS[@]}" Build/Icon.swift -o .build/makeIcon
.build/makeIcon
iconutil -c icns .build/Shiju.iconset -o "$APP/Contents/Resources/Shiju.icns"
cp Build/Info.plist "$APP/Contents/Info.plist"
cp .build/Shiju "$APP/Contents/MacOS/Shiju"
codesign -f -s - --timestamp=none "$APP"
codesign --verify --strict "$APP"
ditto "$APP" "$PWD/拾句.app"
codesign --verify "$PWD/拾句.app"
printf '编译完成  %s/拾句.app\n' "$PWD"
