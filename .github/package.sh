#!/usr/bin/env bash
# Package the native build from zig-out. Run from the repository root.
set -euo pipefail

version=$(sed -nE 's/^[[:space:]]*\.version = "([^"]+)",$/\1/p' build.zig.zon)
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Expected a numeric major.minor.patch in build.zig.zon" >&2
    exit 1
fi
if [[ "${GITHUB_REF_TYPE:-}" == tag && "${GITHUB_REF_NAME:-}" != "v$version" ]]; then
    echo "Tag does not match package version v$version" >&2
    exit 1
fi

demo=zig-out/bin/heil-demo
if [[ "$TARGET" == windows-* ]]; then demo+=.exe; fi
actual=$("$demo" --target)
if [[ "$actual" != "$TARGET" ]]; then
    echo "Expected $TARGET but the executable reports $actual" >&2
    exit 1
fi
"$demo" --plain --ascii --width=40
"$demo" --report --live --plain

name="heil-$version-$TARGET"
mkdir -p dist "stage/$name/bin"
cp "$demo" "stage/$name/bin/"
cp -R build.zig build.zig.zon src examples docs LICENSE README.md "stage/$name/"
if [[ "$TARGET" == windows-* ]]; then
    export PACKAGE_NAME="$name"
    pwsh -NoProfile -NonInteractive -Command \
        'Compress-Archive -Path "stage/$env:PACKAGE_NAME" -DestinationPath "dist/$env:PACKAGE_NAME.zip" -ErrorAction Stop'
else
    tar -C stage -czf "dist/$name.tar.gz" "$name"
fi
