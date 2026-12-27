#!/bin/bash
# usage: syn/check.sh     Does this computer have what synthesis and layout need?  Changes nothing; exit status 1 if something is missing.
. "$(dirname "$0")/env.sh"; bad=0; T=$ROOT/syn/build/check_$$; mkdir -p "$T"; trap 'rm -rf "$T"' EXIT
yes() { echo "ok       $1"; }; note() { echo "note     $1"; }; no() { echo "MISSING  $1"; bad=1; }
has() { if [ -s "$1" ]; then yes "$2"; else no "$2: $3"; fi; }                # file, what it is, where it comes from
grep -qi microsoft /proc/version 2>/dev/null && W=" (WSL)"; echo "$SYSTEM$W $(uname -m), core with ISSUE=$ISSUE, results in syn/build/synth$VARIANT and syn/build/pnr$VARIANT"
case $ROOT$PDK$SRAM in *" "*) no "a path without spaces: $ROOT" ;; esac
case $ROOT in /mnt/[a-z]/*) note "the project is on a Windows drive: it works, but a folder inside WSL is much faster" ;; esac
if grep -q "$(printf '\r')" "$ROOT/syn/pnr/setup.tcl" "$ROOT/rtl/files.f"; then no "Unix line ends: clone again with 'git -c core.autocrlf=input clone', the files have those of Windows"; fi
if python3 -c 'import sys; sys.exit(sys.version_info < (3, 6))' 2>/dev/null; then yes "Python $(python3 -c 'import platform; print(platform.python_version())')"; else no "python3, 3.6 or newer"; fi
if printf '#include <vector>\n#include <thread>\nint main() { std::vector<int> v(1); return v[0]; }\n' > "$T/t.cpp" && ${CXX:-c++} -std=c++17 "$T/t.cpp" -o "$T/t" 2> /dev/null && "$T/t"; then yes "C++ compiler ${CXX:-c++}"
else no "a C++17 compiler (Debian, Ubuntu, WSL: apt install g++; macOS: xcode-select --install; or CXX=)"; fi
has "$PDK/lib/$LIBFILE" "Nangate45 cells in $PDK" "flow/platforms/nangate45 of github.com/The-OpenROAD-Project/OpenROAD-flow-scripts; PDK= for another place"
if grep -qs csb0 "$SRAM/lvram.v" && [ -s "$SRAM/lvram.lef" ]; then yes "memories in $SRAM"; else no "memories in $SRAM: make -C syn sram lib (without them only the synthesis works, with assumed times)"; fi
if [ -z "$SV2V" ]; then has "$ROOT/build/dl/sv2v/sv2v-Linux/sv2v" sv2v "sv2v-Linux.zip of github.com/zachjs/sv2v, release 0.0.13, unpacked in build/dl/sv2v; or SV2V= with one for this computer"
elif "$SV2V" --version > /dev/null 2>&1; then yes "sv2v $SV2V"; else no "sv2v: $SV2V does not run"; fi
if ! m=$(docker info --format '{{.MemTotal}} {{.NCPU}}' 2> "$T/e") || [ -z "$m" ]; then
  no "Docker: $(tail -1 "$T/e" | cut -c1-150)"; [ -z "$W" ] || note "Docker Desktop: Settings, Resources, WSL integration has to be on for this distribution"
else
  g=$((${m% *} / 1000000000)); yes "Docker with $g GB and ${m#* } processors"
  [ $g -ge 10 ] || note "global routing takes about 10 GB, with less it swaps; MEM= limits a container"
  for i in "$TOOLS" "$IMAGE" debian:trixie-slim; do
    if docker image inspect "$i" > /dev/null 2>&1; then yes "image $i"; else no "image $i: make -C syn tools"; fi; done
  if docker image inspect "$TOOLS" > /dev/null 2>&1; then
    if box 100m -v "$T":/o "$TOOLS" sh -c 'mkdir /o/d && echo 1 > /o/d/f' && echo 2 > "$T/d/f" && [ -O "$T/d/f" ]; then yes "files of a container belong to you"
    else no "files of a container belong to somebody else: set DOCKER_USER, see syn/env.sh"; fi; fi
  if [ -z "$SV2V" ] && [ -s "$ROOT/build/dl/sv2v/sv2v-Linux/sv2v" ] && docker image inspect debian:trixie-slim > /dev/null 2>&1; then
    if box 200m --pull never --platform linux/amd64 -v "$ROOT/build/dl/sv2v/sv2v-Linux":/s:ro debian:trixie-slim /s/sv2v --version > "$T/v" 2>&1; then yes "$(tail -1 "$T/v")"
    else no "sv2v is a program for x86: this needs its emulation (docker run --privileged --rm tonistiigi/binfmt --install amd64) or SV2V= with one for this computer"; fi; fi
fi
[ $bad = 0 ] && echo "everything is there" || echo "something is missing"; exit $bad
