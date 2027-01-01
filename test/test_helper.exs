# The `keyring` and `credential_manager` tests use a real store. test/keyring/run.sh runs the first, in
# a session of their own, and CI the others, on a Windows machine that is nobody's.
ExUnit.start(exclude: [:keyring, :credential_manager])

# The rest never leaves the VM, whatever the machine they run on has.
if System.get_env("HOB_KEYRING_SCENARIO") == nil do
  Application.put_env(:hob_secure_store, :backend, HobSecureStore.Memory)
end

Application.put_env(:hob_secure_store, :service, "com.example.hob-secure-store-test")
