#!/bin/sh
# pi-acp: the adapter through which JupyterLab's chat talks to Pi. It is JavaScript, and runs on the Bun that Pi's program
# contains: the image has no other runtime for it. The options keep that Bun from what lies in the working folder (a
# bunfig.toml there could name code to load, and an .env would become its environment).
BUN_BE_BUN=1 exec /opt/pi/pi --no-install --no-env-file --config=/dev/null /opt/pi-acp/pi-acp.js "$@"
