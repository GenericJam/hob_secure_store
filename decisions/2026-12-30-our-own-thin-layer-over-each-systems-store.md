# Our own thin layer over each system's store

- Date: 2026-12-30
- Status: accepted; run on GNOME Keyring on Linux, and in part on macOS

## Context

The `keyring` crate covers all three systems with one API, and is the obvious choice. Compared on
2026-12-30, counting every crate in a Linux build with `cargo tree`:

| Linux part | Crates | Licence | |
|---|---|---|---|
| `keyring` 3.6, D-Bus library in C | 60 | MIT or Apache-2.0 | Needs libdbus; unlocks by itself |
| `keyring` 3.6, in Rust | 110 | MIT or Apache-2.0 | Unlocks by itself |
| `oo7` 0.7 | 97 | MIT | Brings portals and an encrypted file store |
| `secret-service` 6.0 | 62 | MIT or Apache-2.0 | Released 2026-11-22 |

All are maintained. `keyring` unlocks a locked keyring on its own, which opens a password dialog and
blocks the caller until someone answers. Its version 4 was split into several packages, and a
version 5 is in alpha.

## Decision

- **Linux:** `secret-service`, the layer `keyring` itself uses. The session is always the encrypted
  kind (`Dh`); a service that can't do it is an error.
- **macOS:** `security-framework`'s generic passwords. **Windows:** `windows-sys` and the three
  `Cred*W` calls. Each is about a hundred lines.
- **`get`, `put` and `delete` never open a dialog to unlock something.** They answer `:locked`, and
  the app calls `unlock/0` when the person has clicked something that explains the question. Some
  stores ask about a single change, such as "delete this entry?"; that they may do.
- **One D-Bus connection is kept.** KeePassXC locks each entry for every client that may not read
  it, also in an open database, and a client is a connection. With a new connection for each call,
  `put` said `:ok` and `get` always `:locked`. Before each use we compare the store's unique bus name
  with the one we connected to: a store that was started again doesn't know our session, and
  KeePassXC reports that as if the person had said no. An entry we find locked is unlocked if the store does
  that without a question.
- **Values go to the default keyring and are looked for in all,** the default one first. A person
  who makes another keyring the default isn't signed out, and `delete/1` leaves no copy behind.
- **Each call runs on a thread of its own,** not on a dirty scheduler. There are ten of those, and
  files and SQLite need them: ten calls that waited for an answer held up `File.stat/1` for as long
  as they waited. The caller waits with a time limit, on every system.
- **A value over Windows's 2,560 bytes is refused**, not split over several entries: a crash between
  two writes would leave half a secret, and `delete/1` would have to find the pieces.
- **Entries are named by a hash** of service and key, made in Elixir. D-Bus strings can't hold a NUL
  and Credential Manager ignores case, so plain names could fail or collide.
- **No file backend**, not even for tests, which use `HobSecureStore.Memory`. mob has one for
  development on the host. Here the host is the target, and a file is what this package exists to
  avoid.

### Which Keychain on macOS

macOS has two, and Apple's technical note
[TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains) recommends the
newer data protection Keychain. We use the older, file-based one, which is what the API uses when
nothing else is asked for:

- The data protection Keychain needs an entitlement that a provisioning profile allows, in something
  built like an app. An Erlang VM started from a terminal has neither, so nothing would work in
  development.
- The file-based one works for any program. Apple calls it "on the road to deprecation".

Access follows an app's designated requirement
([TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)).
With a Developer ID that stays the same over updates. Unsigned code has none, and an ad-hoc
signature's changes with every build. hob_dev signs the VM as `<app id>.beam.smp`, so two apps should
stay apart. Seen on a Mac so far: an entry made from `iex` may be read by that one `beam.smp`, which
has an ad-hoc signature and is known by its code hash. The rest hasn't been tried yet;
`docs/check-on-macos.md` does.

## Consequences

- An app has to offer `unlock/0` somewhere, or a person with a locked keyring is stuck.
- With a store that gives permission for each entry, the person is asked once after every start.
- Moving to the data protection Keychain later means moving what people have stored.
- On macOS and Windows a call that gave up leaves its thread waiting for the system. An app that
  retries for hours with a dialog open collects threads.
- In a password manager an entry shows the app but not the key.
- An app can work on Linux with a value that Windows refuses. `status/0` and the README say so.
