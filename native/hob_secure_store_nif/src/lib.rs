use rustler::types::atom;
use rustler::{Binary, Encoder, Env, NewBinary, NifResult, Term};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

#[cfg(target_os = "linux")]
mod linux;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "windows")]
mod windows;

rustler::atoms! {
    not_found,
    secure_store_unavailable,
    locked,
    permission_denied,
    invalid_argument,
    value_too_large,
    dbus,
    sec,
    win32,
    linux,
    macos,
    windows,
    unknown,
}

#[derive(Debug)]
pub(crate) enum StoreError {
    Unavailable,
    Locked,
    PermissionDenied,
    InvalidArgument(&'static str),
    #[cfg_attr(not(target_os = "windows"), allow(dead_code))]
    ValueTooLarge {
        size: usize,
        max: usize,
    },
    #[cfg(target_os = "linux")]
    Dbus(String),
    #[cfg(target_os = "macos")]
    Sec(i32),
    #[cfg(target_os = "windows")]
    Win32(u32),
}

impl StoreError {
    fn to_term<'a>(&self, env: Env<'a>) -> Term<'a> {
        let reason = match self {
            Self::Unavailable => secure_store_unavailable().encode(env),
            Self::Locked => locked().encode(env),
            Self::PermissionDenied => permission_denied().encode(env),
            Self::InvalidArgument(msg) => (invalid_argument(), *msg).encode(env),
            Self::ValueTooLarge { size, max } => (value_too_large(), *size, *max).encode(env),
            #[cfg(target_os = "linux")]
            Self::Dbus(msg) => (dbus(), msg.as_str()).encode(env),
            #[cfg(target_os = "macos")]
            Self::Sec(code) => (sec(), *code).encode(env),
            #[cfg(target_os = "windows")]
            Self::Win32(code) => (win32(), *code).encode(env),
        };
        (atom::error(), reason).encode(env)
    }
}

/// Length-prefixed SHA-256 hex digest of `(service, key)`.
///
/// Prevents delimiter collisions (`"a:b"+"c"` vs `"a"+"b:c"`), NUL truncation
/// in C/Win32 strings, and target-name length limits across all OS stores.
#[cfg_attr(
    not(any(target_os = "linux", target_os = "macos", target_os = "windows")),
    allow(dead_code)
)]
pub(crate) fn entry_id(service: &str, key: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update((service.len() as u64).to_be_bytes());
    hasher.update(service.as_bytes());
    hasher.update((key.len() as u64).to_be_bytes());
    hasher.update(key.as_bytes());
    hex::encode(hasher.finalize())
}

#[cfg_attr(not(target_os = "linux"), allow(dead_code))]
pub(crate) fn service_id(service: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update((service.len() as u64).to_be_bytes());
    hasher.update(service.as_bytes());
    hex::encode(hasher.finalize())
}

#[cfg_attr(not(any(target_os = "linux", target_os = "windows")), allow(dead_code))]
pub(crate) fn sanitize_label(service: &str, max_chars: usize) -> String {
    let cleaned: String = service
        .chars()
        .filter(|ch| !ch.is_control())
        .take(max_chars)
        .collect();
    if cleaned.is_empty() {
        "hob_secure_store".to_owned()
    } else {
        cleaned
    }
}

fn validate_service_and_key(service: &str, key: &str) -> Result<(), StoreError> {
    if service.is_empty() {
        return Err(StoreError::InvalidArgument("service must be non-empty"));
    }
    if key.is_empty() {
        return Err(StoreError::InvalidArgument("key must be non-empty"));
    }
    Ok(())
}

#[rustler::nif]
fn available() -> bool {
    true
}

