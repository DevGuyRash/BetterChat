#!/usr/bin/env bash
set -euo pipefail
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
export HOME="$fixture" XDG_DATA_HOME="$fixture/data" XDG_CONFIG_HOME="$fixture/config"
export XDG_RUNTIME_DIR="$fixture/run" XDG_CACHE_HOME="$fixture/cache"
mkdir -m 700 "$XDG_RUNTIME_DIR"
export GNOME_KEYRING_CONTROL="$XDG_RUNTIME_DIR/keyring"
dbus-run-session -- bash -eu -s -- "$1" <<'DBUS'
  gnome-keyring-daemon --foreground --unlock --components=secrets <<<"ci-fixture" &
  daemon=$!
  trap "kill $daemon 2>/dev/null || true; wait $daemon || true" EXIT
  gdbus wait --session --timeout 10 org.freedesktop.secrets
  BETTERCHAT_TEST_VAULT=disposable BETTERCHAT_TEST_SECRET_SERVICE_PID="$daemon" "$1" --ignored
DBUS
