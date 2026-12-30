//! The Secret Service over the session's D-Bus.
//!
//! New values go to the default keyring, which we never create, and only `unlock` unlocks: both
//! ask the person for a password. A store can still ask its own question about a single change;
//! the change waits for the answer until the timeout.

use std::{
    cell::RefCell,
    collections::HashMap,
    future::{Future, poll_fn},
    io::ErrorKind,
    pin::pin,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    task::Poll,
    time::Duration,
};

use async_io::Timer;
use secret_service::{Collection, EncryptionType, Error, Item, SecretService};
use zbus::{Connection, OwnedObjectPath, fdo};

use crate::Failure;

const SECRETS: &str = "org.freedesktop.secrets";

pub fn get(service: &str, id: &str, timeout: Duration) -> Result<Option<Vec<u8>>, Failure> {
    within(timeout, async |store| {
        let mut locked = false;
        for item in store.find(service, id).await? {
            match store.read(&item).await {
                Ok(value) => return Ok(Some(value)),
                Err(Failure::Gone) => {}
                Err(Failure::Locked) => locked = true,
                Err(failure) => return Err(failure),
            }
        }
        if locked {
            Err(Failure::Locked)
        } else {
            Ok(None)
        }
    })
}

pub fn put(service: &str, id: &str, value: &[u8], timeout: Duration) -> Result<(), Failure> {
    within(timeout, async |store| {
        let keyring = store.unlocked_keyring().await?;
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
    within(timeout, async |store| {
        let mut locked = false;
        for item in store.find(service, id).await? {
            match store.remove(&item).await {
                Ok(()) | Err(Failure::Gone) => {}
                Err(Failure::Locked) => locked = true,
                Err(failure) => return Err(failure),
            }
        }
        if locked { Err(Failure::Locked) } else { Ok(()) }
    })
}

/// Asks the person for what the calls above found locked: the default keyring, and then this
/// app's entries in one question.
pub fn unlock(service: &str, timeout: Duration) -> Result<(), Failure> {
    within(timeout, async |store| {
        let keyring = store.default_keyring().await?;
        if keyring.is_locked().await? {
            keyring.unlock().await?;
        }
        let ours = HashMap::from([("service", service)]);
        let locked = store.secrets.search_items(ours).await?.locked;
        if !locked.is_empty() {
            let items: Vec<&Item> = locked.iter().collect();
            store.secrets.unlock_all(&items).await?;
        }
        Ok(())
    })
}

/// A connection, and the encrypted session on it.
///
/// One is kept for the whole program, because KeePassXC gives its permission to read an entry to
/// a connection: with a new one for each call it would ask, or refuse, every time.
struct Store {
    bus: Connection,
    /// The unique bus name of the program that had the store when we connected.
    owner: String,
    secrets: SecretService<'static>,
}

static KEPT: Mutex<Option<Arc<Store>>> = Mutex::new(None);

fn kept() -> MutexGuard<'static, Option<Arc<Store>>> {
    KEPT.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Leaves a connection that another call has made meanwhile.
fn forget(store: &Arc<Store>) {
    let mut kept = kept();
    if kept.as_ref().is_some_and(|now| Arc::ptr_eq(now, store)) {
        *kept = None;
    }
}

/// The unique name of the program that has the store now. Doesn't start one.
async fn owner(bus: &Connection) -> Result<String, Failure> {
    let dbus = "org.freedesktop.DBus";
    bus.call_method(
        Some(dbus),
        "/org/freedesktop/DBus",
        Some(dbus),
        "GetNameOwner",
        &SECRETS,
    )
    .await
    .and_then(|reply| reply.body().deserialize())
    .map_err(bus_failure)
}

impl Store {
    /// `EncryptionType::Dh` encrypts the values on their way over the bus. A service that can't
    /// do it is an error, not a reason to send them in the clear.
    async fn connect() -> Result<Self, Failure> {
        let bus = Connection::session().await.map_err(bus_failure)?;
        // Before the session: if the store is started again in between, we see that it isn't the
        // same one. There is no owner yet if opening the session is what starts it.
        let before = owner(&bus).await;
        let secrets = SecretService::connect_with_existing(EncryptionType::Dh, bus.clone()).await?;
        let owner = match before {
            Ok(owner) => owner,
            Err(_) => owner(&bus).await?,
        };
        Ok(Self {
            bus,
            owner,
            secrets,
        })
    }

    /// Whether the store is still the program that knows our session. We can't wait for it to say
    /// so: KeePassXC answers a change on an unknown session as if the person had said no.
    async fn is_current(&self) -> bool {
        owner(&self.bus).await.is_ok_and(|now| now == self.owner)
    }

    async fn default_keyring(&self) -> Result<Collection<'_>, Failure> {
        match self.secrets.get_default_collection().await {
            Err(Error::NoResult) => Err(Failure::Unavailable),
            other => Ok(other?),
        }
    }

    async fn unlocked_keyring(&self) -> Result<Collection<'_>, Failure> {
        let keyring = self.default_keyring().await?;
        if keyring.is_locked().await? {
            return Err(Failure::Locked);
        }
        Ok(keyring)
    }

    /// The entry in every keyring, the default one's first: the person may have made another
    /// keyring the default since it was stored.
    async fn find(&self, service: &str, id: &str) -> Result<Vec<Item<'_>>, Failure> {
        // First, because KeePassXC answers a search with a dialog when everything is locked.
        let keyring = self.unlocked_keyring().await?;
        let inside = format!("{}/", keyring.collection_path.as_str());
        let found = self.secrets.search_items(attributes(service, id)).await?;
        let mut items = found.unlocked;
        items.extend(found.locked);
        items.sort_by_key(|item| !item.item_path.as_str().starts_with(&inside));
        Ok(items)
    }

    async fn read(&self, item: &Item<'_>) -> Result<Vec<u8>, Failure> {
        self.open(item).await?;
        Ok(item.get_secret().await?)
    }

    async fn remove(&self, item: &Item<'_>) -> Result<(), Failure> {
        self.open(item).await?;
        Ok(item.delete().await?)
    }

    /// A store can lock an entry of an unlocked keyring. Unlocks it if that takes no question.
    async fn open(&self, item: &Item<'_>) -> Result<(), Failure> {
        if !item.is_locked().await? {
            return Ok(());
        }
        let (_unlocked, prompt): (Vec<OwnedObjectPath>, OwnedObjectPath) = self
            .bus
            .call_method(
                Some(SECRETS),
                "/org/freedesktop/secrets",
                Some("org.freedesktop.Secret.Service"),
                "Unlock",
                &(vec![&item.item_path],),
            )
            .await
            .and_then(|reply| reply.body().deserialize())
            .map_err(bus_failure)?;
        if prompt.as_str() == "/" {
            return Ok(());
        }
        // Nothing is shown until we ask for it. Whether this arrives changes nothing for us.
        let _ = self
            .bus
            .call_method(
                Some(SECRETS),
                &prompt,
                Some("org.freedesktop.Secret.Prompt"),
                "Dismiss",
                &(),
            )
            .await;
        Err(Failure::Locked)
    }
}

