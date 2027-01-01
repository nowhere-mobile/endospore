# App model

How apps work when the OS is stored on the phone and the person's state roams. The mechanism in detail is in
[app-persistence.md](app-persistence.md) and [app-persistence-ondemand.md](app-persistence-ondemand.md).

Decided 2026-06-09: app code is "metadata + re-download (not carry)". *(superseded 2026-07-25: the code of an app that
the person keeps is sealed and carried with the profile)*

## The three-way split

A naive "all of `/data` roams" would be wrong. `/data` holds three different kinds of thing:

| Slice of `/data` | Examples | Treatment |
|---|---|---|
| **Private data** | `/data/user/<id>/<pkg>`, accounts, settings, Keystore keys, media and files | encrypted and roamed; **erased at log off, or at the next boot after a power-off** (ciphertext until then) |
| **App code** | the APK files of an app under `/data/app` | encrypted and roamed for the apps that the person **keeps** |
| **Regenerable** | compiled code (`oat`, `dalvik-cache`), an app's `cache/` and `code_cache/` folders | not saved; Android and the apps make it again |

## App code: carried with the profile

A session is a fresh Android user, and its user-installed apps go with it at log off. So the profile brings their code
back itself:

- **The person chooses per app**, on the Your apps screen: **Installed**, **Auto**, **On-demand** or **Off**. A new app
  starts with a choice that follows its store: Auto for an app from nApps, Off for one from any other store or from a
  file. Settings > Configuration changes the defaults. An app that the F-Droid app installs is meant to follow the
  choice for nApps, but today it is not kept until the person turns it on. On Endospore, turning **Google Play** on
  keeps the Play Store and Play services too, On-demand at first; Play services follow the quickest mode of the kept
  apps that need them ([ondemand-sandboxed-play-group.md](ondemand-sandboxed-play-group.md)).
- **What is saved.** For each kept app every APK file, the base and its splits (`ProfileActivity.captureAppCode`,
  `appcode_seal` in `nowhere_roamd.sh`), in a part of the profile of its own (`name#apps`). An On-demand or Auto app
  also gets its icon, name and signing certificates saved. An unchanged APK is stored once per profile. Kept apps count
  toward the profile's storage.
- **What comes back** (`ChooserActivity.installRoamedAppCode`):
  - an **Installed** app is downloaded from the profile's store and installed during the sign-in;
  - an **On-demand** app shows its icon, and the first tap downloads, installs and opens it;
  - an **Auto** app shows its icon and is then installed in the background, when the network rule allows it.
- **An app of the OS image** needs no saved code. The sign-in enables it for the new session's user
  (`provisionRoamedApps`).
- **An app that is Off** is not carried: its code and its data are gone at log off. Nothing downloads it again from the
  store that it came from. The person installs it again.

What this gives: a sideloaded app comes back like any other, and a sign-in depends on no app store. What it costs: the
APKs take space in the profile, and they come from the phone that saved them. So an app that is delivered as splits
comes back with the splits chosen for that phone's screen and processor.

## Restore ordering

A restored data folder belongs to no app until the app is installed, and Android's installer wipes a folder with the
wrong owner. So the sign-in keeps the data of a kept app apart until its code is there:

1. The data comes back from the store and is parked in a holding folder (`hold_ondemand`).
2. The app is installed for the session's user, at the sign-in or later at a tap.
3. The data moves into the app's own folder and gets the app's new user id (`RESTORE-ODDATA`).

Permissions follow the install (`GRANT-PERMS`), because Android grants them only to an app that is there.

## dexopt / ART

Compiled code is derived from the APK and the OS. It is not saved: Android compiles a user-installed app again on the
phone. On Endospore that happens at the install, and it is part of the time that an Installed app adds to a sign-in.

## Privacy boundary

The app **list** says a lot about a person, so it is private: it is part of the encrypted state. The app **code** would
say the same, so it is encrypted under the profile's key too. The store holds encrypted pieces and sees their sizes.

## Dependencies and caveats

- **Kept apps need the profile's store.** Without a network, a tap on an On-demand app says so and the next tap tries
  again. Its data stays in the holding folder and is saved with the profile.
- **Version drift.** A kept app comes back in the version that was saved. A store app updates it during a session. For
  the apps in the OS image see [bundled-app-updates.md](bundled-app-updates.md).
- **Apps that check the device** (some banking apps) may refuse to run: Nowhere does not pass Google's strong device
  check. That does not depend on this model.
