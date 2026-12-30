#!/usr/bin/python3
"""A Secret Service that gives out permissions as KeePassXC does, for the tests in keyring_test.exs.

Written from KeePassXC's source (src/fdosecrets at e34978152a4a, December 2026). What matters here:

- Each entry is locked, also in an open database, for a client that the person hasn't allowed to
  read it. A client is a D-Bus connection. One that made an entry may read it.
- A person who denies an entry isn't asked about it again on that connection. "Deny All & Future"
  holds for every entry on it, also for ones the client makes.
- CreateItem and Delete always answer with a prompt, which does the work when it is asked to.
- A search while the database is locked opens a dialog.

It isn't KeePassXC: that these tests pass doesn't show that KeePassXC works.

Files in $HOB_KEYRING_DIR steer it: `answer` is what the person says (allow, deny, deny-all or wait;
allow without the file), `lock` locks the database and `forget` makes every client a new one. Each dialog
the person would see is a line in `dialogs`.
"""

import hashlib
import hmac
import os
import secrets
import sys

import dbus
import dbus.mainloop.glib
import dbus.service
from cryptography.hazmat.backends import default_backend
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from gi.repository import GLib

DIR = os.environ["HOB_KEYRING_DIR"]
ROOT = "/org/freedesktop/secrets"
DATABASE = ROOT + "/collection/passwords"
SECRET = "org.freedesktop.Secret."
PRIME = int(
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E34"
    "04DDEF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6"
    "F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381FFFFFFFFFFFFFFFF",
    16,
)


class Failed(dbus.DBusException):
    def __init__(self, name):
        super().__init__(name)
        self._dbus_error_name = SECRET + "Error." + name


def took(name):
    """Whether a test left this file for us. Takes it away."""
    path = os.path.join(DIR, name)
    if os.path.exists(path):
        os.remove(path)
        return True
    return False


def answer():
    try:
        with open(os.path.join(DIR, "answer")) as file:
            return file.read().strip()
    except FileNotFoundError:
        return "allow"


def shows(dialog):
    with open(os.path.join(DIR, "dialogs"), "a") as file:
        file.write(dialog + "\n")


class Base(dbus.service.Object):
    @dbus.service.method(dbus.PROPERTIES_IFACE, "ss", "v", sender_keyword="sender")
    def Get(self, _interface, name, sender=None):
        store.look()
        if name == "Locked":
            return dbus.Boolean(self.locked(sender))
        raise Failed("Unexpected" + name)


class Prompt(Base):
    """`work` answers True when it is done, False when the person says no, None to wait for ever."""

    count = 0

    def __init__(self, work):
        Prompt.count += 1
        self.path = "%s/prompt/p%d" % (ROOT, Prompt.count)
        self.work = work
        super().__init__(store.bus, self.path)

    @dbus.service.method(SECRET + "Prompt", "s", "", sender_keyword="sender")
    def Prompt(self, _window, sender=None):
        GLib.idle_add(self.run, sender)

    def run(self, sender):
        done = self.work(sender)
        if done is not None:
            result = done if isinstance(done, dbus.ObjectPath) else dbus.String("")
            self.Completed(done is False, result)
            self.remove_from_connection()

    @dbus.service.method(SECRET + "Prompt", "", "")
    def Dismiss(self):
        self.Completed(True, dbus.String(""))
        self.remove_from_connection()

    @dbus.service.signal(SECRET + "Prompt", "bv")
    def Completed(self, dismissed, result):
        pass


class Session(dbus.service.Object):
    def __init__(self, path, key):
        self.key = key
        super().__init__(store.bus, path)

    def cipher(self, iv):
        return Cipher(algorithms.AES(self.key), modes.CBC(iv), default_backend())

    def seal(self, value):
        pad = 16 - len(value) % 16
        iv = secrets.token_bytes(16)
        with_padding = value + bytes([pad]) * pad
        encryptor = self.cipher(iv).encryptor()
        return iv, encryptor.update(with_padding) + encryptor.finalize()

    def open(self, iv, sealed):
        decryptor = self.cipher(iv).decryptor()
        value = decryptor.update(sealed) + decryptor.finalize()
        return value[: -value[-1]]


class Item(Base):
    def __init__(self, path, attributes):
        self.path, self.attributes, self.value = path, attributes, b""
        super().__init__(store.bus, path)

    def locked(self, client):
        return (
            store.locked or client in store.refused or (client, self.path) not in store.allowed
        )

    @dbus.service.method(SECRET + "Item", "o", "(oayays)", sender_keyword="sender")
    def GetSecret(self, session, sender=None):
        store.look()
        if self.locked(sender):
            raise Failed("IsLocked")
        if session not in store.sessions:
            raise Failed("NoSession")
        iv, sealed = store.sessions[session].seal(self.value)
        content = "application/octet-stream"
        return dbus.Struct((session, dbus.ByteArray(iv), dbus.ByteArray(sealed), content), signature="oayays")

    @dbus.service.method(SECRET + "Item", "", "o")
    def Delete(self):
        def delete(_client):
            shows("delete")
            if answer() == "wait":
                return None
            if answer() != "allow":
                return False
            del store.items[self.path]
            self.remove_from_connection()
            return True

        return dbus.ObjectPath(Prompt(delete).path)