/// Does `work` with one limit for all of it. zbus has one too, but only for the replies to method
/// calls: not for connecting, and not for a question the store asks the person.
fn within<T>(
    timeout: Duration,
    work: impl AsyncFn(&Store) -> Result<T, Failure>,
) -> Result<T, Failure> {
    zbus::block_on(async {
        let used = RefCell::new(None);
        let mut work = pin!(with_store(work, &used));
        let mut deadline = pin!(Timer::after(timeout));
        poll_fn(|context| match work.as_mut().poll(context) {
            Poll::Ready(result) => Poll::Ready(result),
            Poll::Pending => deadline.as_mut().poll(context).map(|_| {
                // It may be the connection that is stuck.
                if let Some(store) = used.borrow().as_ref() {
                    forget(store);
                }
                Err(Failure::Timeout)
            }),
        })
        .await
    })
}

/// Leaves the connection that `work` is using in `used`.
async fn with_store<T>(
    work: impl AsyncFn(&Store) -> Result<T, Failure>,
    used: &RefCell<Option<Arc<Store>>>,
) -> Result<T, Failure> {
    let store = kept().clone();
    if let Some(store) = store {
        used.replace(Some(store.clone()));
        if store.is_current().await {
            match work(&store).await {
                // Perhaps the store or the bus was started again meanwhile. Everything we do can
                // be done twice.
                Err(Failure::Dbus(_) | Failure::Unavailable | Failure::Gone) => {}
                answer => return answer,
            }
        }
        forget(&store);
    }

    let new = Arc::new(Store::connect().await?);
    // Another call may have connected meanwhile. All must use the same one.
    let store = kept().get_or_insert(new).clone();
    used.replace(Some(store.clone()));
    work(&store).await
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
        zbus::Error::MethodError(name, ..) if name.as_str().ends_with(".NoSuchObject") => {
            Failure::Gone
        }
        zbus::Error::MethodError(name, ..) => Failure::Dbus(name.to_string()),
        _ => no_answer(),
    }
}

fn fdo_failure(error: fdo::Error) -> Failure {
    if let fdo::Error::ZBus(error) = error {
        return bus_failure(error);
    }

    if matches!(
        error,
        fdo::Error::UnknownObject(_) | fdo::Error::UnknownMethod(_)
    ) {
        return Failure::Gone;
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
