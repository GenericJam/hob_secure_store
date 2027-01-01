# hob_secure_store

Passwords and tokens for [hob](https://github.com/GenericJam/hob) apps, kept in the system's own
store: the Secret Service on Linux, the Keychain on macOS, Credential Manager on Windows.

**What has been tried:** GNOME Keyring 40 on Linux, where the tests use a real one, and a part on
macOS:

- On macOS (27.2.1, Apple silicon) storing, reading and deleting work on a real login Keychain, and
  two services don't see each other's values. Nothing that asks the person has been tried there:
  another signature, a locked Keychain. A packaged app hasn't either.
- On Windows 11 storing, reading and deleting work in a real Credential Manager, from 16 processes and
  two programs at once too, and two services don't see each other's values. A session over ssh and a
  second person on the machine haven't been tried.
- KeePassXC and KWallet haven't been tried. The code follows KeePassXC's rules as its source has
  them, and is tested against a fake that has the same rules.

It isn't on Hex yet.

```elixir
:ok = HobSecureStore.put("api_token", token)
{:ok, ^token} = HobSecureStore.get("api_token")
:ok = HobSecureStore.delete("api_token")
:error = HobSecureStore.get("api_token")
```

These functions and their results are those of
[mob_secure_store](https://github.com/GenericJam/mob_secure_store), so code shared with a phone app
can use either.

## Installing

```elixir
# mix.exs. Building it needs Rust 1.91 or newer.
{:hob_secure_store, github: "GenericJam/hob_secure_store"}

# config/config.exs
config :hob, :plugins, [:hob_secure_store]
config :hob_secure_store, service: "com.example.my_app"

# config/dev.exs: or signing out here signs out the installed app too
config :hob_secure_store, service: "com.example.my_app.dev"

# config/test.exs
config :hob_secure_store, backend: HobSecureStore.Memory
```

`service` is required: all of a person's apps share one store, and it keeps them apart. Use the
app's identifier and don't change it later, because values stored under the old one aren't found
under the new one. Two copies of an app with the same `service` share their values.

## Results

| Call | Returns |
|---|---|
| `put(key, value)` | `:ok` or `{:error, reason}` |
| `get(key)` | `{:ok, value}`, `:error` when nothing is stored there, or `{:error, reason}` |
| `delete(key)` | `:ok`, also when nothing was there, or `{:error, reason}` |
| `unlock()` | `:ok` or `{:error, reason}`, after asking the person if there is something to ask |
| `status()` | A map: which store, whether it can be used, and if not, why |

Keys are non-empty UTF-8 strings; values are any binary.

| Reason | |
|---|---|
| `:locked` | The person has to unlock the store, or this app's entries in it: offer `unlock/0`, and signing in again |
| `:secure_store_unavailable` | No store is running, it has no default keyring, or the native library didn't load |
| `:permission_denied` | The person or the system said no. From `unlock/0` also: the question couldn't be shown |
| `:timeout` | No answer for a minute, or for five from `unlock/0`. A change may still be made later |
| `{:value_too_large, 2560}` | Windows only: Credential Manager takes at most 2,560 bytes |
| `{:dbus, name}`, `{:sec, status}`, `{:win32, code}` | Any other error of the system |

There is no fallback: when the store can't be used, nothing is written anywhere.

## Keeping a secret out of the logs

The package keeps values out of its own errors, logs and status. After that it's up to the app,
because every process that holds a value can show it:

- **Use it where you read it,** and hand on only the outcome:

  ```elixir
  Task.async(fn ->
    with {:ok, token} <- HobSecureStore.get("api_token"), do: MyApp.Api.sign_in(token)
  end)
  ```

  A task that returns the token sends it to the window, and a window that crashes logs its last
  message.
- **Give a task a function,** not `Task.async(HobSecureStore, :put, [key, value])`: a task that
  crashes logs its arguments.
- **Keep it out of window assigns and process state,** which hob's inspector and crash logs show.
- **A crash dump (`erl_crash.dump`) has the memory of every process in it.** Start a released app
  with `ERL_CRASH_DUMP_BYTES=0` to have none. A process can keep itself out with
  `Process.flag(:sensitive, true)`.
- The VM can't wipe a value from memory, so it can also end up in swap.

## Good to know

**Linux**

- `:locked` is common for people with automatic login: nothing has unlocked their keyring. Offer a
  button that calls `unlock/0`. Don't call it on your own when the app starts: a password dialog
  that nobody asked for looks like an attack.
- `unlock/0` doesn't always help: a person can have forgotten the password of an old keyring that
  still has a copy of the value. So offer signing in again too. A new `put` goes to the default
  keyring, and `get` then finds it.
- A store such as KeePassXC also asks which app may read each entry, and forgets the answer when the
  app or the store quits. The app then needs `unlock/0` again, at least once after each start. By
  KeePassXC's source it also does after a call that ended in `:timeout`, and for every read if the
  person didn't let KeePassXC remember the answer. If they said no, it doesn't ask again until the
  app is restarted: `unlock/0` is `:permission_denied` at once, and after "Deny All & Future" so is
  `put`.
- Values are only encrypted on disk if the keyring has a password. GNOME Keyring writes one with an
  empty password as plain text.

**macOS** (from Apple's documents; what was tried is at the top)

- macOS asks the person by itself, and remembers which app may read a value by its signature. An app
  signed with a Developer ID should keep access after an update. An unsigned or ad-hoc signed one
  is a new app each time, so the person is asked again, and the call is an error if they refuse.
- In development the app is the Erlang VM. Any Elixir program run by the same Erlang can read what
  you store, and macOS asks again after you install another Erlang.
- Nothing can take back a question. After a minute the call gives up, and the dialog stays.

**Windows**

- If your sign-in tokens can be longer than 2,560 bytes, store an encryption key here and the
  encrypted token in a file or the database.
- Windows itself can lose one of two changes that are made at the same moment, and says that both were
  made. The programs of one sign-in that use this library take turns, which prevents it between them, unless
  some run as administrator and others don't. Any other program that changes its own passwords at that
  moment can still bring a deleted value back. So when somebody signs out, end the session on the
  server too: `delete/1` only takes the token off this machine.

**Everywhere**

- The store keeps values from other people on the same machine. Other programs of the same person
  can usually read them on Linux and Windows.
- Calls take some milliseconds, and can wait for a person. Make them in a task, not in a window's
  callback.

## Working on it

`mix setup`, then `mix ci`. On Linux that ends with `mix test.keyring`, which starts stores of its
own in private D-Bus sessions and never touches yours. It needs `gnome-keyring`,
`dbus-run-session`, `gdbus`, and Python with `dbus`, `gi` and `cryptography`, and says so if they are
missing. What to check on a Mac and on Windows is in
[docs](https://github.com/GenericJam/hob_secure_store/tree/main/docs).

## Licence

MIT; see [LICENSE](https://github.com/GenericJam/hob_secure_store/blob/main/LICENSE).
