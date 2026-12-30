#!/bin/bash
# usage: syn/common/scripts/check.sh     Does this computer have what synthesis and layout need?  Changes nothing; exit status 1 if something is missing.
. "$(dirname "$0")/env.sh"; bad=0; T=$ROOT/syn/build/check_$$; mkdir -p "$T"; trap 'rm -rf "$T"' EXIT
yes() { echo "ok       $1"; }; note() { echo "note     $1"; }; no() { echo "MISSING  $1"; bad=1; }
has() { if [ -s "$1" ]; then yes "$2"; else no "$2: $3"; fi; }                # file, what it is, where it comes from
grep -qi microsoft /proc/version 2>/dev/null && W=" (WSL)"; [ -z "$TESSARA_WINDOWS" ] || W=" (container of make on Windows)"; echo "$SYSTEM$W $(uname -m), $PLATFORM/$MEMORY, core with ISSUE=$ISSUE"
case $ROOT$PDK$SRAM in *" "*) no "a path without spaces: $ROOT" ;; esac
case $ROOT in /mnt/[a-z]/*) note "the project is on a Windows drive: it works, but a folder inside WSL is much faster" ;; esac
if grep -q "$(printf '\r')" "$ROOT/syn/platforms/nangate45/pnr/setup.tcl" "$ROOT/rtl/files.f"; then no "Unix line ends: clone again with 'git -c core.autocrlf=input clone', the files have those of Windows"; fi
if python3 -c 'import sys; sys.exit(sys.version_info < (3, 6))' 2>/dev/null; then yes "Python $(python3 -c 'import platform; print(platform.python_version())')"; else no "python3, 3.6 or newer"; fi
if printf '#include <vector>\n#include <thread>\nint main() { std::vector<int> v(1); return v[0]; }\n' > "$T/t.cpp" && ${CXX:-c++} -std=c++17 "$T/t.cpp" -o "$T/t" 2> /dev/null && "$T/t"; then yes "C++ compiler ${CXX:-c++}"
else no "a C++17 compiler (Debian, Ubuntu, WSL: apt install g++; macOS: xcode-select --install; or CXX=)"; fi
if [ "$PLATFORM" = asap7 ]; then
  if python3 "$ROOT/syn/platforms/asap7/liberty.py" "$PDK" "$T"; then
    yes "ASAP7 RVT TT cells in $PDK"
  else
    no "ASAP7 cells: set PDK to flow/platforms/asap7 from OpenROAD-flow-scripts"
  fi
  if python3 "$ROOT/syn/memory/fakeram/timing.py" "$PDK" "$T" > "$T/memories.txt"; then
    yes "FakeRAM models in $PDK/lib/NLDM"
  else
    no "FakeRAM models: see syn/memory/fakeram/README.md"
  fi
else
  has "$PDK/lib/$LIBFILE" "Nangate45 cells in $PDK" "flow/platforms/nangate45 of github.com/The-OpenROAD-Project/OpenROAD-flow-scripts; PDK= for another place"
  if grep -qs csb0 "$SRAM/lvram.v" && [ -s "$SRAM/lvram.lef" ]; then yes "memories in $SRAM"; else no "memories in $SRAM: make -C syn sram lib (without them only the synthesis works, with assumed times)"; fi
fi
if [ -n "$SV2V" ]; then if "$SV2V" --version > /dev/null 2>&1; then yes "sv2v $SV2V"; else no "sv2v: $SV2V does not run"; fi; fi
if ! m=$(docker info --format '{{.MemTotal}} {{.NCPU}}' 2> "$T/e") || [ -z "$m" ]; then
  no "Docker: $(tail -1 "$T/e" | cut -c1-150)"; [ -z "$W" ] || note "Docker Desktop: Settings, Resources, WSL integration has to be on for this distribution"
else
  g=$((${m% *} / 1000000000)); yes "Docker with $g GB and ${m#* } processors"
  [ $g -ge 10 ] || note "global routing takes about 10 GB, with less it swaps; MEM= limits a container"
  for i in "$TOOLS" "$IMAGE" $([ -n "$SV2V" ] || echo "$SV2V_IMAGE"); do
    if docker image inspect "$i" > /dev/null 2>&1; then yes "image $i"; else no "image $i: make -C syn tools"; fi; done
  if docker image inspect "$TOOLS" > /dev/null 2>&1; then
    if box 100m -v "$T":/o "$TOOLS" sh -c 'mkdir /o/d && echo 1 > /o/d/f' && echo 2 > "$T/d/f" && [ -O "$T/d/f" ]; then yes "files of a container belong to you"
    else no "files of a container belong to somebody else: set DOCKER_USER, see syn/common/scripts/env.sh"; fi; fi
  if [ -z "$SV2V" ] && docker image inspect "$SV2V_IMAGE" > /dev/null 2>&1; then
    if box 200m --pull never --platform linux/amd64 "$SV2V_IMAGE" sv2v --version > "$T/v" 2>&1; then yes "$(tail -1 "$T/v") in the image $SV2V_IMAGE"
    else no "sv2v is a program for x86: this needs its emulation (docker run --privileged --rm tonistiigi/binfmt --install amd64) or SV2V= with one for this computer"; fi; fi
fi
[ $bad = 0 ] && echo "everything is there" || echo "something is missing"; exit $bad
