//! The systems' own password stores, for `HobSecureStore.NIF`.
//!
//! Each system's module has the same four functions. `service` is the app and `id` the entry,
//! both plain ASCII made in Elixir, so no store sees a name it could cut short or mix up.
//! Only Linux can stop its work when `timeout` is over. macOS and Windows have no way to, so there
//! the caller stops waiting and the thread goes on until the system answers.

use std::{
    panic::{self, AssertUnwindSafe},
    thread,
    time::Duration,
};

use rustler::{Atom, Binary, Encoder, Env, LocalPid, NewBinary, OwnedEnv, Term};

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
    /// What we found was deleted before we could use it.
    Gone,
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
            Self::Gone => (atoms::dbus(), "no such object").encode(env),
            Self::Dbus(name) => (atoms::dbus(), name).encode(env),
            Self::Sec(status) => (atoms::sec(), status).encode(env),
            Self::Win32(code) => (atoms::win32(), code).encode(env),
        }
    }
}

/// Does `work` on a thread of its own and sends its answer to `caller`.
///
/// Not on a dirty scheduler: a store can wait for a person, and ten such calls would hold up every
/// file and database operation in the VM.
fn answer(caller: LocalPid, work: impl FnOnce() -> Answer + Send + 'static) -> Atom {
    thread::spawn(move || {
        // Without an answer the caller would wait for its whole timeout.
        let answer = panic::catch_unwind(AssertUnwindSafe(work))
            .unwrap_or(Answer::Failed(Failure::Unavailable));
        // An error means that the caller is gone.
        let _ = OwnedEnv::new().send_and_clear(&caller, |env| answer.encode(env));
    });
    atoms::ok()
}

enum Answer {
    Done,
    Nothing,
    Value(Vec<u8>),
    Failed(Failure),
}

impl Answer {
    fn done(result: Result<(), Failure>) -> Self {
        result.map_or_else(Self::Failed, |()| Self::Done)
    }
}

impl Encoder for Answer {
    fn encode<'a>(&self, env: Env<'a>) -> Term<'a> {
        match self {
            Self::Done => atoms::ok().encode(env),
            Self::Nothing => atoms::error().encode(env),
            Self::Value(value) => {
                let mut binary = NewBinary::new(env, value.len());
                binary.as_mut_slice().copy_from_slice(value);
                (atoms::ok(), Binary::from(binary)).encode(env)
            }
            Self::Failed(failure) => (atoms::error(), failure).encode(env),
        }
    }
}

#[rustler::nif]
fn store_get(caller: LocalPid, service: String, id: String, timeout_ms: u64) -> Atom {
    let timeout = Duration::from_millis(timeout_ms);
    answer(caller, move || match store::get(&service, &id, timeout) {
        Ok(Some(value)) => Answer::Value(value),
        Ok(None) => Answer::Nothing,
        Err(failure) => Answer::Failed(failure),
    })
}

#[rustler::nif]
fn store_put(
    caller: LocalPid,
    service: String,
    id: String,
    timeout_ms: u64,
    value: Binary<'_>,
) -> Atom {
    let timeout = Duration::from_millis(timeout_ms);
    let value = value.to_vec();
    answer(caller, move || {
        Answer::done(store::put(&service, &id, &value, timeout))
    })
}

#[rustler::nif]
fn store_delete(caller: LocalPid, service: String, id: String, timeout_ms: u64) -> Atom {
    let timeout = Duration::from_millis(timeout_ms);
    answer(caller, move || {
        Answer::done(store::delete(&service, &id, timeout))
    })
}

#[rustler::nif]
fn store_unlock(caller: LocalPid, service: String, timeout_ms: u64) -> Atom {
    let timeout = Duration::from_millis(timeout_ms);
    answer(caller, move || {
        Answer::done(store::unlock(&service, timeout))
    })
}

rustler::init!("Elixir.HobSecureStore.NIF");
