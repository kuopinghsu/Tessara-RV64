#!/bin/bash
# build.sh NAME APPLICATION [cmake options]: a Zephyr application (path below the Zephyr tree) for Tessara-RV64 -> build/zephyr/NAME.elf
# build.sh start | stop: the container with the compiler
#
# ZEPHYR_BASE: Zephyr 4.5.1
# ZVENV: Python environment with cmake, ninja, pyelftools, PyYAML, jsonschema, packaging, anytree, intelhex, semver
# ZCROSS: prefix of a RISC-V GCC with native thread-local storage, which user mode needs (riscv64-unknown-elf-gcc only emulates
#   it).  Default: riscv64-linux-gnu- in the container tessara-rv64-tools (linux/Dockerfile).
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd); Z=${ZE_OUT:-$ROOT/build/zephyr}; C=tessara_rv64_zephyr
mkdir -p "$Z"
case $1 in
  start) docker inspect $C > /dev/null 2>&1 || docker run -d --rm --network none --memory 2g --name $C -v "${TESSARA_HOST_ROOT:-$ROOT}:$ROOT" --entrypoint sleep tessara-rv64-tools 86400 > /dev/null
         mkdir -p "$Z/cross"
         for t in gcc cpp ld ld.bfd ar as nm objcopy objdump ranlib readelf strip size gcov; do
           printf '#!/bin/sh\nexec docker exec -i -w "$PWD" %s riscv64-linux-gnu-%s "$@"\n' $C $t > "$Z/cross/riscv64-linux-gnu-$t"
         done
         chmod +x "$Z"/cross/*; exit 0 ;;
  stop)  docker rm -f $C > /dev/null 2>&1 || true; exit 0 ;;
esac
export ZEPHYR_BASE=${ZEPHYR_BASE:-$ROOT/build/dl/zephyr} ZEPHYR_TOOLCHAIN_VARIANT=cross-compile
export CROSS_COMPILE=${ZCROSS:-$Z/cross/riscv64-linux-gnu-}
ZVENV=${ZVENV:-$Z/venv}; export PATH=$ZVENV/bin:$PATH
name=$1; app=$2; shift 2; out=$Z/$name
{ cmake -GNinja -S "$ZEPHYR_BASE/$app" -B "$out" -DBOARD=tessara_rv64 -DBOARD_ROOT="$ROOT/sw/zephyr" -DPython3_EXECUTABLE="$ZVENV/bin/python" \
    -DUSER_CACHE_DIR="$Z/cache" "$@" && ninja -C "$out" ${JOBS:+-j$JOBS}; } > "$out.log" 2>&1 \
  || { echo "$name: build failed, see $out.log"; grep -E "error:|Error |undefined" "$out.log" | cut -c1-300 | head -5; exit 1; }
cp "$out/zephyr/zephyr.elf" "$out.elf"
