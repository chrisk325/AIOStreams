#!/usr/bin/env bash
# Cross-compiles Node for one Android ABI into $OUT/libaiostreams_node.so: a PIE
# executable named like a library so the package manager installs it where an
# app may run it. Usage: ABI=arm64-v8a NODE_VERSION=24.x.y OUT=dir build-node-android.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/android-env.sh"
: "${NODE_VERSION:?set NODE_VERSION, such as 24.22.3}"
OUT="${OUT:-$PWD/out/$ABI}"
WORK="${WORK:-$PWD/work/node-$NODE_VERSION-$ABI}"
mkdir -p "$OUT" "$WORK"

if [ ! -f "$WORK/src/configure" ]; then
  curl -fsSLo "$WORK/node.tar.xz" "https://nodejs.org/dist/v$NODE_VERSION/node-v$NODE_VERSION.tar.xz"
  curl -fsSLo "$WORK/SHASUMS256.txt" "https://nodejs.org/dist/v$NODE_VERSION/SHASUMS256.txt"
  (cd "$WORK" && grep " node-v$NODE_VERSION.tar.xz\$" SHASUMS256.txt | sed "s/node-v$NODE_VERSION.tar.xz/node.tar.xz/" | sha256sum -c -)
  mkdir -p "$WORK/src"
  tar -xJf "$WORK/node.tar.xz" -C "$WORK/src" --strip-components=1
fi

cd "$WORK/src"
# Node's zlib finds ARM CRC32/PMULL on Android through the NDK's cpufeatures
# library, which its build never links (undefined android_getCpuFeatures).
# Bionic has getauxval, so take zlib's Linux route instead.
sed -i "s/'ARMV8_OS_ANDROID'/'ARMV8_OS_LINUX'/g" deps/zlib/zlib.gyp
# The 32-bit builds compile V8's int64 lowering for the build machine too. It
# calls a member template through a dependent object without `template`, which
# clang accepts and GCC 14 rejects.
sed -i 's/__ Tuple<Word32, Word32>(/__ template Tuple<Word32, Word32>(/' \
  deps/v8/src/compiler/turboshaft/int64-lowering-reducer.h
# V8's host tools (mksnapshot) see a Linux compiler and expect the wasm trap
# handler, but gyp picks its sources by the build's OS, Android, and leaves them
# out. Android gets no trap handler in V8 anyway: the host tools go without too.
grep -q V8_NO_TRAP_HANDLER deps/v8/src/trap-handler/trap-handler.h ||
  sed -i 's/^#if V8_HOST_ARCH_X64 && V8_TARGET_ARCH_X64 &&/#if defined(V8_NO_TRAP_HANDLER)\n#define V8_TRAP_HANDLER_SUPPORTED false\n#elif V8_HOST_ARCH_X64 \&\& V8_TARGET_ARCH_X64 \&\&/' \
    deps/v8/src/trap-handler/trap-handler.h
# Node's own Android setup (android_configure.py) configures for the NDK; the
# same compilers must reach make, and libc++ is linked in, not shipped beside it.
export CC="$CLANG" CXX="$CLANG++" AR="$TOOLCHAIN/bin/llvm-ar" RANLIB="$TOOLCHAIN/bin/llvm-ranlib"
# GCC 14 makes -Wtemplate-body an error, and V8's host tools trip it (older GCCs
# ignore the -Wno- flag).
export CC_host="gcc -DV8_NO_TRAP_HANDLER" CXX_host="g++ -Wno-template-body -DV8_NO_TRAP_HANDLER" AR_host="ar"
export LDFLAGS="-static-libstdc++"
if [ "$NODE_ARCH" = arm ]; then
  # V8's snapshot tools run on the build machine at the target's pointer width.
  export CC_host="gcc -m32 -DV8_NO_TRAP_HANDLER" CXX_host="g++ -m32 -Wno-template-body -DV8_NO_TRAP_HANDLER" LINK_host="g++ -m32"
fi
export GYP_DEFINES="target_arch=$NODE_ARCH v8_target_arch=$NODE_ARCH android_target_arch=$NODE_ARCH host_os=linux OS=android android_ndk_path=$ANDROID_NDK_HOME"
./configure \
  --dest-cpu="$NODE_ARCH" \
  --dest-os=android \
  --cross-compiling \
  --openssl-no-asm \
  --with-intl=full-icu \
  --without-npm \
  --without-corepack \
  --without-inspector
make -j"$(nproc)" node

"$STRIP" --strip-unneeded -o "$OUT/libaiostreams_node.so" out/Release/node
check_needed "$OUT/libaiostreams_node.so"
ls -l "$OUT/libaiostreams_node.so"
