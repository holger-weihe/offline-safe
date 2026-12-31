# Offline Safe

<img src="assets/images/PocketSafe.png" width="96" alt="Offline Safe logo" />

Offline Safe is a Flutter application for secure account and password management with One Identity Safeguard for Privileged Passwords integration.

## Disclaimer

This app is provided as-is with no support. This is a private project and has no relation to One Identity and is not an official One Identity product, except that the app supports access to an instance of the Safeguard Privileged Passwords appliance. 

## Overview

This repository contains a cross-platform Flutter app that helps users manage accounts and passwords using secure local storage, encryption, and biometric authentication.

Key features:
- Secure account authentication and session handling
- A Vaults start screen with local vaults kept on the device and one or more Safeguard vaults
- Password vault and user management screens
- Local encrypted storage using `flutter_secure_storage` and `sqflite`
- Biometric login support via `local_auth`
- Login with FIDO2 security keys (NFC or USB), also as passkeys without typing a username, and a recovery code, with password login optional (Android)
- Client certificate login and server certificate pinning
- Browser login to Safeguard (OAuth 2.0 authorization code with PKCE)
- Search across all vaults, swipe actions and pull to refresh
- Copied passwords are cleared from the clipboard after 30 seconds
- The app locks after a few minutes without use and after time in the background
- Encrypted, password-protected backup and restore of a user's data
- Light and dark theme, and a two-pane layout on wide screens
- Support for Android, iOS, macOS, Windows, and Linux

## Vaults

After login, the app opens the **Vaults** screen. It starts empty; tap **Add vault** to create one:

- **Local vault**: a vault kept only on this device. Its entries (name, account name, URL, password and notes, with the password generator) are encrypted with the logged-in user's key. Local vaults are not synced. They are lost when the app is uninstalled unless you keep a copy with **Backup and Restore** (see below).
- **Safeguard vault**: turn on **Safeguard vault** to connect to a Safeguard appliance. The app then opens Safeguard Setup for it, and tapping the vault opens its Password Vault. The vault is kept once its Setup is saved: if you leave Setup without saving, the app asks whether to **Save**, **Keep editing** or **Remove vault**. The first time you open a vault that has no offline copy yet, it goes online and asks for the login to fetch the entries. You can add several Safeguard vaults, for example for different appliances or users. Each keeps its own setup, certificates and offline cache.

Only one Safeguard vault is connected at a time. Opening a different one logs out of the current appliance and asks for a login again, so no session is kept for an appliance you are not using.

Use the pencil next to a vault to rename or delete it. For a Safeguard vault, the same dialog has a **Safeguard Setup** button. Deleting a Safeguard vault removes its setup, certificates and offline cache from the device, not anything on the appliance. If you used an earlier version of the app, your existing Safeguard setup appears as a Safeguard vault named "Safeguard".

## Working with vaults and entries

- **Search**: the field on the Vaults screen searches the entries of all vaults at once. Tap a result to open it. Safeguard vaults are searched in their offline copy, so entries added on the appliance since the last load are found only after the vault is opened again.
- **Vault status**: each Safeguard vault in the list shows its address and how old its offline copy is. The vault you are logged in to is marked **Connected**. Inside a Safeguard vault, the row at the top says whether you see **Online** (live data from Safeguard) or **Offline** data, and how old the offline copy is.
- **Entry details**: tap an entry to open its details. Every field has a copy button, and the password is colour-coded by character type when shown.
- **Swipe actions**: in an entry list, swipe right to copy the password and swipe left to delete the entry (after a confirmation). For Safeguard entries, deleting works only online and only for entries you may change.
- **Pull to refresh**: in an online Safeguard vault, pull the list down to load it again from the appliance.
- **Password strength**: when you change or generate a password, a bar under it shows how strong it is.
- **Two panes**: on screens at least 840 dp wide, such as tablets or a phone in landscape, the list and the selected entry are shown side by side.
- **Theme**: the app follows the device's light or dark setting.
- Press **Back** twice on the Vaults screen to leave the app.

### Password safety

- A copied password is removed from the clipboard after 30 seconds, and straight away when you log out. On Android it is marked as sensitive, so Android 13 and later do not show it in the clipboard preview. On iOS the clipboard is cleared only while the app is open.
- A shown password hides itself again after 30 seconds, and whenever the app goes to the background.
- The app locks after a period without use: 5 minutes by default, adjustable from 1 to 30 minutes per user in **User Management**. It also locks when it comes back after more than 30 seconds in the background. Choosing a file, saving a backup, picking an avatar and browser login don't lock it. Locking works like logging out; the login screen has your username filled in and, if fingerprint login is on, asks for your fingerprint straight away. Unsaved input is lost.

### Security keys

