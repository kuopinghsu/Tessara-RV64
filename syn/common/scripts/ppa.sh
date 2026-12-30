#!/bin/bash
set -e -o pipefail
. "$(dirname "${BASH_SOURCE[0]}")/env.sh"
export CORNER=${CORNER:-TC}
OUT=$(absolute "$PPA_OUT")
ROUTED=$(absolute "$ROUTED")
mkdir -p "$OUT"
rm -f "$OUT/ppa.new"
trap 'status=$?; if [ "$status" != 0 ] && [ -s "$OUT/ppa.new" ]; then tail -25 "$OUT/ppa.new" >&2; fi' EXIT

for file in route.odb chip.spef chip.sdc; do
  if [ ! -s "$ROUTED/$file" ]; then
    echo "Post-route PPA for $PLATFORM needs $ROUTED/$file. See the routed PPA inputs in docs/layout.md." >&2
    exit 1
  fi
done

# The checkpoint may carry its matching library set, for example for mixed-Vt ASAP7.
CELLS="$ROUTED/stdcell_$CORNER.lib"
MEMLIB="$ROUTED/lvram_$CORNER.lib"
MEMORY_CORNER=$CORNER
if [ "$PLATFORM" = asap7 ]; then
  if [ ! -s "$CELLS" ]; then
    PVT=TT; [ "$CORNER" != WC ] || PVT=SS
    python3 "$ROOT/syn/platforms/asap7/liberty.py" "$PDK" "$OUT" --corner "$PVT"
    CELLS="$OUT/cells.lib"
  fi
  if grep -qx nominal "$ROUTED/fakeram-corner.txt" 2>/dev/null; then
    if [ ! -s "$MEMLIB" ]; then MEMLIB="$ROUTED/lvram_TC.lib"; MEMORY_CORNER=nominal; fi
    if [ "$CORNER" = TC ]; then MEMORY_CORNER=nominal; fi
  fi
  [ -s "$MEMLIB" ] || { echo "Provide the routed ASAP7 SRAM Liberty at $MEMLIB." >&2; exit 1; }
else
  if [ ! -s "$CELLS" ]; then
    CELLS="$PDK/lib/$LIBFILE"
    if [ "$CORNER" = WC ]; then
      filename=NangateOpenCellLibrary_slow.lib
      CELLS="${WC_LIBDIR:-$PDK/lib}/$filename"
      if [ -z "$WC_LIBDIR" ] && [ ! -s "$CELLS" ] && [ -s "$ROOT/syn/build/nangate45-assets/$filename" ]; then
        CELLS="$ROOT/syn/build/nangate45-assets/$filename"
      fi
    fi
  fi
  if [ ! -s "$MEMLIB" ]; then
    MEMLIB="$SRAM/lvram.lib"
    MEMORY_CORNER=nominal
  fi
fi
CELLS=$(absolute "$CELLS")
[ -s "$CELLS" ] || { echo "Missing standard-cell Liberty at $CELLS for $CORNER." >&2; exit 1; }
[ -s "$MEMLIB" ] || { echo "Missing SRAM Liberty at $MEMLIB." >&2; exit 1; }
box "${MEM:-10g}" -e PLATFORM -e CORNER -e MEMORY_CORNER="$MEMORY_CORNER" \
  -e PPA_ACTIVITY="${PPA_ACTIVITY:-0.1}" \
  -v "$CELLS":/cells.lib:ro -v "$MEMLIB":/sram.lib:ro \
  -v "$ROUTED":/route:ro -v "$ROOT/syn":/syn:ro "$IMAGE" \
  openroad -exit -no_splash /syn/common/reports/routed_ppa.tcl > "$OUT/ppa.new" 2>&1
mv "$OUT/ppa.new" "$OUT/ppa.txt"
grep -E '^(Post-route|Setup |Hold |Power |Design area|Die area|Macro area|Total +[0-9])' "$OUT/ppa.txt"
echo "PPA report: $OUT/ppa.txt"
