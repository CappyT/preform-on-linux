#!/usr/bin/env bash
# Resolve a fake mDNS host through the dnsapi proxy's getaddrinfo hook, inside a Proton prefix.
#
#   make test
#
# Needs avahi-publish (avahi-tools) and an install.sh install (its prefix and umu-run).
# WINEPREFIX, GAMEID and PROTONPATH override the defaults below.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
build=${OUT:-$root/build}
data=${XDG_DATA_HOME:-$HOME/.local/share}/preform-on-linux
umu=$(command -v umu-run || echo "$data/umu/umu-run")
export WINEPREFIX=${WINEPREFIX:-$data/release} GAMEID=${GAMEID:-umu-preform} STORE=none
export PROTONPATH=${PROTONPATH:-GE-Proton} PROTON_VERB=runinprefix
export WINEDLLOVERRIDES=dnsapi=n,b WINEDEBUG=-all

[ -x "$umu" ] || { echo "umu-run not found; run install.sh first" >&2; exit 1; }
command -v avahi-publish >/dev/null || { echo "avahi-publish not found (avahi-tools)" >&2; exit 1; }

ip=$(ip -4 route get 192.0.2.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')
name="preform-test-$$.local"
tmp=$(mktemp -d)
avahi-publish -a -R "$name" "$ip" >/dev/null 2>&1 &
publisher=$!
trap 'kill "$publisher" 2>/dev/null; rm -rf "$tmp"' EXIT
cp "$build/resolve-local.exe" "$build/dnsapi.dll" "$tmp/"
# avahi-daemon probes a new name for about a second before it answers queries for it
sleep 2

"$umu" "$tmp/resolve-local.exe" "$name" "$ip"
