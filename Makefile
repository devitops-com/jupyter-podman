# Makefile: every workflow of this repository as a target. `make` alone lists the targets, each with its arguments.
# A target runs one of the scripts (build.sh, install.sh, get.sh, release.sh, tests/*.sh), whose own header says what it
# does; the command is shown as it runs, and `make -n TARGET` shows it and runs nothing. Run it in this folder (or make -C).

# ---- Configuration: the defaults ------------------------------------------------------------------------------------
# Another value for one run goes on the command line (make test IMAGE=ghcr.io/...); a default is changed here. A
# variable of a script that is not listed here reaches the script all the same: make build PULL=newer.

# The image that the test and install targets act on, by its whole name.
IMAGE ?= localhost/jupyter-ai-runner:latest
# test-agents: the agents to install, of claude, codex and copilot.
AGENTS ?= claude codex copilot
# install, get: options for install.sh or get.sh, e.g. --agent claude.
OPTIONS ?=
# test-browser: the running JupyterLab to test.
URL ?= http://localhost:8888
# release-publish: the version, vX.Y.Z.
VERSION ?=
# get, release-install: the release to install, or latest.
RELEASE ?= latest
# release-dry-run, ci-scan: the branch, as pushed.
BRANCH ?= main
# release-publish: yes installs the release here once it is out.
INSTALL ?= no
# Release targets: yes answers their confirmation; the plan is shown all the same.
YES ?= no
# lint-shell: the ShellCheck image. Hadolint's and Trivy's are the ones the code-scan workflow pins.
SHELLCHECK_IMAGE ?= docker.io/koalaman/shellcheck:stable

# ---- How make runs ---------------------------------------------------------------------------------------------------
SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
MAKEFLAGS += --no-builtin-rules --warn-undefined-variables
.DEFAULT_GOAL := help

# IMAGE is not handed on: here it is a whole image name, and build.sh's own IMAGE is a repository without a tag.
unexport IMAGE VERSION

hadolint_image := $(shell sed -n 's/^  HADOLINT_IMAGE: //p' .github/workflows/code-scan.yml)
trivy_image    := $(shell sed -n 's/^  TRIVY_IMAGE: //p' .github/workflows/code-scan.yml)
# $(call need,NAME,EXAMPLE) stops a target whose variable NAME has no value; $(call flag,NAME,OPTION) is OPTION where
# NAME is yes.
need = $(if $(strip $($1)),,$(error $1 is not set: make $@ $1=$2))
flag = $(if $(filter yes,$($1)),$2)
yes  = $(call flag,YES,--yes)

# ---- The targets -----------------------------------------------------------------------------------------------------
# What `make help` prints of them: `##@` starts a group, the text after a target's `##` says what it does, and the
# `#:` lines under it are its arguments. There, [NAME] is shown as [NAME=the default set above], and what is not in
# brackets has to be given.

##@ Build

.PHONY: build
build: ## the image from this folder: localhost/jupyter-ai-runner:<tag> and :latest (build.sh)
#: [PULL=newer] [REFRESH=<any new text>] and the other variables of build.sh
	./build.sh

##@ Install and run: the systemd user service jupyter-ai-runner

.PHONY: check install get start stop restart status logs
check: ## can this host run the service? Installs nothing (install.sh --check)
	./install.sh --check
install: ## switch the service to IMAGE, keeping the last install's options (install.sh)
#: [IMAGE] [OPTIONS="<options of install.sh>"]
	./install.sh --image "$(IMAGE)" --now $(OPTIONS)
get: ## the installer as a user runs it: the get.sh of RELEASE, from GitHub (nothing of this checkout)
#: [RELEASE] [OPTIONS="<options of get.sh>"]
	curl -fsSL https://github.com/devitops-com/jupyter-podman/releases/$(if $(filter latest,$(RELEASE)),latest/download,download/$(RELEASE))/get.sh | bash -s -- $(OPTIONS)
start stop restart: ## start, stop or restart the service
	systemctl --user $@ jupyter-ai-runner
status: ## the state of the service
	@systemctl --user status jupyter-ai-runner --no-pager || true
logs: ## the server's log, followed until Ctrl-C
	journalctl --user -u jupyter-ai-runner -f

##@ Test

.PHONY: test test-image test-unit test-release test-agents test-browser test-chat
test: test-image test-unit test-release ## the three below: no network, about two minutes (with -j: one)
#: [IMAGE]
test-image: ## the running image: notebooks, both agents, the chat, the stop (tests/image.sh)
#: [IMAGE]
	tests/image.sh "$(IMAGE)"
