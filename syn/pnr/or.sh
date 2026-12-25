#!/bin/bash
# usage: syn/pnr/or.sh script.tcl [output dir]      runs one OpenROAD script in the container (no network)
# MEM: memory limit of the container, more goes to swap; global routing of the full chip takes about 10 GB together.
# If Docker runs out of memory, it stops this container before any other one.
ROOT=$(cd "$(dirname "$0")/../.." && pwd); OUT=${2:-$ROOT/syn/build/pnr}; PDK=${PDK:-$HOME/opt/nangate}; SRAM=${SRAM:-$ROOT/syn/lib}
IMAGE=${IMAGE:-ghcr.io/librelane/librelane:3.0.4}
exec docker run --rm --network none --memory "${MEM:-10g}" --memory-swap 20g --oom-score-adj 1000 --name "lvpnr_$(basename "$1" .tcl)_$$" -e PERIOD_PS="${PERIOD_PS:-1667}" -e HIGH_PS="${HIGH_PS:-600}" -e THREADS="${THREADS:-8}" -e OPTS="${OPTS:-}" \
  -v "$ROOT/syn/pnr":/syn:ro -v "$PDK":/pdk:ro -v "$SRAM":/sram:ro -v "$OUT":/o "$IMAGE" openroad -exit -no_splash "$([ -f "$ROOT/syn/pnr/$1" ] && echo "/syn/$1" || echo "/o/$1")"
