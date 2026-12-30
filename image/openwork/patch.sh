#!/bin/bash
# patch.sh SOURCE SERVER: what is changed in OpenWork, in the source of its web interface and in the server's package, so
# that it works below JupyterLab's address, asks nobody but its own server, and has no engine but this image's OpenCode.
# The build stops here if one of these lines has changed in a newer version.
# shellcheck disable=SC2016  # the ${...} are TypeScript's
set -euo pipefail
source=$1/apps/app server=$2/dist/openwork-server.mjs

once() {                                                                                             # once FILE OLD NEW
    OLD=$2 NEW=$3 perl -0777 -i -pe '$n = s/\Q$ENV{OLD}\E/$ENV{NEW}/g; END { $? = $n != 1 }' "$1" \
        || { printf '%s: not there exactly once:\n%s\n' "$1" "$2" >&2; exit 1; }
}

# The browser itself keeps the page to its own server. Without this it asks OpenWork's service for a list of features, and
# Google and Simple Icons for the icon of every service and web page that is named in it; and a picture's address in a
# chat could carry out what the agent has read. The price: no sign-in to OpenWork Cloud, whose service takes pages of other
# servers only where an organisation has approved their address.
once "$source/index.html" '<meta charset="UTF-8" />' '<meta charset="UTF-8" />
    <meta http-equiv="Content-Security-Policy" content="default-src '\''self'\'' '\''unsafe-inline'\'' '\''unsafe-eval'\'' blob: data:" />'
# Else every link in a chat has a gap before it, for the icon that does not come.
once "$source/src/lib/favicon.ts" 'return `https://www.google.com/s2/favicons?domain=${encodeURIComponent(url.hostname)}&sz=32`' 'return null'
# The switch "Share anonymous usage data": off, as it is in this build (VITE_OPENWORK_POSTHOG_KEY).
once "$source/src/react-app/kernel/local-provider.tsx" 'analyticsEnabled: true,' 'analyticsEnabled: false,'

# The page is a folder somewhere below the host (vite.config.ts makes the addresses of its files relative with
# OPENWORK_ELECTRON_BUILD). As in the desktop app, its own places come after a #; its server is where it was loaded from.
folder='new URL(".", window.location.href).href'
once "$source/src/index.react.tsx" 'isDesktopRuntime() ? HashRouter : BrowserRouter' 'HashRouter'
once "$source/src/react-app/shell/openwork-connection.ts" 'normalizeOpenworkServerUrl(window.location.origin)' "normalizeOpenworkServerUrl($folder)"
once "$source/src/react-app/shell/providers.tsx" '`${window.location.origin}/opencode`' "\`\${$folder}opencode\`"
once "$source/src/react-app/kernel/platform.tsx" 'window.history.pushState(null, "", href)' 'window.location.hash = href'

# OpenCode 1 does not run here (config/web-agents/openwork.sh). Nothing uses what the page asks it every ten seconds, and JupyterLab would log
# each answer as an error.
once "$source/src/react-app/kernel/server-provider.tsx" 'useHostedWebRuntime() === "workspace"' 'false'

# Without these two variables the server would download OpenCode's own release programs, one of which cannot be passed on.
for variable in 'process.env.OPENWORK_OPENCODE2_BIN' 'input3.env.OPENWORK_OPENCODE_BIN'; do
    once "$server" "= $variable?.trim();" "= $variable?.trim() || \"/opt/openwork/engine\";"
done