On Android you can log in with a FIDO2 security key instead of your password, and turn password login off entirely. Open **User Management** → **Security Keys**.

- **Which keys work**: any FIDO2 key that supports the `hmac-secret` extension and has a PIN, for example a YubiKey 5 or keys from other vendors. Hold the key to the back of the phone (NFC) or plug it in (USB). If the key moves away too early, the app asks you to hold it again and carries on.
- **Adding a key**: give it a name, enter the key's own PIN, and hold the key to the phone once. The same key can't be added twice. The PIN goes to the key only and is never stored.
- **Passkeys**: with **Save as passkey** (on by default) the key also stores a passkey for your user. Then you can leave the username empty, tap **Use Security Key**, enter the key's PIN and hold the key to the phone: the passkey tells the app who you are. If several users of the phone have a passkey on the same key, the app asks which one to log in. A passkey uses one of the key's limited slots; keys that can't store passkeys, or have no free slot, can be added with the switch off. When you remove a key, **Also delete from key** frees its slot. Some keys, such as YubiKeys with firmware before 5.2, cannot delete single passkeys; the app says so when you add one. Such a passkey stays on the key until its FIDO2 application is reset, which deletes all its passkeys and its PIN.
- **How it works**: the key computes a secret from a value the app sends; that secret unlocks the key that encrypts your data. Your data can only be opened with a registered key and its PIN, the recovery code, your password (while password login is on) or your fingerprint (if it is on).
- **Recovery code**: a 25-character code for when your keys are lost. It is shown only once; write it down and keep it safe. Creating a new code makes the old one stop working.
- **Password login off**: possible once you have two keys, or one key and the recovery code. The app then deletes your password, so it no longer works anywhere, and the login screen offers **Use Security Key** and **Use Recovery Code** instead. Keys and the recovery code can't be removed if fewer than these would remain. Deleting the user is confirmed with a key or the code.
- **Password login on again**: confirm with a key or the recovery code, then set a new password.
- Security keys and the recovery code belong to the user on this device; they are not part of a backup.

### Backup and restore

Open **Backup and Restore** from the menu to save a local user's data in one file, or to bring it back.

- **What a backup holds**: the local vaults with their entries, the Safeguard vaults with their Setup (server address, pinned certificate, login options) and client certificates with their private keys, and the avatar. The offline copies of Safeguard vaults are not included; after a restore, go online once to fetch them again. Safeguard passwords are never stored in a Setup, so they are not in a backup either.
- **Encryption**: the file (`.osbackup`) is encrypted with AES-256-GCM. The key is derived from a password you choose with PBKDF2-SHA256 and 600,000 iterations, and every backup gets a new random salt and IV. The password needs at least 12 characters and a strong rating, and **Create backup** stays off until it has them and is typed the same way twice. There is no way to open a backup without its password, so keep it safe.
- **Restore**: choose the file and enter its password. The app checks the password and the file before changing anything, then shows what the backup holds and asks for confirmation. Restoring replaces all of the user's vaults, entries, Safeguard Setups, client certificates and avatar with the backup's. A backup can be restored into any local user, also on another device.
- **Progress**: creating, checking and restoring a backup show a progress bar with the share done; most of the time goes into deriving the key from the password. The screen can't be left until the work has finished, so it is never cut off halfway.

## Logging in to Safeguard

In Safeguard Setup, enter the appliance address and choose one or more login methods. The app tries certificate login first. If that fails, it uses browser login when it is turned on, and otherwise asks for the password:

- **Certificate Login**: a client certificate and private key, used over mutual TLS.
- **Password Login**: an authentication provider and username. The app asks for the password at each login and never stores it.
- **Browser Login**: turn on "Use browser login" to log in on the appliance's own login page in a browser tab, using the OAuth 2.0 authorization code flow with PKCE. This works with every login method the appliance offers, including external identity providers and multi-factor authentication, and the app never sees the password. When it is on, it replaces the password prompt. Use "Log in with browser" to try it.

Setup can only be saved with a server address and at least one fully set up login method: a certificate with its private key, Password Login with a provider and a username, or Browser Login. If something is missing, **Save Configuration** opens one **Setup is incomplete** dialog that lists everything still needed; choose **Complete Setup** to finish it (the cursor goes to the address field if the address is missing), or **Discard** to leave without saving (a new vault is then removed). The authentication provider you chose for Password Login is kept when the app loads the appliance's own provider list, for example after you trust its certificate.

For browser login, the app briefly listens on a random port on the device's loopback address (`localhost`), where the appliance sends the login result. If the appliance uses a self-signed certificate, the browser shows its own certificate warning: trusting the certificate in the app does not apply to the browser. On Android, close the browser tab after the "Login complete" page; on iOS it closes by itself.

