#!/bin/bash
# usage: syn/pnr/or.sh script.tcl [output dir]      runs one OpenROAD script in the container (no network)
# MEM: memory limit of the container, more goes to swap; global routing of the full chip takes about 10 GB together.
# ISSUE: issues of the core (2), for core.tcl
. "$(dirname "$0")/../env.sh"; OUT=$(absolute "${2:-$ROOT/syn/build/pnr$VARIANT}")
box "${MEM:-10g}" --name "lvpnr_$(basename "$1" .tcl)_$$" -e PERIOD_PS="$PERIOD_PS" -e HIGH_PS="${HIGH_PS:-600}" -e THREADS="${THREADS:-8}" -e OPTS="${OPTS:-}" -e ISSUE="$ISSUE" \
  -v "$ROOT/syn/pnr":/syn:ro -v "$PDK":/pdk:ro -v "$SRAM":/sram:ro -v "$OUT":/o "$IMAGE" openroad -exit -no_splash "$([ -f "$ROOT/syn/pnr/$1" ] && echo "/syn/$1" || echo "/o/$1")"
