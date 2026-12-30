//! The login Keychain, as generic passwords that aren't synced to other devices.

use std::time::Duration;

use security_framework::{base::Error, passwords};

use crate::Failure;

// From Security/SecBase.h.
const USER_CANCELED: i32 = -128;
const NOT_AVAILABLE: i32 = -25291;
const AUTH_FAILED: i32 = -25293;
const NO_SUCH_KEYCHAIN: i32 = -25294;
const ITEM_NOT_FOUND: i32 = -25300;
const NO_DEFAULT_KEYCHAIN: i32 = -25307;
const INTERACTION_NOT_ALLOWED: i32 = -25308;

pub fn get(service: &str, id: &str, _timeout: Duration) -> Result<Option<Vec<u8>>, Failure> {
    match passwords::get_generic_password(service, id) {
        Ok(value) => Ok(Some(value)),
        Err(error) if error.code() == ITEM_NOT_FOUND => Ok(None),
        Err(error) => Err(failure(error)),
    }
}

pub fn put(service: &str, id: &str, value: &[u8], _timeout: Duration) -> Result<(), Failure> {
    passwords::set_generic_password(service, id, value).map_err(failure)
}

pub fn delete(service: &str, id: &str, _timeout: Duration) -> Result<(), Failure> {
    match passwords::delete_generic_password(service, id) {
        Err(error) if error.code() != ITEM_NOT_FOUND => Err(failure(error)),
        _ => Ok(()),
    }
}

/// macOS asks the person by itself when a call needs it.
pub fn unlock(_service: &str, _timeout: Duration) -> Result<(), Failure> {
    Ok(())
}

fn failure(error: Error) -> Failure {
    match error.code() {
        NOT_AVAILABLE | NO_SUCH_KEYCHAIN | NO_DEFAULT_KEYCHAIN => Failure::Unavailable,
        // The person has to unlock the Keychain, or allow this build of the app to read what
        // another one stored, and there is no one to ask, as over ssh.
        INTERACTION_NOT_ALLOWED => Failure::Locked,
        USER_CANCELED | AUTH_FAILED => Failure::PermissionDenied,
        status => Failure::Sec(status),
    }
}
