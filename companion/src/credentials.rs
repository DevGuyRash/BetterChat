use std::fmt;

use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, Zeroizing};

const SERVICE_NAME: &str = "org.betterchat.companion";
const MAX_SECRET_BYTES: usize = 8192;

pub struct Secret(Zeroizing<String>);

impl Secret {
    pub fn new(value: String) -> Self {
        Self(Zeroizing::new(value))
    }

    pub fn expose_secret(&self) -> &str {
        &self.0
    }
}

impl fmt::Debug for Secret {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Secret([redacted])")
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CredentialKey {
    DiscordBot,
    SlackApp,
    SlackBot,
    TelegramBot,
}

impl CredentialKey {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::DiscordBot => "discord-bot",
            Self::SlackApp => "slack-app",
            Self::SlackBot => "slack-bot",
            Self::TelegramBot => "telegram-bot",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CredentialState {
    Present,
    Missing,
    LockedOrDenied,
    Unavailable,
    Invalid,
    Ambiguous,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CredentialError {
    Missing,
    LockedOrDenied,
    Unavailable,
    Invalid,
    Ambiguous,
}

impl CredentialError {
    pub fn state(self) -> CredentialState {
        match self {
            Self::Missing => CredentialState::Missing,
            Self::LockedOrDenied => CredentialState::LockedOrDenied,
            Self::Unavailable => CredentialState::Unavailable,
            Self::Invalid => CredentialState::Invalid,
            Self::Ambiguous => CredentialState::Ambiguous,
        }
    }
}

impl CredentialError {
    pub fn message(self) -> &'static str {
        match self {
            Self::Missing => "credential missing",
            Self::LockedOrDenied => "credential store locked or access denied",
            Self::Unavailable => "credential store unavailable",
            Self::Invalid => "credential invalid",
            Self::Ambiguous => "multiple credential entries match",
        }
    }
}
impl fmt::Display for CredentialError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.message())
    }
}

impl std::error::Error for CredentialError {}

pub trait CredentialStore {
    fn load(&self, key: CredentialKey) -> Result<Secret, CredentialError>;
    fn store(&self, key: CredentialKey, secret: Secret) -> Result<(), CredentialError>;
    fn remove(&self, key: CredentialKey) -> Result<(), CredentialError>;

    fn status(&self, key: CredentialKey) -> CredentialState {
        match self.load(key) {
            Ok(_) => CredentialState::Present,
            Err(error) => error.state(),
        }
    }
}

#[derive(Debug, Default, Clone, Copy)]
pub struct OsCredentialStore;

impl CredentialStore for OsCredentialStore {
    fn load(&self, key: CredentialKey) -> Result<Secret, CredentialError> {
        let secret = Secret::new(entry(key)?.get_password().map_err(redact_error)?);
        validate(&secret)?;
        Ok(secret)
    }

    fn store(&self, key: CredentialKey, secret: Secret) -> Result<(), CredentialError> {
        validate(&secret)?;
        entry(key)?
            .set_password(secret.expose_secret())
            .map_err(redact_error)
    }

    fn remove(&self, key: CredentialKey) -> Result<(), CredentialError> {
        match entry(key)?.delete_credential().map_err(redact_error) {
            Ok(()) | Err(CredentialError::Missing) => Ok(()),
            Err(error) => Err(error),
        }
    }
}

fn validate(secret: &Secret) -> Result<(), CredentialError> {
    let value = secret.expose_secret();
    if value.is_empty()
        || value.len() > MAX_SECRET_BYTES
        || value
            .chars()
            .any(|character| character.is_control() || character.is_whitespace())
    {
        return Err(CredentialError::Invalid);
    }
    Ok(())
}

fn entry(key: CredentialKey) -> Result<keyring::Entry, CredentialError> {
    if let Err(error) = keyring::Entry::store_status() {
        return Err(classify_error(error));
    }
    keyring::Entry::new(SERVICE_NAME, key.as_str()).map_err(redact_error)
}

