//! The Secret Service (GNOME Keyring, KWallet, KeePassXC) over the session's D-Bus.
//!
//! The default keyring is used as it is: we never create it and never unlock it, because both ask
//! the person for a password. A store can still ask its own question about a single change; the
//! change waits for the answer until the timeout.

use std::{
    collections::HashMap,
    future::{Future, poll_fn},
    io::ErrorKind,
    pin::pin,
    task::Poll,
    time::Duration,
};

use async_io::Timer;
use secret_service::{Collection, EncryptionType, Error, SecretService};
use zbus::{Connection, fdo};

use crate::Failure;

pub fn get(service: &str, id: &str, timeout: Duration) -> Result<Option<Vec<u8>>, Failure> {
    within(timeout, async {
        let secrets = connect().await?;
        let keyring = unlocked_keyring(&secrets).await?;
        let items = keyring.search_items(attributes(service, id)).await?;
        let Some(item) = items.first() else {
            return Ok(None);
        };
        match item.get_secret().await {
            Err(error) if is_gone(&error) => Ok(None),
            answer => Ok(Some(answer?)),
        }
    })
}

pub fn put(service: &str, id: &str, value: &[u8], timeout: Duration) -> Result<(), Failure> {
    within(timeout, async {
        let secrets = connect().await?;
        let keyring = unlocked_keyring(&secrets).await?;
        let replace = true;
        keyring
            .create_item(
                service,
                attributes(service, id),
                value,
                replace,
                "application/octet-stream",
            )
            .await?;
        Ok(())
    })
}

pub fn delete(service: &str, id: &str, timeout: Duration) -> Result<(), Failure> {
    within(timeout, async {
        let secrets = connect().await?;
        let keyring = unlocked_keyring(&secrets).await?;
        for item in keyring.search_items(attributes(service, id)).await? {
            match item.delete().await {
                Err(error) if is_gone(&error) => {}
                answer => answer?,
            }
        }
        Ok(())
    })
}

/// One limit for everything a call does. zbus has one too, but only for the replies to method
/// calls: not for connecting, and not for a question the store asks the person.
fn within<T>(
    timeout: Duration,
    work: impl Future<Output = Result<T, Failure>>,
) -> Result<T, Failure> {
    zbus::block_on(async {
        let mut work = pin!(work);
        let mut deadline = pin!(Timer::after(timeout));
        poll_fn(|context| match work.as_mut().poll(context) {
            Poll::Ready(result) => Poll::Ready(result),
            Poll::Pending => deadline
                .as_mut()
                .poll(context)
                .map(|_| Err(Failure::Timeout)),
        })
        .await
    })
}

/// `EncryptionType::Dh` encrypts the values on their way over the bus. A service that can't do it
/// is an error, not a reason to send them in the clear.
async fn connect() -> Result<SecretService<'static>, Failure> {
    let bus = Connection::session().await.map_err(bus_failure)?;
    Ok(SecretService::connect_with_existing(EncryptionType::Dh, bus).await?)
}

async fn unlocked_keyring<'a>(secrets: &'a SecretService<'_>) -> Result<Collection<'a>, Failure> {
    let keyring = match secrets.get_default_collection().await {
        Err(Error::NoResult) => return Err(Failure::Unavailable),
        other => other?,
    };
    if keyring.is_locked().await? {
        return Err(Failure::Locked);
    }
    Ok(keyring)
}

fn attributes<'a>(service: &'a str, id: &'a str) -> HashMap<&'a str, &'a str> {
    HashMap::from([("service", service), ("entry", id)])
}

/// Whether someone else deleted the item since we found it.
fn is_gone(error: &Error) -> bool {
    match error {
        Error::Zbus(zbus::Error::MethodError(name, ..)) => name.as_str().ends_with(".NoSuchObject"),
        Error::Zbus(zbus::Error::FDO(error)) => is_unknown(error),
        Error::ZbusFdo(error) => is_unknown(error),
        _ => false,
    }
}

fn is_unknown(error: &fdo::Error) -> bool {
    matches!(
        error,
        fdo::Error::UnknownObject(_) | fdo::Error::UnknownMethod(_)
    )
}

impl From<Error> for Failure {
    fn from(error: Error) -> Self {
        match error {
            Error::Locked => Self::Locked,
            Error::Prompt => Self::PermissionDenied,
            Error::Unavailable => Self::Unavailable,
            Error::Zbus(error) => bus_failure(error),
            Error::ZbusFdo(error) => fdo_failure(error),
            _ => no_answer(),
        }
    }
}

/// Only names of errors are kept: the texts come from the service, and could say anything.
fn bus_failure(error: zbus::Error) -> Failure {
    match error {
        zbus::Error::Connection(error, _) if error.kind() == ErrorKind::PermissionDenied => {
            Failure::PermissionDenied
        }
        zbus::Error::Connection(..) | zbus::Error::Address(_) => Failure::Unavailable,
        zbus::Error::FDO(error) => fdo_failure(*error),
        zbus::Error::MethodError(name, ..) if name.as_str().ends_with(".IsLocked") => {
            Failure::Locked
        }
        zbus::Error::MethodError(name, ..) => Failure::Dbus(name.to_string()),
        _ => no_answer(),
    }
}

fn fdo_failure(error: fdo::Error) -> Failure {
    if let fdo::Error::ZBus(error) = error {
        return bus_failure(error);
    }

    let name = zbus::DBusError::name(&error).to_string();
    // No store, or one that is installed but didn't start.
    if name.ends_with(".ServiceUnknown")
        || name.ends_with(".NameHasNoOwner")
        || name.contains(".Spawn.")
    {
        Failure::Unavailable
    } else if name.ends_with(".AccessDenied") {
        Failure::PermissionDenied
    } else {
        Failure::Dbus(name)
    }
}

fn no_answer() -> Failure {
    Failure::Dbus("no usable answer".into())
}
