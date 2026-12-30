#!/bin/bash
# usage: syn/platforms/nangate45/pnr/or.sh script.tcl [output dir]      runs one OpenROAD script in the container (no network)
# MEM: memory limit of the container, more goes to swap; global routing of the full chip takes about 10 GB together.
# ISSUE: issues of the core (4), for core.tcl
# HIGH_PS: time the clock is high at its source.  The memories need 600 ps high and 1000 ps low; the clock tree makes the high phase longer, the
# larger one of the core with 4 issues by 40 to 70 ps, the others by 10 to 50 ps
. "$(dirname "$0")/../../../common/scripts/env.sh"; OUT=$(absolute "${2:-$ROOT/syn/build/pnr$VARIANT}")
[ "$ISSUE" = 4 ] && H=580 || H=600
box "${MEM:-10g}" --name "lvpnr_$(basename "$1" .tcl)_$$" -e PERIOD_PS="$PERIOD_PS" -e HIGH_PS="${HIGH_PS:-$H}" -e THREADS="${THREADS:-8}" -e OPTS="${OPTS:-}" -e ISSUE="$ISSUE" \
  -v "$ROOT/syn/platforms/nangate45/pnr":/syn:ro -v "$PDK":/pdk:ro -v "$SRAM":/sram:ro -v "$OUT":/o "$IMAGE" openroad -exit -no_splash "$([ -f "$ROOT/syn/platforms/nangate45/pnr/$1" ] && echo "/syn/$1" || echo "/o/$1")"
