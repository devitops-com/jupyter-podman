#!/bin/bash
# The engine that OpenWork starts: this image's OpenCode, set up as in a terminal (image/agents.sh, and the ENV of
# image/Containerfile). OpenWork hands on only a few variables, so they are set here once more. exec: it checks the
# process id of its engine.
export OPENCODE_CONFIG=/tmp/agents/opencode.json OPENCODE_DISABLE_PROJECT_CONFIG=1 OPENCODE_DISABLE_FREE_MODELS=1 \
    OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_DISABLE_MODELS_FETCH=1
exec /usr/local/bin/opencode "$@"
