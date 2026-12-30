#!/usr/bin/env bash
# One scenario of run.sh, inside its private D-Bus session.
set -euo pipefail

case "$DBUS_SESSION_BUS_ADDRESS" in
"unix:path=$HOB_KEYRING_DIR/"*) ;;
*)
    echo "test.keyring: not in a private session, stopping" >&2
    exit 1
    ;;
esac

store=
trap '[ -z "$store" ] || kill "$store" 2>/dev/null || true' EXIT

case "$HOB_KEYRING_SCENARIO" in
unlocked | locked | restarted)
    # Makes a new login keyring in the new home directory, with this password.
    printf 'not a real password' |
        gnome-keyring-daemon --unlock --foreground --components=secrets >/dev/null 2>&1 &
    store=$!
    ;;
permissions | reopened)
    /usr/bin/python3 test/keyring/fake_keepassxc.py &
    store=$!
    ;;
esac

[ -z "$store" ] || gdbus wait --session --timeout 20 org.freedesktop.secrets

if [ "$HOB_KEYRING_SCENARIO" = locked ]; then
    gdbus call --session --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets \
        --method org.freedesktop.Secret.Service.Lock \
        "['/org/freedesktop/secrets/aliases/default']" >/dev/null
fi

HOB_KEYRING_STORE="$store" mix test --only "keyring:$HOB_KEYRING_SCENARIO" "$@"
