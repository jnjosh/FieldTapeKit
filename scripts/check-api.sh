#!/bin/zsh
# Checks FieldTapeKit's public API against api/FieldTapeKit.swiftinterface, the checked-in copy, so that no change to
# the public API goes unnoticed (docs/plans/mtp-routes.md, decision 8). It builds the library with library evolution,
# for macOS and for iOS, and compares the public .swiftinterface of each with the copy, leaving out the compiler's
# header lines. `package` and internal declarations aren't in it. Run it from anywhere.
#
#   ./scripts/check-api.sh           fails, showing the difference, if the public API changed
#   ./scripts/check-api.sh --update  rewrites the copy, after the owner agreed to the change
set -euo pipefail

export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode-27.2.0.app/Contents/Developer}
root=${0:A:h:h}
expected=$root/api/FieldTapeKit.swiftinterface
work=$root/.build/api
update=false
[[ ${1:-} == --update ]] && update=true

cd $root

# Builds for one platform, and writes its public interface without the `// swift-` header lines.
interface() {
    local name=$1; shift
    xcrun swift build --product FieldTapeKit --scratch-path $work/$name "$@" \
        -Xswiftc -enable-library-evolution -Xswiftc -emit-module-interface >$work/$name.log 2>&1 \
        || { cat $work/$name.log >&2; echo "The $name build failed." >&2; exit 2 }
    local built=( $work/$name/**/FieldTapeKit.swiftinterface(N) )
    (( ${#built} == 1 )) || { echo "Expected one FieldTapeKit.swiftinterface in $work/$name, found ${#built}." >&2; exit 2 }
    grep -v '^// swift-' $built[1] >$work/$name.swiftinterface
}

mkdir -p $work
interface macos
interface ios --triple arm64-apple-ios27.0 --sdk "$(xcrun --sdk iphoneos --show-sdk-path)"

if ! cmp -s $work/macos.swiftinterface $work/ios.swiftinterface; then
    diff -u --label macOS --label iOS $work/macos.swiftinterface $work/ios.swiftinterface >&2 || true
    echo "FieldTapeKit's public API differs between macOS and iOS. One copy can't check both." >&2
    exit 1
fi

if $update; then
    mkdir -p ${expected:h}
    cp $work/macos.swiftinterface $expected
    echo "Wrote ${expected#$root/}"
    exit 0
fi

if [[ ! -f $expected ]]; then
    echo "There's no ${expected#$root/}. Run ./scripts/check-api.sh --update to write it." >&2
    exit 1
fi

if ! cmp -s $expected $work/macos.swiftinterface; then
    diff -u --label ${expected#$root/} --label "this build" $expected $work/macos.swiftinterface >&2 || true
    echo "FieldTapeKit's public API changed. If the change is meant, and the owner agreed to it, run" >&2
    echo "./scripts/check-api.sh --update and commit api/FieldTapeKit.swiftinterface with it." >&2
    exit 1
fi

echo "FieldTapeKit's public API is unchanged."
