//! Credential Manager, as generic credentials that stay on this machine.
//!
//! Names there ignore case, which is one reason an entry's id is a lowercase hash.
//!
//! Of two changes at the same moment, also by two programs and to different entries, Windows can
//! lose one and call both a success. Tried on Windows 11: 7 of 300 deleted values were still there,
//! and 6 of 300 new ones were not. So changes take turns, and each is looked at afterwards.

use std::{
    ptr, slice, thread,
    time::{Duration, Instant},
};

use windows_sys::Win32::Foundation::{
    CloseHandle, ERROR_ACCESS_DENIED, ERROR_NO_SUCH_LOGON_SESSION, ERROR_NOT_FOUND, GetLastError,
    HANDLE, WAIT_ABANDONED, WAIT_OBJECT_0, WAIT_TIMEOUT,
};
use windows_sys::Win32::Security::Credentials::{
    CRED_PERSIST_LOCAL_MACHINE, CRED_TYPE_GENERIC, CREDENTIALW, CredDeleteW, CredFree, CredReadW,
    CredWriteW,
};
use windows_sys::Win32::System::Threading::{CreateMutexW, ReleaseMutex, WaitForSingleObject};

use crate::Failure;

pub fn get(service: &str, id: &str, _timeout: Duration) -> Result<Option<Vec<u8>>, Failure> {
    read(service, id)
}

fn read(service: &str, id: &str) -> Result<Option<Vec<u8>>, Failure> {
    let target = target(service, id);
    let mut credential: *mut CREDENTIALW = ptr::null_mut();

    // SAFETY: `target` ends in a NUL and outlives the call; `credential` is a valid out pointer.
    if unsafe { CredReadW(target.as_ptr(), CRED_TYPE_GENERIC, 0, &mut credential) } == 0 {
        return match last_error() {
            ERROR_NOT_FOUND => Ok(None),
            code => Err(failure(code)),
        };
    }

    // SAFETY: CredReadW succeeded, so `credential` points to a credential that is ours to free
    // once, and its blob has the size it says. The blob's pointer may be null when it is empty.
    unsafe {
        let size = (*credential).CredentialBlobSize as usize;
        let value = if size == 0 {
            Vec::new()
        } else {
            slice::from_raw_parts((*credential).CredentialBlob, size).to_vec()
        };
        CredFree(credential.cast());
        Ok(Some(value))
    }
}

/// Elixir has checked that `value` isn't over the 2,560 bytes that Windows takes.
pub fn put(service: &str, id: &str, value: &[u8], timeout: Duration) -> Result<(), Failure> {
    change(
        timeout,
        || write(service, id, value),
        || Ok(read(service, id)?.as_deref() == Some(value)),
    )
}

pub fn delete(service: &str, id: &str, timeout: Duration) -> Result<(), Failure> {
    change(
        timeout,
        || remove(service, id),
        || Ok(read(service, id)?.is_none()),
    )
}

/// Makes a change when it is its turn, and again until it `is_made`: programs that don't know of the
/// turns can still undo one.
fn change(
    timeout: Duration,
    make: impl Fn() -> Result<(), Failure>,
    is_made: impl Fn() -> Result<bool, Failure>,
) -> Result<(), Failure> {
    let end = Instant::now() + timeout;
    let _turn = Turn::wait_for(timeout)?;
    // The caller is told that the time is up, so nothing is begun after it.
    while Instant::now() < end {
        make()?;
        if is_made()? {
            return Ok(());
        }
        let left = end.saturating_duration_since(Instant::now());
        thread::sleep(left.min(Duration::from_millis(5)));
    }
    Err(Failure::Timeout)
}

/// Ends when it is dropped, on the thread that waited for it, as Windows wants it.
struct Turn(HANDLE);

impl Turn {
    /// For all programs of this sign-in that use this library. `None` if Windows doesn't let us take
    /// part, as when one that runs as administrator was first: better without a turn than not at all.
    fn wait_for(timeout: Duration) -> Result<Option<Self>, Failure> {
        let name = wide("Local\\hob_secure_store");
        // `u32::MAX` would be for ever.
        let milliseconds = timeout.as_millis().min(u128::from(u32::MAX - 1)) as u32;

        // SAFETY: `name` ends in a NUL and outlives the call.
        let mutex = unsafe { CreateMutexW(ptr::null(), 0, name.as_ptr()) };
        if mutex.is_null() {
            return match last_error() {
                ERROR_ACCESS_DENIED => Ok(None),
                code => Err(failure(code)),
            };
        }
        // SAFETY: `mutex` is open.
        match unsafe { WaitForSingleObject(mutex, milliseconds) } {
            // Abandoned: a program ended during its turn, and this is ours.
            WAIT_OBJECT_0 | WAIT_ABANDONED => Ok(Some(Self(mutex))),
            result => {
                // Before anything else, as closing can change it.
                let error = last_error();
                // SAFETY: `mutex` is open, and not used after this.
                unsafe { CloseHandle(mutex) };
                Err(match result {
                    WAIT_TIMEOUT => Failure::Timeout,
                    _ => failure(error),
                })
            }
        }
    }
}

impl Drop for Turn {
    fn drop(&mut self) {
        // SAFETY: `wait_for` gave this thread the mutex, and nothing uses it after this.
        unsafe {
            ReleaseMutex(self.0);
            CloseHandle(self.0);
        }
    }
}

fn write(service: &str, id: &str, value: &[u8]) -> Result<(), Failure> {
    let mut target = target(service, id);
    let mut user = wide(service);
    let credential = CREDENTIALW {
        Type: CRED_TYPE_GENERIC,
        TargetName: target.as_mut_ptr(),
        CredentialBlobSize: value.len() as u32,
        CredentialBlob: value.as_ptr().cast_mut(),
        Persist: CRED_PERSIST_LOCAL_MACHINE,
        UserName: user.as_mut_ptr(),
        ..Default::default()
    };

    // SAFETY: the pointers in `credential` outlive the call, which only reads them.
    if unsafe { CredWriteW(&credential, 0) } == 0 {
        return Err(failure(last_error()));
    }
    Ok(())
}

fn remove(service: &str, id: &str) -> Result<(), Failure> {
    let target = target(service, id);

    // SAFETY: `target` ends in a NUL and outlives the call.
    if unsafe { CredDeleteW(target.as_ptr(), CRED_TYPE_GENERIC, 0) } == 0 {
        return match last_error() {
            ERROR_NOT_FOUND => Ok(()),
            code => Err(failure(code)),
        };
    }
    Ok(())
}

/// Credential Manager is open for as long as the person is signed in.
pub fn unlock(_service: &str, _timeout: Duration) -> Result<(), Failure> {
    Ok(())
}

fn target(service: &str, id: &str) -> Vec<u16> {
    wide(&format!("{service}/{id}"))
}

fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain([0]).collect()
}

fn last_error() -> u32 {
    // SAFETY: reads a value of this thread.
    unsafe { GetLastError() }
}

fn failure(code: u32) -> Failure {
    match code {
        // A session without a password store, such as one over ssh.
        ERROR_NO_SUCH_LOGON_SESSION => Failure::Unavailable,
        ERROR_ACCESS_DENIED => Failure::PermissionDenied,
        code => Failure::Win32(code),
    }
}
