#!/bin/sh
# inside the container: every window of drc_split.py with both decks, $1 at a time.  A failed run leaves no complete report, and drc_count.py says so.
cd /o/drc/win || exit 1
for w in $(cut -d' ' -f1 windows.txt); do for d in feol beol; do echo $w.$d; done; done |
  xargs -P "$1" -I{} sh -c 'n={}; klayout -b -r /o/drc/${n#*.}.lydrc -rd in_gds=/o/drc/win/${n%.*}.gds -rd report_file=/o/drc/win/$n.lyrdb > $n.log 2>&1 || echo "failed: $n"'
