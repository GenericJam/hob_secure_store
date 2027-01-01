# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this
project follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added


- `HobSecureStore.get/1`, `put/2`, `delete/1`, `unlock/0`, `backend/0` and `status/0` over the Secret Service,
  the Keychain and Credential Manager, a store in memory for tests, and a self-test.

### Fixed

- On Windows `delete/1` could say `:ok` and the value was still there, and `put/2` could lose a value, if
  something else was stored or deleted at that moment. Windows loses such changes; now they take turns,
  also those of two programs.
- The native library loads on macOS 27. Rust before 1.98 strips release builds in a way that macOS 27
  refuses (rust-lang/rust#157750), so it isn't stripped any more.