## Getting Started

### Prerequisites
- Flutter SDK 3.47.0 or newer (Dart 3.13 or newer)
- Git
- Android Studio / Xcode / Visual Studio for platform-specific tooling

### Install dependencies

```bash
flutter pub get
```

### Run the app

```bash
flutter run
```

To target a specific platform:

```bash
flutter run -d chrome
flutter run -d android
flutter run -d ios
flutter run -d windows
flutter run -d macos
flutter run -d linux
```

## Build

Android APK:

```bash
flutter build apk --release
```

iOS archive:

```bash
flutter build ios --release
```

macOS build:

```bash
flutter build macos --release
```

Windows build:

```bash
flutter build windows --release
```

Linux build:

```bash
flutter build linux --release
```

## Project Structure

- `lib/` - main application code
  - `main.dart` - app entry point
  - `models/` - data model definitions
  - `screens/` - UI screens and navigation
  - `services/` - backend, storage, and security services
- `assets/` - app assets and images
- `android/`, `ios/`, `windows/`, `macos/`, `linux/` - platform-specific projects

## Dependencies

Main dependencies used by the app:
- `flutter_secure_storage`
- `sqflite`
- `local_auth`
- `dio`
- `http`
- `encrypt`
- `pointycastle`
- `file_picker`
- `url_launcher`
- `yubikit-android` (Yubico's YubiKit 3.3, Android only, for FIDO2 security keys over NFC and USB; works with other vendors' keys too)
- `intl`

- requires access to an instance of the "One Identity Safeguard Privileged Password" appliance

## Notes

- The package is currently configured with `publish_to: 'none'` in `pubspec.yaml`.
- Customize `assets/images/` and configuration files before publishing.

## Screenshots

| | | |
| --- | --- | --- |
| <div align="center"><img src="assets/LoginScreen.png" width="180" alt="Login" /><br/>Login</div> | <div align="center"><img src="assets/CreateUser.png" width="180" alt="Create user" /><br/>Create user</div> | <div align="center"><img src="assets/OnlineTreeView.png" width="180" alt="Vault, tree view (online)" /><br/>Vault, tree view (online)</div> |
| <div align="center"><img src="assets/Vaults.png" width="180" alt="Vaults" /><br/>Vaults</div> | <div align="center"><img src="assets/AddVault.png" width="180" alt="Add vault" /><br/>Add vault</div> | <div align="center"><img src="assets/LocalVault.png" width="180" alt="Local vault" /><br/>Local vault</div> |
| <div align="center"><img src="assets/OfflineListView.png" width="180" alt="Vault, list view (offline)" /><br/>Vault, list view (offline)</div> | <div align="center"><img src="assets/AccountDetails.png" width="180" alt="Entry details" /><br/>Entry details</div> | <div align="center"><img src="assets/EditEntry.png" width="180" alt="Edit entry with password generator" /><br/>Edit entry with password generator</div> |
| <div align="center"><img src="assets/ShareEntry.png" width="180" alt="Share entry" /><br/>Share entry</div> | <div align="center"><img src="assets/SafeguardSetup.png" width="180" alt="Safeguard Setup" /><br/>Safeguard Setup</div> | <div align="center"><img src="assets/CertificateSetup.png" width="180" alt="Certificate login setup" /><br/>Certificate login setup</div> |
| <div align="center"><img src="assets/PasswordSetup.png" width="180" alt="Password login setup" /><br/>Password login setup</div> | <div align="center"><img src="assets/BrowserLoginSetup.png" width="180" alt="Browser login setup" /><br/>Browser login setup</div> | <div align="center"><img src="assets/AccountManagement.png" width="180" alt="User management" /><br/>User management</div> |
| <div align="center"><img src="assets/DarkMode.png" width="180" alt="Entry details in the dark theme" /><br/>Dark theme</div> | <div align="center"><img src="assets/BackupRestore.png" width="180" alt="Backup and restore" /><br/>Backup and restore</div> | <div align="center"><img src="assets/SaveSetupPrompt.png" width="180" alt="Leaving an unsaved Safeguard Setup" /><br/>Leaving an unsaved Setup</div> |
| <div align="center"><img src="assets/SetupIncomplete.png" width="180" alt="Saving an incomplete Safeguard Setup" /><br/>Incomplete Setup</div> | <div align="center"><img src="assets/BackupProgress.png" width="180" alt="Backup in progress" /><br/>Backup in progress</div> | <div align="center"><img src="assets/SecurityKeys.png" width="180" alt="Security keys, recovery code and password login" /><br/>Security keys</div> |
| <div align="center"><img src="assets/AddSecurityKey.png" width="180" alt="Adding a security key, saved as a passkey" /><br/>Add security key as a passkey</div> | | |
