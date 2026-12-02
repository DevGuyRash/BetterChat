//! CI provisions a private Secret Service, a disposable Mac keychain or a Windows runner account.
#![cfg(any(windows, target_os = "macos", target_os = "linux"))]

use betterchat_companion::credentials::{
    CredentialError, CredentialKey, CredentialState, CredentialStore, OsCredentialStore, Secret,
};

#[cfg(target_os = "macos")]
fn disposable_default_keychain() -> std::path::PathBuf {
    let path = std::path::PathBuf::from(std::env::var_os("BETTERCHAT_TEST_KEYCHAIN").unwrap())
        .canonicalize()
        .unwrap();
    assert_eq!(path.file_name().unwrap(), "betterchat-ci.keychain-db");
    let actual = std::process::Command::new("/usr/bin/security")
        .args(["default-keychain", "-d", "user"])
        .output()
        .unwrap();
    assert!(actual.status.success());
    let actual = std::str::from_utf8(&actual.stdout).unwrap().trim();
    let actual = actual
        .strip_prefix('"')
        .and_then(|s| s.strip_suffix('"'))
        .unwrap();
    assert_eq!(
        std::fs::canonicalize(actual).unwrap(),
        path,
        "expected the disposable default keychain"
    );
    path
}

#[test]
#[ignore = "CI provisions an isolated credential store"]
fn native_credential_lifecycle() {
    assert_eq!(
        std::env::var("BETTERCHAT_TEST_VAULT").as_deref(),
        Ok("disposable")
    );
    #[cfg(target_os = "macos")]
    let _no_dialogs =
        security_framework::os::macos::keychain::SecKeychain::disable_user_interaction().unwrap();
    #[cfg(target_os = "macos")]
    let path = disposable_default_keychain();
    #[cfg(target_os = "linux")]
    {
        let pid: u32 = std::env::var("BETTERCHAT_TEST_SECRET_SERVICE_PID")
            .unwrap()
            .parse()
            .unwrap();
        let owner = std::process::Command::new("gdbus")
            .args([
                "call",
                "--session",
                "--dest",
                "org.freedesktop.DBus",
                "--object-path",
                "/org/freedesktop/DBus",
                "--method",
                "org.freedesktop.DBus.GetConnectionUnixProcessID",
                "org.freedesktop.secrets",
            ])
            .output()
            .unwrap();
        assert!(owner.status.success());
        assert_eq!(
            std::str::from_utf8(&owner.stdout).unwrap().trim(),
            format!("(uint32 {pid},)"),
            "unexpected Secret Service owner"
        );
    }
    let store = OsCredentialStore;
    let key = CredentialKey::TelegramBot;
    assert_eq!(store.load(key).unwrap_err(), CredentialError::Missing);
    for value in ["test-initial", "test-replacement"] {
        store.store(key, Secret::new(value.into())).unwrap();
        assert_eq!(store.status(key), CredentialState::Present);
        assert_eq!(store.load(key).unwrap().expose_secret(), value);
    }
    #[cfg(target_os = "macos")]
    {
        use std::process::Command;
        assert!(
            Command::new("/usr/bin/security")
                .arg("lock-keychain")
                .arg(&path)
                .status()
                .unwrap()
                .success()
        );
        assert_eq!(store.status(key), CredentialState::LockedOrDenied);
        assert!(
            Command::new("/usr/bin/security")
                .args(["unlock-keychain", "-p", "ci-fixture"])
                .arg(&path)
                .status()
                .unwrap()
                .success()
        );
        assert_eq!(store.load(key).unwrap().expose_secret(), "test-replacement");
    }
    store.remove(key).unwrap();
    assert_eq!(store.status(key), CredentialState::Missing);
    store.remove(key).unwrap();
}

#[cfg(target_os = "macos")]
#[test]
#[ignore = "CI runs this probe as nobody, an account without a default keychain"]
fn missing_default_keychain() {
    use security_framework::os::macos::keychain::{SecKeychain, SecPreferencesDomain};
    let _no_dialogs = SecKeychain::disable_user_interaction().unwrap();
    assert!(
        SecKeychain::default_for_domain(SecPreferencesDomain::User).is_err(),
        "fixture account has a default user keychain"
    );
    assert_eq!(
        OsCredentialStore.status(CredentialKey::TelegramBot),
        CredentialState::Unavailable
    );
}

#[cfg(windows)]
#[test]
#[ignore = "CI provisions a temporary account for a network logon"]
fn network_logon_has_no_credential_set() {
    use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
    use windows_sys::Win32::Security::{
        ImpersonateLoggedOnUser, LOGON32_LOGON_NETWORK, LOGON32_PROVIDER_DEFAULT, LogonUserW,
        RevertToSelf,
    };

    fn wide(value: &str) -> Vec<u16> {
        value.encode_utf16().chain([0]).collect()
    }
    let user = wide(&std::env::var("BETTERCHAT_TEST_USER").unwrap());
    let password =
        zeroize::Zeroizing::new(wide(&std::env::var("BETTERCHAT_TEST_PASSWORD").unwrap()));
    let mut token = std::ptr::null_mut();
    // All input strings are NUL-terminated and live through LogonUserW.
    let ok = unsafe {
        LogonUserW(
            user.as_ptr(),
            wide(".").as_ptr(),
            password.as_ptr(),
            LOGON32_LOGON_NETWORK,
            LOGON32_PROVIDER_DEFAULT,
            &mut token,
        )
    };
    assert_ne!(ok, 0, "network logon: {}", std::io::Error::last_os_error());
    // LogonUserW returned an owned handle. Impersonation applies only to this thread.
    let token = unsafe { OwnedHandle::from_raw_handle(token) };
    assert_ne!(
        unsafe { ImpersonateLoggedOnUser(token.as_raw_handle()) },
        0,
        "impersonation: {}",
        std::io::Error::last_os_error()
    );
    let state = OsCredentialStore.status(CredentialKey::TelegramBot);
    assert_ne!(unsafe { RevertToSelf() }, 0);
    assert_eq!(state, CredentialState::Unavailable);
}
