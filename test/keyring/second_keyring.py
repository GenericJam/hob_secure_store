#!/usr/bin/python3
"""Makes a second keyring in the GNOME Keyring of this private session, and makes it the default.

GNOME Keyring asks the person for a password for a new keyring. This uses the interface that its
own tests use instead.
"""

import os
import sys

import dbus

if not os.environ["DBUS_SESSION_BUS_ADDRESS"].startswith(
    "unix:path=%s/" % os.environ["HOB_KEYRING_DIR"]
):
    sys.exit("not in a private session")

service = dbus.SessionBus().get_object("org.freedesktop.secrets", "/org/freedesktop/secrets")
_, session = service.OpenSession(
    "plain", dbus.String("", variant_level=1), dbus_interface="org.freedesktop.Secret.Service"
)
password = dbus.ByteArray(b"second")
secret = dbus.Struct((session, dbus.ByteArray(b""), password, "text/plain"), signature="oayays")
label = {"org.freedesktop.Secret.Collection.Label": dbus.String("Second", variant_level=1)}
path = service.CreateWithMasterPassword(
    label, secret, dbus_interface="org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface"
)
service.SetAlias("default", path, dbus_interface="org.freedesktop.Secret.Service")
