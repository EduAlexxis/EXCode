#!/bin/sh
# Builds libdarwin_runner.dylib from SwiptermKit with runner.patch applied, next to this script.
# Adapted from Swipterm's ThirdParty/SwiptermKit/build.sh (changed 2026-12-29).
set -eu

# Keep in step with the SwiptermKit version in project.yml.
version=0.2.2026123102

here=$(cd "$(dirname "$0")" && pwd)
source="$here/../../build/SwiptermKit-$version"

rm -rf "$source"
git clone --quiet --depth 1 --branch "$version" https://github.com/swipt-automation/SwiptermKit "$source"
git -C "$source" apply "$here/runner.patch"
make -s -C "$source/Darwin" SDK=iphoneos -j8 workers
cp "$source/build/iphoneos/libdarwin_runner.dylib" "$here/libdarwin_runner.dylib"
echo "Built $here/libdarwin_runner.dylib"