test-unit: ## install.sh and the systemd service it writes (tests/unit.sh)
#: [IMAGE]
	tests/unit.sh "$(IMAGE)"
test-release: ## the files of a release, and its installer (tests/release.sh)
#: [IMAGE]
	tests/release.sh "$(IMAGE)"
test-agents: ## install-agent with the vendors' real agents, and their updates: large downloads (tests/agents.sh)
#: [IMAGE] [AGENTS]
	tests/agents.sh "$(IMAGE)" $(AGENTS)
test-browser: ## JupyterLab in a headless browser, against the running service (tests/browser/run.sh)
#: [URL]
	tests/browser/run.sh "$(URL)"
test-chat: ## the chat beside the notebook, in a headless browser and a container of its own (tests/browser/chat_sidebar.sh)
#: [IMAGE]
	tests/browser/chat_sidebar.sh "$(IMAGE)"

##@ Lint: the code-scan workflow's scanners that run here (CodeQL and zizmor run on GitHub alone)

.PHONY: lint lint-shell lint-containerfile lint-repo
lint: lint-shell lint-containerfile lint-repo ## the three below
#: [SHELLCHECK_IMAGE]
lint-shell: ## ShellCheck on every script
#: [SHELLCHECK_IMAGE]
	podman run --rm --network none -v "$(CURDIR):/mnt:ro" -w /mnt $(SHELLCHECK_IMAGE) --external-sources $$(git ls-files '*.sh')
lint-containerfile: ## Hadolint on the image's Containerfile
	podman run --rm --network none -v "$(CURDIR):/repo:ro" -w /repo $(hadolint_image) hadolint image/Containerfile
lint-repo: ## Trivy on the files that git knows: misconfigurations and secrets
	git ls-files -z | tar -c --null -T - | podman run --rm -i --entrypoint /bin/sh $(trivy_image) -c \
	    'mkdir /src && tar -x -C /src && trivy fs --scanners misconfig,secret --ignorefile /src/.trivyignore --exit-code 1 /src'

##@ Release

.PHONY: pins release-publish release-dry-run release-install ci-scan
pins: ## the pins that are raised by hand, against their projects' newest releases (.github/scripts/pins.sh)
	.github/scripts/pins.sh
release-publish: ## the release VERSION, built, tested and attested on GitHub
#: VERSION=<vX.Y.Z> [INSTALL] [YES]
	$(call need,VERSION,vX.Y.Z)
	./release.sh publish $(VERSION) $(call flag,INSTALL,--install) $(yes)
release-dry-run: ## GitHub's build, tests and scans of BRANCH as pushed; publishes nothing
#: [BRANCH] [YES]
	./release.sh dry-run --branch "$(BRANCH)" $(yes)
release-install: ## verify the release RELEASE by its attestations, then install it with its own get.sh
#: [RELEASE]
	./release.sh install $(RELEASE)
ci-scan: ## start the code-scan workflow on GitHub, for BRANCH as pushed
#: [BRANCH]
	gh workflow run code-scan.yml --ref "$(BRANCH)"

##@ Help

.PHONY: help
help: ## this list
	@awk ' \
	    BEGIN { FS = ":.*## "; \
	            print "Usage: make COMMAND [NAME=value ...]"; \
	            print "  [NAME=value] is optional and shown with its default; <...> stands for a value to give."; \
	            print "  make -n COMMAND shows what would run and runs nothing." } \
	    /^[A-Z_]+ \?=/ { name = $$0; sub(/ .*/, "", name); value = $$0; sub(/^[A-Z_]+ \?= ?/, "", value); \
	                     sub(/^\$$\(HOME\)/, "~", value); preset[name] = (value == "" ? "<value>" : value); next } \
	    /^##@ / { printf "\n%s\n", substr($$0, 5); next } \
	    /^[a-z][a-z -]*:.*## / { printf "  %-21s %s\n", $$1, $$2; next } \
	    /^#: / { line = substr($$0, 4); \
	             for (name in preset) { token = "[" name "]"; \
	                 while ((at = index(line, token)) > 0) \
	                     line = substr(line, 1, at - 1) "[" name "=" preset[name] "]" substr(line, at + length(token)) } \
	             printf "  %-21s %s\n", "", line }' $(firstword $(MAKEFILE_LIST))
