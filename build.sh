#!/bin/sh
set -eu
cd "$(dirname "$0")"
stage=$(mktemp -d "${TMPDIR:-/tmp}/lidswitch-build.XXXXXX")
bundle="$stage/Крышка.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$stage/swift-module-cache"
swiftc=$(xcrun --find swiftc)
sdk=$(xcrun --sdk macosx --show-sdk-path)
"$swiftc" -swift-version 5 -O -target arm64-apple-macosx13.0 \
    -sdk "$sdk" -module-cache-path "$stage/swift-module-cache" \
    -framework AppKit -framework ServiceManagement main.swift -o "$bundle/Contents/MacOS/LidSwitch"
/usr/bin/python3 - "$bundle" <<'PY'
import plistlib, pathlib, sys
bundle = pathlib.Path(sys.argv[1])
data = {
    'CFBundleIdentifier': 'local.moskvin.LidSwitch',
    'CFBundleName': 'Крышка',
    'CFBundleDisplayName': 'Крышка',
    'CFBundleExecutable': 'LidSwitch',
    'CFBundlePackageType': 'APPL',
    'CFBundleShortVersionString': '1.2',
    'CFBundleVersion': '3',
    'LSMinimumSystemVersion': '13.0',
    'LSUIElement': True,
    'NSHighResolutionCapable': True,
    'CFBundleIconFile': 'LidSwitch',
    'NSHumanReadableCopyright': 'Created locally for this Mac.',
}
(bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps(data))
PY
"$swiftc" -swift-version 5 -sdk "$sdk" \
    -module-cache-path "$stage/swift-module-cache" \
    -framework AppKit icon.swift -o "$stage/make-lidswitch-icon"
mkdir -p "$stage/LidSwitch.iconset"
"$stage/make-lidswitch-icon" "$stage/LidSwitch.iconset"
/usr/bin/python3 - "$stage/LidSwitch.iconset" "$bundle/Contents/Resources/LidSwitch.icns" <<'PY'
import pathlib, struct, sys
source, destination = map(pathlib.Path, sys.argv[1:])
chunks = []
for kind, name in [('ic07', '128x128'), ('ic08', '256x256'), ('ic09', '512x512'),
                   ('ic10', '512x512@2x'), ('ic11', '16x16@2x'),
                   ('ic12', '32x32@2x'), ('ic13', '128x128@2x'), ('ic14', '256x256@2x')]:
    payload = (source / ('icon_' + name + '.png')).read_bytes()
    chunks.append(kind.encode('ascii') + struct.pack('>I', len(payload) + 8) + payload)
body = b''.join(chunks)
destination.write_bytes(b'icns' + struct.pack('>I', len(body) + 8) + body)
PY
/usr/bin/xattr -dr com.apple.FinderInfo "$bundle" 2>/dev/null || true
/usr/bin/xattr -dr com.apple.ResourceFork "$bundle" 2>/dev/null || true
/usr/bin/codesign --force --sign - --identifier local.moskvin.LidSwitch "$bundle"
/usr/bin/codesign --verify --deep --strict "$bundle"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
"$bundle/Contents/MacOS/LidSwitch" --self-test

printf "%s\n" "$bundle"
