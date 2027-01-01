# Check hob_secure_store on Windows

This finds out whether the package works, and whether what the README says about Windows is true. Steps 1
to 3 and 5 passed on Windows 11 (10.0.26300), and step 4 from a new process, without signing out. Please
answer each numbered step with what you saw, and with the Windows version.

These steps store values in your Credential Manager, under names that start with `com.example.hob`.
The last step removes them.

Set up: Erlang 29.1.2, Elixir 1.20.1, and Rust 1.91 or newer with the MSVC build tools. Then:

```powershell
git clone https://github.com/GenericJam/hob_secure_store
cd hob_secure_store
mix deps.get
mix test
iex -S mix
```

`mix test` stays in memory and touches no Credential Manager; all of it should pass. The rest is typed
in `iex`.

1. **It works at all.**

   ```elixir
   Application.put_env(:hob_secure_store, :service, "com.example.hob-check")
   HobSecureStore.SelfTest.run(%{platform: :windows})        # expect :pass
   HobSecureStore.status()              # expect available?: true, max_value_size: 2560

   for value <- ["", <<0, 255>>, :crypto.strong_rand_bytes(2560)] do
     :ok = HobSecureStore.put("round trip", value)
     {:ok, ^value} = HobSecureStore.get("round trip")
     :ok = HobSecureStore.delete("round trip")
     :error = HobSecureStore.get("round trip")
   end

   HobSecureStore.unlock()                                   # expect :ok
   ```

2. **Too large.** `HobSecureStore.put("large", :crypto.strong_rand_bytes(2561))`: expect
   `{:error, {:value_too_large, 2560}}`, and `get("large")` then `:error`.
3. **Names that differ only in case stay apart.** Put different values under `"Token"` and `"token"`,
   and get both.
4. **It lasts, and stays on the machine.** Put a value, sign out of Windows and in again, and get it
   from a new process. `cmdkey /list` should show `com.example.hob-check/` and a long hash, with
   "Local machine persistence".
5. **Two apps stay apart.** Change the service to `"com.example.hob-other"` and get the same key:
   expect `:error`.
6. **Over ssh with a key** (no password typed): expect `{:error, :secure_store_unavailable}`. If it is
   `{:error, {:win32, n}}`, note the number.
7. **Another Windows user** on the same machine gets the same key: expect `:error`.
8. **Clean up:** delete the entries, or `cmdkey /delete:NAME` for each.
