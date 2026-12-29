# make -C syn on Windows, from PowerShell or cmd, with Docker Desktop.  The scripts are bash and need Linux, so make only starts
# the same make in a Linux container, image tessara-rv64-make (syn/docker/make), and that one starts the containers of the tools
# through the Docker engine of Docker Desktop.  The container sees the project under the path the engine gives the Windows drive,
# /run/desktop/mnt/host/d/... for D:, so a path in the scripts means the same file to both of them.
# PDK: the Nangate45 platform, a Windows path, %USERPROFILE%\opt\nangate without it.  SYN, OUT and SRAM have to lie in the project.
RUNNER := tessara-rv64-make
comma  := ,
upper  := A B C D E F G H I J K L M N O P Q R S T U V W X Y Z
lower  := a b c d e f g h i j k l m n o p q r s t u v w x y z
# D:/a/b or D:\a\b -> /run/desktop/mnt/host/d/a/b; other paths stay as they are (relative ones count from syn/, as on Linux)
engine  = $(if $(findstring :,$1),/run/desktop/mnt/host/$(call drive,$(firstword $(subst :, ,$(subst \,/,$1))))$(word 2,$(subst :, ,$(subst \,/,$1))),$1)
drive   = $(strip $(foreach i,$(digits),$(if $(filter $1,$(word $i,$(upper)) $(word $i,$(lower))),$(word $i,$(lower)))))
digits := 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26

PDK    ?= $(subst \,/,$(USERPROFILE))/opt/nangate
# variables of make and of the scripts that go into the container when they are set here (command line or environment)
PASS   := ISSUE BTB SQ SB ROB OOO DC PS JOBS MACROS FORCE FROM TO PERIOD_PS HIGH_PS HIGH THREADS MEM OPTS ROUNDS RUNS WIRE SIZE_TIME ABC IMAGE CXX SV2V DOCKER_USER
PATHS  := SYN OUT SRAM RTL LIBDIR OPENRAM
given   = $(filter environment command%,$(origin $1))
ENVS   := $(foreach v,$(PASS),$(if $(call given,$v),-e "$v=$($v)")) $(foreach v,$(PATHS),$(if $(call given,$v),-e "$v=$(call engine,$($v))")) \
          -e PDK=$(call engine,$(PDK)) -e TESSARA_WINDOWS=1
# -B, -k, -n, -i of this make also for the one in the container
LETTERS := $(foreach w,$(firstword $(MAKEFLAGS)),$(if $(findstring =,$w)$(filter -%,$w),,$w))
FLAGS  := $(foreach f,B k n i,$(if $(findstring $f,$(LETTERS)),-$f))
MOUNTS := --mount type=bind,src=$(ROOT),dst=$(call engine,$(ROOT)) --mount type=bind,src=/var/run/docker.sock,dst=/var/run/docker.sock \
          $(if $(wildcard $(PDK)/lib),--mount type=bind$(comma)src=$(PDK)$(comma)dst=$(call engine,$(PDK))$(comma)readonly)
RUN     = docker run --rm --init $(MOUNTS) $(ENVS) -w $(call engine,$(CURDIR)) $(RUNNER) make --no-print-directory $(FLAGS)
# Git Bash, if make takes its sh: no conversion of the paths in the arguments of docker
export MSYS_NO_PATHCONV := 1
export MSYS2_ARG_CONV_EXCL := *

ifneq ($(findstring :,$(ROOT)),:)
  $(error the project has to be on a drive letter of Windows: $(ROOT))
endif
ifneq ($(words $(ROOT) $(PDK)),2)
  $(error the paths of the project and of PDK must not contain spaces: $(ROOT) $(PDK))
endif
HAVE   := $(filter ok,$(shell docker image inspect --format ok $(RUNNER) 2>&1))

.PHONY: help check tools sram sram-status lib synth pnr compare runner
help check sram sram-status lib synth pnr compare: $(if $(HAVE),,runner)
	@$(RUN) $@
tools: runner
	@$(RUN) tools
runner:
	docker build -t $(RUNNER) $(SYNDIR)/docker/make
