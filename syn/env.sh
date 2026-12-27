# Read by the scripts of synthesis and layout: places, core options, and how containers run on macOS, Linux and Windows (WSL2, or
# the container of syn/windows.mk).
# PDK: Nangate45 platform of OpenROAD-flow-scripts; SRAM: models of the memories; IMAGE: Docker image with Yosys, OpenROAD and KLayout
# DOCKER_USER: options that make the files of a container belong to the user; set by itself, DOCKER_USER= for none
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd); SYSTEM=$(uname -s)
case $SYSTEM in MINGW*|MSYS*|CYGWIN*)
  echo "On Windows the scripts run in a Linux container: start them with make -C syn from PowerShell or cmd, or in WSL2, see \"Computers\" in docs/layout.md" >&2; exit 1 ;; esac
absolute() { case $1 in /*) printf '%s\n' "$1" ;; *) printf '%s\n' "$PWD/$1" ;; esac; }     # Docker takes a relative path for the name of a volume
export ISSUE=${ISSUE:-2}
case $ISSUE in 2) P=1667 ;; 1|4) P=2000 ;; *) echo "ISSUE=$ISSUE: the core has 1, 2 or 4 issues" >&2; exit 1 ;; esac
export PERIOD_PS=${PERIOD_PS:-$P}               # clock of the layout: about 95 % of what the synthesis reaches
export PDK=${PDK:-$HOME/opt/nangate} SRAM=$(absolute "${SRAM:-$ROOT/syn/lib}") IMAGE=${IMAGE:-ghcr.io/librelane/librelane:3.0.4}
TOOLS=tessara-rv64-tools; SV2V_IMAGE=tessara-rv64-sv2v; LIBFILE=NangateOpenCellLibrary_typical.lib
HOST=${SYSTEM}_$(uname -m)                         # part of the name of programs compiled here: a folder may be used from two systems
# the results of a core have its options in the name; the default core has none: build/synth, build/pnr, build/synth_i4 ...
VARIANT=${ISSUE:+_i$ISSUE}; VARIANT=${VARIANT#_i2}${BTB:+_b$BTB}${SQ:+_q$SQ}${SB:+_s$SB}${ROB:+_r$ROB}${OOO:+_o$OOO}
# On Linux a container works as root, and so do its files.  Docker on macOS and rootless Docker map them to the user.
if [ -z "${DOCKER_USER+set}" ]; then
  DOCKER_USER=
  if [ "$SYSTEM" = Linux ]; then
    [ "$(id -u)" = 0 ] || docker info --format '{{.SecurityOptions}}' 2>/dev/null | grep -q rootless || DOCKER_USER="--user $(id -u):$(id -g) -e HOME=/tmp"
    [ "$(getenforce 2>/dev/null)" != Enforcing ] || DOCKER_USER="$DOCKER_USER --security-opt label=disable"      # SELinux: Fedora, RHEL
  fi; export DOCKER_USER
fi
# box MEMORY arguments of docker run...: a container without network.  If memory runs out, these are stopped before any other one.
box() { local m=$1; shift; docker run --rm --network none --memory "$m" --memory-swap 20g --oom-score-adj 1000 $DOCKER_USER "$@"; }
