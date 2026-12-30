# The `keyring` tests use a real store. test/keyring/run.sh runs them, in a session of their own.
ExUnit.start(exclude: [:keyring])

# The rest never leaves the VM, whatever the machine they run on has.
if System.get_env("HOB_KEYRING_SCENARIO") == nil do
  Application.put_env(:hob_secure_store, :backend, HobSecureStore.Memory)
end

Application.put_env(:hob_secure_store, :service, "com.example.hob-secure-store-test")
