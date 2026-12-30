# Read by the scripts of synthesis and layout: places, core options, and how containers run on macOS, Linux and Windows (WSL2, or
# the container of syn/common/scripts/docker.mk).
# PDK: Nangate45 platform of OpenROAD-flow-scripts; SRAM: models of the memories; IMAGE: Docker image with Yosys, OpenROAD and KLayout
# DOCKER_USER: options that make the files of a container belong to the user; set by itself, DOCKER_USER= for none
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd); SYSTEM=$(uname -s)
case $SYSTEM in MINGW*|MSYS*|CYGWIN*)
  echo "On Windows the scripts run in a Linux container: start them with make -C syn from PowerShell or cmd, or in WSL2, see \"Computers\" in docs/layout.md" >&2; exit 1 ;; esac
absolute() { case $1 in /*) printf '%s\n' "$1" ;; *) printf '%s\n' "$PWD/$1" ;; esac; }     # Docker takes a relative path for the name of a volume
export ISSUE=${ISSUE:-4}
case $ISSUE in 1|2|4) ;; *) echo "ISSUE=$ISSUE: the core has 1, 2 or 4 issues" >&2; exit 1 ;; esac
case ${DC:-16} in 16|32|64) ;; *) echo "DC=$DC: the data cache has 16, 32 or 64 KiB" >&2; exit 1 ;; esac
export PLATFORM=${PLATFORM:-nangate45}
case $PLATFORM in
  nangate45) default_pdk=nangate; default_memory=openram; default_period=1667 ;;
  asap7) default_pdk=asap7; default_memory=fakeram; default_period=1250 ;;
  *) echo "PLATFORM=$PLATFORM has no configured ASIC flow" >&2; exit 1 ;;
esac
export MEMORY=${MEMORY:-$default_memory}
export PERIOD_PS=${PERIOD_PS:-$default_period}
[ "$MEMORY" = "$default_memory" ] || { echo "Unsupported PLATFORM=$PLATFORM MEMORY=$MEMORY" >&2; exit 1; }
export PDK=${PDK:-$HOME/opt/$default_pdk} SRAM=$(absolute "${SRAM:-$ROOT/syn/memory/openram/lib}") IMAGE=${IMAGE:-ghcr.io/librelane/librelane:3.0.4}
TOOLS=tessara-rv64-tools; SV2V_IMAGE=tessara-rv64-sv2v; LIBFILE=NangateOpenCellLibrary_typical.lib
HOST=${SYSTEM}_$(uname -m)                         # part of the name of programs compiled here: a folder may be used from two systems
# the results of a core have its options in the name, the issues always: build/synth_i4, build/pnr_i4, build/synth_i2_r32 ...
VARIANT=_i$ISSUE${BTB:+_b$BTB}${SQ:+_q$SQ}${SB:+_s$SB}${ROB:+_r$ROB}${OOO:+_o$OOO}${DC:+_d$DC}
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