#[rustler::nif]
fn platform(env: Env<'_>) -> Term<'_> {
    #[cfg(target_os = "linux")]
    return linux().encode(env);
    #[cfg(target_os = "macos")]
    return macos().encode(env);
    #[cfg(target_os = "windows")]
    return windows().encode(env);
    #[cfg(not(any(target_os = "linux", target_os = "macos", target_os = "windows")))]
    return unknown().encode(env);
}

#[rustler::nif(schedule = "DirtyIo")]
fn store_get<'a>(env: Env<'a>, service: String, key: String) -> NifResult<Term<'a>> {
    if let Err(err) = validate_service_and_key(&service, &key) {
        return Ok(err.to_term(env));
    }

    match platform_get(&service, &key) {
        Ok(Some(secret)) => {
            let mut bin = NewBinary::new(env, secret.len());
            bin.as_mut_slice().copy_from_slice(&secret);
            let term: Term<'a> = bin.into();
            Ok((atom::ok(), term).encode(env))
        }
        Ok(None) => Ok(not_found().encode(env)),
        Err(err) => Ok(err.to_term(env)),
    }
}

#[rustler::nif(schedule = "DirtyIo")]
fn store_put<'a>(
    env: Env<'a>,
    service: String,
    key: String,
    value: Binary<'a>,
) -> NifResult<Term<'a>> {
    if let Err(err) = validate_service_and_key(&service, &key) {
        return Ok(err.to_term(env));
    }

    let secret = Zeroizing::new(value.as_slice().to_vec());
    match platform_put(&service, &key, &secret) {
        Ok(()) => Ok(atom::ok().encode(env)),
        Err(err) => Ok(err.to_term(env)),
    }
}

#[rustler::nif(schedule = "DirtyIo")]
fn store_delete<'a>(env: Env<'a>, service: String, key: String) -> NifResult<Term<'a>> {
    if let Err(err) = validate_service_and_key(&service, &key) {
        return Ok(err.to_term(env));
    }

    match platform_delete(&service, &key) {
        Ok(()) => Ok(atom::ok().encode(env)),
        Err(err) => Ok(err.to_term(env)),
    }
}

fn platform_get(service: &str, key: &str) -> Result<Option<Zeroizing<Vec<u8>>>, StoreError> {
    #[cfg(target_os = "linux")]
    return linux::get(service, key);
    #[cfg(target_os = "macos")]
    return macos::get(service, key);
    #[cfg(target_os = "windows")]
    return windows::get(service, key);
    #[cfg(not(any(target_os = "linux", target_os = "macos", target_os = "windows")))]
    {
        let _ = (service, key);
        Err(StoreError::Unavailable)
    }
}

fn platform_put(service: &str, key: &str, value: &[u8]) -> Result<(), StoreError> {
    #[cfg(target_os = "linux")]
    return linux::put(service, key, value);
    #[cfg(target_os = "macos")]
    return macos::put(service, key, value);
    #[cfg(target_os = "windows")]
    return windows::put(service, key, value);
    #[cfg(not(any(target_os = "linux", target_os = "macos", target_os = "windows")))]
    {
        let _ = (service, key, value);
        Err(StoreError::Unavailable)
    }
}

fn platform_delete(service: &str, key: &str) -> Result<(), StoreError> {
    #[cfg(target_os = "linux")]
    return linux::delete(service, key);
    #[cfg(target_os = "macos")]
    return macos::delete(service, key);
    #[cfg(target_os = "windows")]
    return windows::delete(service, key);
    #[cfg(not(any(target_os = "linux", target_os = "macos", target_os = "windows")))]
    {
        let _ = (service, key);
        Err(StoreError::Unavailable)
    }
}

rustler::init!("Elixir.HobSecureStore.NIF");

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entry_id_prevents_delimiter_collisions() {
        assert_ne!(entry_id("a:b", "c"), entry_id("a", "b:c"));
        assert_ne!(entry_id("ab", "c"), entry_id("a", "bc"));
        assert_ne!(entry_id("app", "k\0a"), entry_id("app", "k\0b"));
        assert_ne!(entry_id("app1", "token"), entry_id("app2", "token"));
        assert_eq!(entry_id("app", "token").len(), 64);
    }

    #[test]
    fn sanitize_label_strips_control_chars_and_falls_back() {
        assert_eq!(sanitize_label("com.example\0.app\n", 64), "com.example.app");
        assert_eq!(sanitize_label("\0\n", 64), "hob_secure_store");
    }
}
