//! The systems' own password stores, for `HobSecureStore.NIF`.
//!
//! Each system's module has the same three functions. `service` is the app and `id` the entry,
//! both plain ASCII made in Elixir, so no store sees a name it could cut short or mix up.
//! `timeout` is for Linux; the others have limits of their own.

use std::time::Duration;

use rustler::{Atom, Binary, Encoder, Env, NewBinary, Term};

#[cfg(target_os = "linux")]
#[path = "linux.rs"]
mod store;
#[cfg(target_os = "macos")]
#[path = "macos.rs"]
mod store;
#[cfg(windows)]
#[path = "windows.rs"]
mod store;

mod atoms {
    rustler::atoms! {
        ok,
        error,
        secure_store_unavailable,
        locked,
        permission_denied,
        timeout,
        dbus,
        sec,
        win32,
    }
}

/// Why a store didn't do what it was asked. Never holds a secret, so it can be logged.
#[allow(dead_code)] // No system has all of these.
enum Failure {
    /// There is no store to talk to.
    Unavailable,
    /// The store is there, but needs the person first, who can't be asked from here.
    Locked,
    PermissionDenied,
    /// The store, or the person it asked, didn't answer in time.
    Timeout,
    /// The name of a D-Bus error, or our own text for an answer that makes no sense.
    Dbus(String),
    /// An `OSStatus` of macOS's Security framework.
    Sec(i32),
    /// A Windows error code.
    Win32(u32),
}

impl Encoder for Failure {
    fn encode<'a>(&self, env: Env<'a>) -> Term<'a> {
        match self {
            Self::Unavailable => atoms::secure_store_unavailable().encode(env),
            Self::Locked => atoms::locked().encode(env),
            Self::PermissionDenied => atoms::permission_denied().encode(env),
            Self::Timeout => atoms::timeout().encode(env),
            Self::Dbus(name) => (atoms::dbus(), name).encode(env),
            Self::Sec(status) => (atoms::sec(), status).encode(env),
            Self::Win32(code) => (atoms::win32(), code).encode(env),
        }
    }
}

// The stores answer over IPC, and can take as long as a person takes to answer a dialog.
#[rustler::nif(schedule = "DirtyIo")]
fn store_get<'a>(env: Env<'a>, service: &str, id: &str, timeout_ms: u64) -> Term<'a> {
    match store::get(service, id, Duration::from_millis(timeout_ms)) {
        Ok(Some(value)) => {
            let mut binary = NewBinary::new(env, value.len());
            binary.as_mut_slice().copy_from_slice(&value);
            (atoms::ok(), Binary::from(binary)).encode(env)
        }
        Ok(None) => atoms::error().encode(env),
        Err(failure) => (atoms::error(), failure).encode(env),
    }
}

#[rustler::nif(schedule = "DirtyIo")]
fn store_put<'a>(
    env: Env<'a>,
    service: &str,
    id: &str,
    timeout_ms: u64,
    value: Binary<'a>,
) -> Term<'a> {
    done(
        env,
        store::put(
            service,
            id,
            value.as_slice(),
            Duration::from_millis(timeout_ms),
        ),
    )
}

#[rustler::nif(schedule = "DirtyIo")]
fn store_delete<'a>(env: Env<'a>, service: &str, id: &str, timeout_ms: u64) -> Term<'a> {
    done(
        env,
        store::delete(service, id, Duration::from_millis(timeout_ms)),
    )
}

fn done(env: Env<'_>, result: Result<(), Failure>) -> Term<'_> {
    match result {
        Ok(()) => Atom::encode(&atoms::ok(), env),
        Err(failure) => (atoms::error(), failure).encode(env),
    }
}

rustler::init!("Elixir.HobSecureStore.NIF");
