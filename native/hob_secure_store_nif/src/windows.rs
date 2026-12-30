//! Credential Manager, as generic credentials that stay on this machine.
//!
//! Names there ignore case, which is one reason an entry's id is a lowercase hash.

use std::{ptr, slice, time::Duration};

use windows_sys::Win32::Foundation::{
    ERROR_ACCESS_DENIED, ERROR_NO_SUCH_LOGON_SESSION, ERROR_NOT_FOUND, GetLastError,
};
use windows_sys::Win32::Security::Credentials::{
    CRED_PERSIST_LOCAL_MACHINE, CRED_TYPE_GENERIC, CREDENTIALW, CredDeleteW, CredFree, CredReadW,
    CredWriteW,
};

use crate::Failure;

pub fn get(service: &str, id: &str, _timeout: Duration) -> Result<Option<Vec<u8>>, Failure> {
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
pub fn put(service: &str, id: &str, value: &[u8], _timeout: Duration) -> Result<(), Failure> {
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

pub fn delete(service: &str, id: &str, _timeout: Duration) -> Result<(), Failure> {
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
