# No packaging facts: the library links nothing but the systems' own, the login Keychain needs no
# entitlement outside the App Sandbox, and a Debian dependency on one keyring would be wrong for
# everyone who uses another.
%{
  plugin_spec_version: 1,
  name: :hob_secure_store,
  kind: :service,
  description: "Keeps passwords and tokens in the system's own store.",
  nifs: [HobSecureStore.NIF],
  selftest: HobSecureStore.SelfTest
}
