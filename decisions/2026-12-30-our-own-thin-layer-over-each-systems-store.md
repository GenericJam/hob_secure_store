# Our own thin layer over each system's store

- Date: 2026-12-30
- Status: accepted; only Linux has been run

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

- **Linux:** `secret-service`, the layer `keyring` itself uses. We check for a locked or missing
  keyring first and return an error. The session is always the encrypted kind (`Dh`); a service
  that can't do it is an error. One deadline covers a whole call (`async-io`, 8 more crates),
  because neither crate limits how long it connects or waits for a person's answer.
- **macOS:** `security-framework`'s generic passwords. **Windows:** `windows-sys` and the three
  `Cred*W` calls. Each is under a hundred lines.
- **A value over Windows's 2,560 bytes is refused**, not split over several entries: a crash between
  two writes would leave half a secret, and `delete/1` would have to find the pieces.
- **Entries are named by a hash** of service and key, made in Elixir. D-Bus strings can't hold a NUL
  and Credential Manager ignores case, so plain names could fail or collide.
- **No file backend**, not even for tests, which use `HobSecureStore.Memory`. mob has one for
  development on the host. Here the host is the target, and a file is what this package exists to
  avoid.

## Consequences

- A person whose keyring is locked gets `:locked` from the app, and has to unlock it elsewhere.
  Asking for it would be a new function that the app calls on purpose.
- In a password manager an entry shows the app but not the key.
- An app can work on Linux with a value that Windows refuses. `status/0` and the README say so.
