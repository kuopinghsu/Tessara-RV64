#!/bin/bash
# usage: syn/openram/char.sh macro [period ns] [high time ns] [load fF]     one circuit simulation, see char.py
ROOT=$(cd "$(dirname "$0")/../.." && pwd); OUT=${OUT:-$ROOT/syn/build/openram}; m=$1; shift
exec docker run --rm --network none --memory 2g --oom-score-adj 1000 --name "lvram_char_$$" -v "${OPENRAM:-$HOME/opt/OpenRAM}":/openram:ro -v "$ROOT/syn/openram":/cfg:ro -v "$OUT":/ram tessara-rv64-openram python3 /cfg/char.py "$m" "/ram/$m" "$@"