fn classify_error(error: &keyring::Error) -> CredentialError {
    match error {
        keyring::Error::NoEntry => CredentialError::Missing,
        // The Windows backend reserves NoStorageAccess for ERROR_NO_SUCH_LOGON_SESSION.
        #[cfg(windows)]
        keyring::Error::NoStorageAccess(_) => CredentialError::Unavailable,
        #[cfg(target_os = "macos")]
        keyring::Error::PlatformFailure(cause) | keyring::Error::NoStorageAccess(cause) => {
            use security_framework::base::Error;
            match cause.downcast_ref::<Error>().copied().map(Error::code) {
                // errSecAuthFailed, errSecInteractionNotAllowed, userCanceledErr
                Some(-25293 | -25308 | -128) => CredentialError::LockedOrDenied,
                // errSecNotAvailable, errSecNoSuchKeychain, errSecInvalidKeychain
                Some(-25291 | -25294 | -25295) => CredentialError::Unavailable,
                _ if matches!(error, keyring::Error::NoStorageAccess(_)) => {
                    CredentialError::LockedOrDenied
                }
                _ => CredentialError::Unavailable,
            }
        }
        #[cfg(not(any(windows, target_os = "macos")))]
        keyring::Error::NoStorageAccess(_) => CredentialError::LockedOrDenied,
        keyring::Error::Ambiguous(_) => CredentialError::Ambiguous,
        keyring::Error::BadEncoding(_)
        | keyring::Error::BadDataFormat(_, _)
        | keyring::Error::Invalid(_, _)
        | keyring::Error::TooLong(_, _) => CredentialError::Invalid,
        _ => CredentialError::Unavailable,
    }
}

fn redact_error(mut error: keyring::Error) -> CredentialError {
    let category = classify_error(&error);
    match &mut error {
        keyring::Error::BadEncoding(bytes) | keyring::Error::BadDataFormat(bytes, _) => {
            bytes.zeroize();
        }
        _ => {}
    }
    category
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entry_buffers_and_backend_errors_are_redacted() {
        let value = "synthetic-credential-never-save";
        assert_eq!(
            format!("{:?}", Secret::new(value.into())),
            "Secret([redacted])"
        );
        let denied = keyring::Error::NoStorageAccess(Box::new(std::io::Error::other(value)));
        let error = redact_error(denied);
        #[cfg(target_os = "linux")]
        assert_eq!(error.state(), CredentialState::LockedOrDenied);
        assert!(!format!("{error:?} {error}").contains(value));
        assert_eq!(
            redact_error(keyring::Error::NoEntry),
            CredentialError::Missing
        );
        assert_eq!(
            redact_error(keyring::Error::NoDefaultStore),
            CredentialError::Unavailable
        );
        assert_eq!(
            redact_error(keyring::Error::BadEncoding(value.as_bytes().to_vec())),
            CredentialError::Invalid
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_keychain_status_codes_preserve_the_reason_for_failure() {
        use CredentialError::{LockedOrDenied, Unavailable};
        use security_framework::base::Error;
        // Security.framework OSStatus values carried by the pinned keyring backend.
        for (code, expected) in [
            (-25293, LockedOrDenied), // errSecAuthFailed
            (-25308, LockedOrDenied), // errSecInteractionNotAllowed
            (-128, LockedOrDenied),   // userCanceledErr
            (-25291, Unavailable),    // errSecNotAvailable
            (-25294, Unavailable),    // errSecNoSuchKeychain
            (-25295, Unavailable),    // errSecInvalidKeychain
        ] {
            let cause = Error::from_code(code);
            for error in [
                keyring::Error::NoStorageAccess(Box::new(cause)),
                keyring::Error::PlatformFailure(Box::new(cause)),
            ] {
                assert_eq!(redact_error(error), expected, "OSStatus {code}");
            }
        }
        let cause = Error::from_code(-25292); // errSecReadOnly
        assert_eq!(
            redact_error(keyring::Error::NoStorageAccess(Box::new(cause))),
            LockedOrDenied
        );
        assert_eq!(
            redact_error(keyring::Error::PlatformFailure(Box::new(cause))),
            Unavailable
        );
    }

    #[test]
    fn invalid_entry_is_rejected_before_accessing_the_os_store() {
        for value in [
            String::new(),
            "with whitespace".into(),
            "with\nnewline".into(),
            "x".repeat(MAX_SECRET_BYTES + 1),
        ] {
            assert_eq!(
                OsCredentialStore.store(CredentialKey::DiscordBot, Secret::new(value)),
                Err(CredentialError::Invalid)
            );
        }
    }

    #[test]
    fn status_keeps_missing_locked_and_unavailable_distinct() {
        struct Failing(CredentialError);
        impl CredentialStore for Failing {
            fn load(&self, _: CredentialKey) -> Result<Secret, CredentialError> {
                Err(self.0)
            }
            fn store(&self, _: CredentialKey, _: Secret) -> Result<(), CredentialError> {
                Err(self.0)
            }
            fn remove(&self, _: CredentialKey) -> Result<(), CredentialError> {
                Err(self.0)
            }
        }
        for (error, expected) in [
            (CredentialError::Missing, CredentialState::Missing),
            (
                CredentialError::LockedOrDenied,
                CredentialState::LockedOrDenied,
            ),
            (CredentialError::Unavailable, CredentialState::Unavailable),
        ] {
            assert_eq!(Failing(error).status(CredentialKey::TelegramBot), expected);
        }
    }
}
