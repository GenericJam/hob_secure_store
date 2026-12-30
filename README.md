# hob_secure_store

Passwords and tokens for [hob](https://github.com/GenericJam/hob) apps, kept in the system's own
store: the Secret Service on Linux (GNOME Keyring, KWallet, KeePassXC), the Keychain on macOS,
Credential Manager on Windows.

**What works today:** it is tested on Linux, against a real GNOME Keyring. The macOS and Windows
code compiles for its targets and has never been run. It isn't on Hex yet.

```elixir
:ok = HobSecureStore.put("api_token", token)
{:ok, ^token} = HobSecureStore.get("api_token")
:ok = HobSecureStore.delete("api_token")
:error = HobSecureStore.get("api_token")
```

The functions and results are those of
[mob_secure_store](https://github.com/GenericJam/mob_secure_store), so code shared with a phone app
can use either.

## Installing

```elixir
# mix.exs. Building it needs Rust 1.91 or newer.
{:hob_secure_store, github: "GenericJam/hob_secure_store"}

# config/config.exs
config :hob, :plugins, [:hob_secure_store]
config :hob_secure_store, service: "com.example.my_app"

# config/test.exs
config :hob_secure_store, backend: HobSecureStore.Memory
```

`service` is required: all of a person's apps share one store, and it keeps them apart. Use the
app's identifier and don't change it later, because values stored under the old one aren't found
under the new one.

## Results

| Call | Returns |
|---|---|
| `put(key, value)` | `:ok` or `{:error, reason}` |
| `get(key)` | `{:ok, value}`, `:error` when nothing is stored there, or `{:error, reason}` |
| `delete(key)` | `:ok`, also when nothing was there, or `{:error, reason}` |
| `status()` | A map: which store, whether it can be used, and if not, why |

Keys are non-empty UTF-8 strings; values are any binary.

| Reason | |
|---|---|
| `:secure_store_unavailable` | No store is running, it has no default keyring, or the native library didn't load |
| `:locked` | The person has to unlock the store first |
| `:permission_denied` | The person or the system said no |
| `:timeout` | Linux only: no answer for a minute |
| `{:value_too_large, 2560}` | Windows only: Credential Manager takes at most 2,560 bytes |
| `{:dbus, name}`, `{:sec, status}`, `{:win32, code}` | Any other error of the system |

There is no fallback: when the store can't be used, nothing is written anywhere.

## Good to know

- **Linux:** a person who logs in without a password, with automatic login, often has a locked
  keyring. The store then says `:locked`; it doesn't ask for the password.
- **Windows:** if your sign-in tokens can be longer than 2,560 bytes, store an encryption key here
  and the encrypted token in a file or the database.
- **macOS:** in development the Keychain knows your app as the Erlang VM, so the system may ask
  before it lets a new build read an old value.
- The store keeps values from other people on the same machine. Other programs of the same person
  can usually read them on Linux and Windows. On Linux they are only encrypted on disk if the
  keyring has a password: GNOME Keyring writes one with an empty password as plain text.
- Calls take some milliseconds, and can wait for a person. Make them in a task, not in a window's
  callback, and give the task a function: `Task.async(fn -> HobSecureStore.put(key, value) end)`.
  A task made with `Task.async(HobSecureStore, :put, [key, value])` logs the value if it crashes.
- Keep values out of window assigns and process state, which hob's inspector and crash reports show.

## Working on it

`mix setup`, then `mix ci`. On Linux that ends with `mix test.keyring`, which starts a GNOME Keyring
of its own in a private D-Bus session and never touches yours. It needs `gnome-keyring`,
`dbus-run-session` and `gdbus`, and says so if they are missing.

## Licence

MIT; see [LICENSE](LICENSE).
