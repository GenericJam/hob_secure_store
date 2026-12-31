# Check hob_secure_store on a Mac

Steps 1 and 2 have been done; the answers are in issue 1. This finds out whether the rest works, and whether what
the README says about macOS is true. Please answer each numbered step with what you saw, word for
word where there is a dialog, and with the macOS version and chip.

These steps store values in your login Keychain, under services that start with `com.example.hob`.
The last step removes them.

Set up: Erlang 29.1.2, Elixir 1.20.1 and Rust 1.91 or newer. Then:

```bash
git clone https://github.com/GenericJam/hob_secure_store
cd hob_secure_store
mix deps.get
mix test
iex -S mix
```

`mix test` stays in memory and touches no Keychain; all of it should pass. The rest is typed in `iex`.

1. **It works at all.**

   ```elixir
   Application.put_env(:hob_secure_store, :service, "com.example.hob-check")
   HobSecureStore.SelfTest.run(%{platform: :macos})          # expect :pass
   HobSecureStore.status()                                   # expect available?: true

   for value <- ["", <<0, 255>>, :crypto.strong_rand_bytes(100_000)] do
     :ok = HobSecureStore.put("round trip", value)
     {:ok, ^value} = HobSecureStore.get("round trip")
     :ok = HobSecureStore.delete("round trip")
     :error = HobSecureStore.get("round trip")
   end

   HobSecureStore.unlock()                                   # expect :ok, no dialog
   ```

2. **Two apps stay apart.** Put a value under `"token"`, change the service to
   `"com.example.hob-other"`, get `"token"`: expect `:error`. In Keychain Access, find the entry:
   what do its name, account and access list say?
3. **An update keeps access.** Build a release of a small app that uses the package, sign it with
   a Developer ID, and put a value. Change the app, build and sign it again with the same identity,
   and get the value: expect no dialog.
4. **The same with an ad-hoc signature** (`codesign -s -`): expect a dialog after the change. Press
   **Deny**: which result does `get` give? Expect `{:error, :permission_denied}`. If it is
   `{:error, {:sec, n}}`, note the number.
5. **A question that nobody answers.** Get to that dialog again and leave it. Expect
   `{:error, :timeout}` after 60 seconds, with the app's window still drawing meanwhile. Then answer
   the dialog: does the next `get` work, and is there anything in the log or the caller's mailbox?
6. **A locked Keychain.** `security lock-keychain`, then `get` and `put`: note the dialog and the
   result, also after Cancel.
7. **Over ssh**, with the Keychain locked: expect `{:error, :locked}` from `get` and `put`, at once.
8. **A blocked store doesn't block the app.** With the dialog of step 4 open, start 20 `get` calls
   in tasks, and time `File.stat(".")`: expect about a millisecond.
9. **Clean up:** delete the entries, or remove them in Keychain Access.