class Database(Base):
    def __init__(self):
        super().__init__(store.bus, DATABASE)

    def locked(self, _client):
        return store.locked

    @dbus.service.method(SECRET + "Collection", "a{sv}(oayays)b", "oo", byte_arrays=True)
    def CreateItem(self, properties, secret, replace):
        attributes = dict(properties[SECRET + "Item.Attributes"])
        session, iv, sealed, _content = secret

        def create(client):
            found = store.search(attributes) if replace else []
            if found:
                item = found[0]
            else:
                store.made += 1
                item = Item("%s/i%d" % (DATABASE, store.made), attributes)
                store.items[item.path] = item
                store.allowed.add((client, item.path))
            if item.locked(client) and store.ask(client, [item]) is not True:
                return False
            # Not an error the client could see, just a prompt that the person seems to dismiss.
            if session not in store.sessions:
                return False
            item.value = store.sessions[session].open(bytes(iv), bytes(sealed))
            return dbus.ObjectPath(item.path, variant_level=1)

        return dbus.ObjectPath("/"), dbus.ObjectPath(Prompt(create).path)


class Store(dbus.service.Object):
    def __init__(self, bus):
        self.bus, self.locked, self.made = bus, False, 0
        self.items, self.sessions = {}, {}
        self.allowed, self.denied, self.refused = set(), set(), set()
        super().__init__(bus, ROOT)
        bus.add_signal_receiver(self.left, "NameOwnerChanged", "org.freedesktop.DBus")

    def left(self, name, _old, new):
        if not new:
            self.allowed = {(client, path) for client, path in self.allowed if client != name}

    def look(self):
        if took("forget"):
            self.allowed.clear()
            self.denied.clear()
            self.refused.clear()
        if took("lock"):
            self.locked = True

    def search(self, attributes):
        wanted = attributes.items()
        return [] if self.locked else [i for i in self.items.values() if wanted <= i.attributes.items()]

    def ask(self, client, items):
        """The person is asked once, about all of them, but not about what they have denied."""
        pairs = {(client, item.path) for item in items}
        if client in self.refused or pairs & self.denied:
            return False
        shows("access %d" % len(items))
        if answer() == "deny":
            self.denied |= pairs
        if answer() == "deny-all":
            self.refused.add(client)
        if answer() != "allow":
            return None if answer() == "wait" else False
        self.allowed |= pairs
        return True

    @dbus.service.method(SECRET + "Service", "sv", "vo", byte_arrays=True)
    def OpenSession(self, algorithm, theirs):
        assert algorithm == "dh-ietf1024-sha256-aes128-cbc-pkcs7", algorithm
        private = secrets.randbits(1000)
        shared = pow(int.from_bytes(bytes(theirs), "big"), private, PRIME).to_bytes(128, "big")
        extracted = hmac.new(bytes(32), shared, hashlib.sha256).digest()
        key = hmac.new(extracted, b"\x01", hashlib.sha256).digest()[:16]
        path = dbus.ObjectPath("%s/session/s%s" % (ROOT, secrets.token_hex(8)))
        self.sessions[path] = Session(path, key)
        ours = pow(2, private, PRIME).to_bytes(128, "big")
        return dbus.ByteArray(ours, variant_level=1), path

    @dbus.service.method(SECRET + "Service", "s", "o")
    def ReadAlias(self, name):
        return dbus.ObjectPath(DATABASE if name == "default" else "/")

    @dbus.service.method(SECRET + "Service", "a{ss}", "aoao", sender_keyword="sender")
    def SearchItems(self, attributes, sender=None):
        self.look()
        if self.locked:
            shows("search")
        found = self.search(dict(attributes))
        locked = [dbus.ObjectPath(i.path) for i in found if i.locked(sender)]
        unlocked = [dbus.ObjectPath(i.path) for i in found if not i.locked(sender)]
        return dbus.Array(unlocked, signature="o"), dbus.Array(locked, signature="o")

    @dbus.service.method(SECRET + "Service", "ao", "aoo", sender_keyword="sender")
    def Unlock(self, paths, sender=None):
        self.look()
        items = [self.items[path] for path in paths if path in self.items]
        closed = [item for item in items if item.locked(sender)]
        if not self.locked and not closed:
            return dbus.Array(paths, signature="o"), dbus.ObjectPath("/")

        def unlock(client):
            if self.locked:
                shows("password")
                if answer() != "allow":
                    return None if answer() == "wait" else False
                self.locked = False
            still = [item for item in closed if item.locked(client)]
            return self.ask(client, still) if still else True

        return dbus.Array([], signature="o"), dbus.ObjectPath(Prompt(unlock).path)


if not os.environ["DBUS_SESSION_BUS_ADDRESS"].startswith("unix:path=%s/" % DIR):
    sys.exit("not in a private session")

dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
session_bus = dbus.SessionBus()
store = Store(session_bus)
database = Database()
name = dbus.service.BusName("org.freedesktop.secrets", session_bus)
GLib.MainLoop().run()
