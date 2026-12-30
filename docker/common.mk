# Included by the host Makefiles. Each stage is built independently from docker/Dockerfile.
DOCKER ?= docker
DOCKER_DIR := $(ROOT)/docker
docker-image = tessara-rv64-$(1)
docker-build = $(DOCKER) build $(2) --target $(1) -t $(call docker-image,$(1)) "$(DOCKER_DIR)"
# A comma in a make function separates arguments, so keep the mount mode separate.
docker-ro := ,readonly
docker-mount = --mount "type=bind,src=$(1),dst=$(2)$(if $(3),$(docker-ro))"
docker-project = $(call docker-mount,$(ROOT),/work)

# Git Bash must pass container paths to the Windows Docker CLI unchanged.
ifeq ($(OS),Windows_NT)
export MSYS_NO_PATHCONV := 1
export MSYS2_ARG_CONV_EXCL := *
docker-host-home := $(subst \,/,$(USERPROFILE))
upper := A B C D E F G H I J K L M N O P Q R S T U V W X Y Z
lower := a b c d e f g h i j k l m n o p q r s t u v w x y z
letters := 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26
drive = $(strip $(foreach i,$(letters),$(if $(filter $(1),$(word $(i),$(upper)) $(word $(i),$(lower))),$(word $(i),$(lower)))))
# Convert a Windows drive path to the equivalent source path in Docker Desktop's engine.
docker-engine-path = /run/desktop/mnt/host/$(call drive,$(word 1,$(subst :, ,$(1))))$(subst $(word 1,$(subst :, ,$(1))):,,$(1))
else ifeq ($(shell uname -s),Linux)
# Keep bind-mounted outputs writable by the host user on rootful Docker.
docker-user = $(if $(filter-out 0,$(shell id -u)),$(if $(findstring rootless,$(shell $(DOCKER) info --format '{{.SecurityOptions}}' 2>/dev/null)),,--user $(shell id -u):$(shell id -g) -e HOME=/tmp))
docker-label = $(if $(filter Enforcing,$(shell getenforce 2>/dev/null)),--security-opt label=disable)
endif

docker-env = $(foreach v,$(1),$(if $(filter environment command%,$(origin $(v))),-e "$(v)=$($(v))"))
docker-short-flags = $(if $(findstring =,$(firstword $(MAKEFLAGS))),,$(filter-out -%,$(firstword $(MAKEFLAGS))))
docker-flags = $(foreach f,B k i,$(if $(findstring $(f),$(docker-short-flags)),-$(f)))
