//! The Secret Service (GNOME Keyring, KWallet, KeePassXC) over the session's D-Bus.
//!
//! The default keyring is used as it is: never created and never unlocked, because both ask the
//! person for a password, and the caller would wait for the answer without knowing why.

use std::{collections::HashMap, time::Duration};

use secret_service::{Collection, EncryptionType, Error, SecretService};
use zbus::{connection, fdo};

use crate::Failure;

/// For each call to the service. Starting it on demand takes a while on a slow machine.
const TIMEOUT: Duration = Duration::from_secs(30);

pub fn get(service: &str, id: &str) -> Result<Option<Vec<u8>>, Failure> {
    zbus::block_on(async {
        let secrets = connect().await?;
        let keyring = unlocked_keyring(&secrets).await?;
        match keyring.search_items(attributes(service, id)).await?.first() {
            Some(item) => Ok(Some(item.get_secret().await?)),
            None => Ok(None),
        }
    })
}

pub fn put(service: &str, id: &str, value: &[u8]) -> Result<(), Failure> {
    zbus::block_on(async {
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

pub fn delete(service: &str, id: &str) -> Result<(), Failure> {
    zbus::block_on(async {
        let secrets = connect().await?;
        let keyring = unlocked_keyring(&secrets).await?;
        for item in keyring.search_items(attributes(service, id)).await? {
            item.delete().await?;
        }
        Ok(())
    })
}

/// `EncryptionType::Dh` encrypts the values on their way over the bus. A service that can't do it
/// is an error, not a reason to send them in the clear.
async fn connect() -> Result<SecretService<'static>, Failure> {
    let bus = connection::Builder::session()
        .method_timeout(TIMEOUT)
        .build()
        .await
        .map_err(|_| Failure::Unavailable)?;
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

impl From<Error> for Failure {
    fn from(error: Error) -> Self {
        match error {
            Error::Locked => Self::Locked,
            Error::Prompt => Self::PermissionDenied,
            Error::Unavailable => Self::Unavailable,
            Error::Zbus(error) => bus_failure(error),
            Error::ZbusFdo(error) => fdo_failure(error),
            _ => Self::Dbus("no usable answer".into()),
        }
    }
}

/// Only names of errors are kept: the texts come from the service, and could say anything.
fn bus_failure(error: zbus::Error) -> Failure {
    match error {
        zbus::Error::FDO(error) => fdo_failure(*error),
        zbus::Error::MethodError(name, ..) if name.as_str().ends_with(".IsLocked") => {
            Failure::Locked
        }
        zbus::Error::MethodError(name, ..) if name.as_str().contains(".Spawn.") => {
            Failure::Unavailable
        }
        zbus::Error::MethodError(name, ..) => Failure::Dbus(name.to_string()),
        zbus::Error::InputOutput(error) if error.kind() == std::io::ErrorKind::TimedOut => {
            Failure::Dbus("timeout".into())
        }
        _ => Failure::Dbus("no usable answer".into()),
    }
}

fn fdo_failure(error: fdo::Error) -> Failure {
    match error {
        fdo::Error::ServiceUnknown(_)
        | fdo::Error::NameHasNoOwner(_)
        | fdo::Error::SpawnExecFailed(_)
        | fdo::Error::SpawnChildExited(_)
        | fdo::Error::SpawnServiceNotFound(_) => Failure::Unavailable,
        fdo::Error::AccessDenied(_) => Failure::PermissionDenied,
        fdo::Error::ZBus(error) => bus_failure(error),
        other => Failure::Dbus(zbus::DBusError::name(&other).to_string()),
    }
}
