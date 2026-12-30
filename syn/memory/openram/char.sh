#!/bin/bash
# usage: syn/memory/openram/char.sh macro [period ns] [high time ns] [load fF]     one circuit simulation, see char.py
. "$(dirname "$0")/../../common/scripts/env.sh"; OUT=$(absolute "${OUT:-$ROOT/syn/build/openram}"); m=$1; shift
box 2g --name "lvram_char_$$" -v "${OPENRAM:-$HOME/opt/OpenRAM}":/openram:ro -v "$ROOT/syn/memory/openram":/cfg:ro -v "$OUT":/ram tessara-rv64-openram python3 /cfg/char.py "$m" "/ram/$m" "$@"
