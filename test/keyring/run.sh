#!/usr/bin/env bash
# Runs the tests tagged `keyring` against a real GNOME Keyring that exists only for them, and
# against a fake that gives out permissions as KeePassXC does.
# Arguments go to `mix test`.
#
# It must never reach the keyring of the person running it. Unsetting DBUS_SESSION_BUS_ADDRESS
# isn't enough: D-Bus clients then use $XDG_RUNTIME_DIR/bus, which is the same desktop session.
# So the bus, its services, the home directory and the runtime directory are all new ones, in a
# directory that is deleted afterwards, and the tests check that before they store anything.
set -euo pipefail
cd "$(dirname "$0")/../.."

if [ "$(uname)" != Linux ]; then
    echo "test.keyring: skipped, it needs Linux"
    exit 0
fi

for tool in dbus-run-session gnome-keyring-daemon gdbus; do
    if ! command -v "$tool" >/dev/null; then
        echo "test.keyring: $tool isn't installed, so the real store was NOT tested"
        # A CI machine without it is set up wrong.
        [ -z "${CI:-}" ] && exit 0 || exit 1
    fi
done

if ! /usr/bin/python3 -c "import cryptography, dbus, dbus.mainloop.glib; from gi.repository import GLib" 2>/dev/null; then
    echo "test.keyring: /usr/bin/python3 lacks dbus, gi or cryptography, so the real store was NOT tested"
    [ -z "${CI:-}" ] && exit 0 || exit 1
fi

# These are found through HOME, which changes below.
export MIX_HOME="${MIX_HOME:-$HOME/.mix}" HEX_HOME="${HEX_HOME:-$HOME/.hex}"
export CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}" RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}"
export MIX_ENV=test

unset DBUS_SESSION_BUS_ADDRESS DBUS_STARTER_ADDRESS DBUS_STARTER_BUS_TYPE GNOME_KEYRING_CONTROL \
    GNOME_KEYRING_PID SSH_AUTH_SOCK DISPLAY WAYLAND_DISPLAY

for scenario in unlocked locked restarted permissions reopened missing no-bus silent; do
    dir=$(mktemp -d "${TMPDIR:-/tmp}/hob-keyring.XXXXXX")
    trap 'rm -rf "$dir"' EXIT
    mkdir -m 700 "$dir/home" "$dir/run"

    # Without <servicedir> nothing starts on demand, neither the system's keyring nor KWallet.
    cat >"$dir/bus.conf" <<BUS
<busconfig>
  <type>session</type>
  <listen>unix:dir=$dir</listen>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
BUS

    echo "test.keyring: $scenario"
    private=(env HOME="$dir/home" XDG_RUNTIME_DIR="$dir/run" XDG_DATA_HOME="$dir/home/data"
        XDG_CONFIG_HOME="$dir/home/config" XDG_CACHE_HOME="$dir/home/cache" HOB_KEYRING_DIR="$dir")

    no_bus=(DBUS_SESSION_BUS_ADDRESS="unix:path=$dir/nothing")
    case "$scenario" in
    # The same as without a keyring.
    no-bus) "${private[@]}" "${no_bus[@]}" HOB_KEYRING_SCENARIO=missing test/keyring/session.sh "$@" ;;
    # The test listens there itself.
    silent) "${private[@]}" "${no_bus[@]}" HOB_KEYRING_SCENARIO=silent test/keyring/session.sh "$@" ;;
    *)
        "${private[@]}" HOB_KEYRING_SCENARIO="$scenario" \
            dbus-run-session --config-file="$dir/bus.conf" -- test/keyring/session.sh "$@"
        ;;
    esac
    rm -rf "$dir"
done
