#!/usr/bin/env bash
set -euo pipefail

# Xcode may have the xcrun shim but not the downloadable Metal compiler.
# Compile and link a tiny iOS shader instead of only checking its path.
probe_dir="$(mktemp -d)"
trap 'rm -rf "$probe_dir"' EXIT
cat > "$probe_dir/probe.metal" <<'METAL'
#include <metal_stdlib>
using namespace metal;
kernel void sg_probe(device uint *output [[buffer(0)]], uint index [[thread_position_in_grid]]) {
    output[index] = index;
}
METAL

probe() {
    rm -f "$probe_dir/probe.air" "$probe_dir/probe.metallib"
    xcrun --sdk iphoneos metal -c -target air64-apple-ios15.0 -o "$probe_dir/probe.air" "$probe_dir/probe.metal" &&
        xcrun --sdk iphoneos metallib "$probe_dir/probe.air" -o "$probe_dir/probe.metallib" &&
        test -s "$probe_dir/probe.metallib"
}

if ! probe; then
    echo 'Metal compiler probe failed; installing the Xcode Metal Toolchain.'
    xcodebuild -downloadComponent MetalToolchain
    xcrun --kill-cache
    if ! probe; then
        echo 'Metal compiler probe still failing after installation; stop before Bazel build.' >&2
        exit 1
    fi
fi
echo 'PASS: iOS Metal compiler and linker smoke test.'
