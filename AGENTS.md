# hob_secure_store: instructions for people and agents

You're in **hob_secure_store**, a hob plugin: passwords and tokens in the system's own store. How
hob is worked on (tests, reviews, what not to write) is in
[hob's AGENTS.md](https://github.com/GenericJam/hob/blob/main/AGENTS.md) and holds here too. This
file has what is particular to this package.

## Never touch the keyring of the person at the machine

- `mix test` stays in the VM, with `HobSecureStore.Memory`. Don't call `HobSecureStore.Native` or
  the NIF from a test that isn't tagged `keyring`, or from `iex` to try something.
- `mix test.keyring` runs the tagged tests in private D-Bus sessions. Use `test/keyring/run.sh` for
  anything that needs a real store.
- Unsetting `DBUS_SESSION_BUS_ADDRESS` is **not** enough: D-Bus clients then use
  `$XDG_RUNTIME_DIR/bus`, the same desktop session. `System.put_env/2` isn't enough either: the
  native library reads the environment the VM was started with.

## Never show a secret

- No value, and nothing of the wrong type that was passed as one, in an exception, a log line or a
  self-test's answer. An Erlang stack trace keeps the arguments of a call that failed, so whatever a
  backend raises stops in `HobSecureStore.call/3`.
- An error's text from a D-Bus service is never passed on, only its name.
- `status/0` has no keys and no values.

## The rest

- **No fallback.** A store that can't be used is an error. Nothing is written anywhere else.
- `get/1`, `put/2` and `delete/1` keep the names and results of `MobSecureStore`.
- `HobSecureStore.entry_id/2` and the attributes in `linux.rs` name what people have already
  stored. Changing either loses their values.
- `mix ci` checks the Rust for the machine it runs on. After a change to `macos.rs` or `windows.rs`,
  run `cargo clippy --target` for `aarch64-apple-darwin` and `x86_64-pc-windows-msvc`: it works from
  Linux, once `rustup target add` has fetched them. That shows it compiles, not that it works.
- `:hob_core` in `mix.exs` is a path to hob's new modules, for tests only. It becomes the `hob`
  package once there is one.
