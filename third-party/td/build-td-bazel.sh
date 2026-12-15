#!/bin/sh

set -e
set -x

ARCH="$1"

SOURCE_DIR="$2"
BUILD_DIR=$(echo "$(cd "$(dirname "$3")"; pwd -P)/$(basename "$3")")
OPENSSL_DIR="$4"

# Bazel genrules use a restricted PATH. Avoid unbounded make parallelism
# when sysctl is unavailable, and cap nested compilation on CI runners.
JOBS="$(/usr/sbin/sysctl -n hw.ncpu 2>/dev/null || printf '2\n')"
case "$JOBS" in ''|*[!0-9]*|0) JOBS=2 ;; esac
if [ "$JOBS" -gt 4 ]; then JOBS=4; fi

# TDLib discovers optional ccache using CMake's search paths but invokes it
# by name, which can fail inside the genrule. Bazel still caches its outputs.
openssl_crypto_library="${OPENSSL_DIR}/lib/libcrypto.a"
options=""
options="$options -DOPENSSL_FOUND=1"
options="$options -DOPENSSL_CRYPTO_LIBRARY=${openssl_crypto_library}"
options="$options -DOPENSSL_INCLUDE_DIR=${OPENSSL_DIR}/src/include"
options="$options -DCMAKE_BUILD_TYPE=Release"
options="$options -DIOS_DEPLOYMENT_TARGET=13.0"

cd "$BUILD_DIR"

# Generate source files
mkdir native-build
cd native-build
cmake -DCCACHE_FOUND:BOOL=OFF -DTD_GENERATE_SOURCE_FILES=ON ../td
cmake --build . --parallel "$JOBS"
cd ..

if [ "$ARCH" = "arm64" ]; then
  IOS_SYSROOT="$(xcrun --sdk iphoneos --show-sdk-path)"
  export CFLAGS="-arch arm64 --target=arm64-apple-ios13.0 -miphoneos-version-min=13.0 -w"
elif [ "$ARCH" = "sim_arm64" ]; then
  IOS_SYSROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)"
  export CFLAGS="-arch arm64 --target=arm64-apple-ios13.0-simulator -miphonesimulator-version-min=13.0 -w"
elif [ "$ARCH" = "macos_arm64" ]; then
  IOS_SYSROOT="$(xcrun --sdk macosx --show-sdk-path)"
  export CFLAGS="-arch arm64 --target=arm64-apple-macosx14.0 -mmacosx-version-min=14.0 -w"
else
  echo "Unsupported architecture $ARCH"
  exit 1
fi
export CXXFLAGS="$CFLAGS"

# Common build steps
mkdir build
cd build

touch toolchain.cmake
echo "set(CMAKE_SYSTEM_NAME Darwin)" >> toolchain.cmake
echo "set(CMAKE_SYSTEM_PROCESSOR aarch64)" >> toolchain.cmake
echo "set(CMAKE_C_COMPILER $(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang)" >> toolchain.cmake

cmake -G"Unix Makefiles" -DCCACHE_FOUND:BOOL=OFF -DCMAKE_TOOLCHAIN_FILE=toolchain.cmake "-DCMAKE_OSX_SYSROOT=$IOS_SYSROOT" ../td $options
cmake --build . --target tde2e --parallel "$JOBS"
