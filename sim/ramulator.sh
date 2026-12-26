#!/bin/bash
# ramulator.sh RAMULATOR OUT : Ramulator 2 as one object file for sim/ramulator.cpp, without CMake and without changing its folder
#
# RAMULATOR: https://github.com/CMU-SAFARI/ramulator2 with yaml-cpp and fmt in ext/ (see README.md).  OUT gets lib.o (one file, because the
# classes register themselves), cfg/*.yaml from ramulator_cfg.py, and fix/, a header with a word that newer versions of clang ask for.
set -e
here=$(cd "$(dirname "$0")" && pwd); src=$1; out=$2
for f in src/ramulator/base/param.h ext/yaml-cpp/src/parser.cpp ext/fmt/src/format.cc; do
  [ -f "$src/$f" ] || { echo "Ramulator 2 is not complete, $src/$f is missing: see README.md, table of build/dl"; exit 1; }
done
mkdir -p "$out/obj" "$out/fix/ramulator/base"; src=$(cd "$src" && pwd); out=$(cd "$out" && pwd)
sed 's/config\[name\]\.as<T>()/config[name].template as<T>()/' "$src/src/ramulator/base/param.h" > "$out/fix/ramulator/base/param.h"
PYTHONPATH="$src/python" PYTHONDONTWRITEBYTECODE=1 python3 "$here/ramulator_cfg.py" "$out/cfg"
cd "$src"
{ find src/ramulator -name '*.cpp' ! -path '*/python/*'; ls ext/yaml-cpp/src/*.cpp ext/fmt/src/format.cc ext/fmt/src/os.cc; } |
  OUT=$out xargs -P "${JOBS:-4}" -n 1 sh -c 'c++ -std=c++20 -O2 -w -DFMT_CONSTEVAL= -DYAML_CPP_STATIC_DEFINE -I"$OUT/fix" -Isrc -Iext/yaml-cpp/include -Iext/fmt/include \
    -c "$1" -o "$OUT/obj/$(echo "$1" | tr / _).o"' sh
ld -r -o "$out/lib.o" "$out"/obj/*.o
