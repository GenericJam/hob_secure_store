//! The systems' own password stores, for `HobSecureStore.NIF`.
//!
//! Each system's module has the same three functions. `service` is the app and `id` the entry,
//! both plain ASCII made in Elixir, so no store sees a name it could cut short or mix up.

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
    /// The store is there, but the person hasn't unlocked it.
    Locked,
    PermissionDenied,
    /// The name of a D-Bus error.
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
            Self::Dbus(name) => (atoms::dbus(), name).encode(env),
            Self::Sec(status) => (atoms::sec(), status).encode(env),
            Self::Win32(code) => (atoms::win32(), code).encode(env),
        }
    }
}

// The stores answer over IPC, and can take as long as a person takes to answer a dialog.
#[rustler::nif(schedule = "DirtyIo")]
fn store_get<'a>(env: Env<'a>, service: &str, id: &str) -> Term<'a> {
    match store::get(service, id) {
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
fn store_put<'a>(env: Env<'a>, service: &str, id: &str, value: Binary<'a>) -> Term<'a> {
    done(env, store::put(service, id, value.as_slice()))
}

#[rustler::nif(schedule = "DirtyIo")]
fn store_delete<'a>(env: Env<'a>, service: &str, id: &str) -> Term<'a> {
    done(env, store::delete(service, id))
}

fn done(env: Env<'_>, result: Result<(), Failure>) -> Term<'_> {
    match result {
        Ok(()) => Atom::encode(&atoms::ok(), env),
        Err(failure) => (atoms::error(), failure).encode(env),
    }
}

rustler::init!("Elixir.HobSecureStore.NIF");
