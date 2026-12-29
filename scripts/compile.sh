#!/bin/sh
# Work around a duplicate SwiftBridging declaration on some upgraded Apple CLT
# installations. The temporary overlay affects this compiler invocation only.
set -eu
mkdir -p .build/modules
inc="$(xcode-select -p)/usr/include/swift"
if [ -f "$inc/bridging.modulemap" ] && [ -f "$inc/module.modulemap" ] &&
    grep -q '^module SwiftBridging ' "$inc/bridging.modulemap" &&
    [ "$(sed '/^\/\//d' "$inc/module.modulemap")" = "$(sed '/^\/\//d' "$inc/bridging.modulemap")" ]; then
    tmp=$(mktemp -d /tmp/iphone-archive-build.XXXXXXXX)
    trap 'rm -f "$tmp/empty.map" "$tmp/overlay.json"; rmdir "$tmp"' EXIT
    : > "$tmp/empty.map"
    printf '{"version":0,"roots":[{"type":"file","name":"%s/module.modulemap","external-contents":"%s/empty.map"}]}' "$inc" "$tmp" > "$tmp/overlay.json"
    set -- -vfsoverlay "$tmp/overlay.json" -Xcc -ivfsoverlay -Xcc "$tmp/overlay.json" "$@"
fi
xcrun swiftc -swift-version 5 -module-cache-path "$PWD/.build/modules" "$@"
