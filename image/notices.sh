#!/bin/bash
# notices.sh FOLDER: the licence texts of every npm package below FOLDER, each text once, after the packages it covers.
# For a program that has these packages compiled into it (image/Containerfile). Some packages also carry the licences of
# code of others within them, in a file or a folder of its own. Needs jq.
set -euo pipefail
cd "$1"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
while read -r json; do
    id=$(jq -r 'select(.name and .version) | "\(.name) \(.version) (\(.license // "?"))"' "$json" 2> /dev/null) || continue
    [ -n "$id" ] || continue
    mapfile -t texts < <(find "${json%/package.json}" -name node_modules -prune -o -type f \
        \( -iname 'licen[cs]e*' -o -iname 'copying*' -o -iname 'notice*' -o -iname '*third*party*' \
           -o -ipath '*/licenses/*' -o -ipath '*third*party*notices*/*' \) \
        ! -name '*.js' ! -name '*.ts' ! -name '*.mjs' ! -name '*.cjs' ! -name '*.map' ! -name '*.json' -print | sort)
    if [ ${#texts[@]} -eq 0 ]; then echo "$id" >> "$tmp/none"; continue; fi
    sum=$(cat "${texts[@]}" | sha256sum | cut -c1-16)
    echo "$id" >> "$tmp/$sum.packages"
    [ -e "$tmp/$sum.text" ] || cat "${texts[@]}" > "$tmp/$sum.text"
done < <(find . -name package.json | grep -E '^\./(.*/node_modules/)?(@[^/]+/)?[^/]+/package\.json$' | sort)
for packages in "$tmp"/*.packages; do
    echo "================"; sort -u "$packages"; echo; cat "${packages%.packages}.text"; echo
done
[ ! -e "$tmp/none" ] || { echo "================"; echo "Packages without a licence file, and the licence they name:"; sort -u "$tmp/none"; }
