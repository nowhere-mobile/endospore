# On-demand sandboxed Play: one tap brings the whole group back

**Built.** Sandboxed Google Play is several apps that only work together. A profile keeps them as one group: one tap on
the Play Store, or on an app that needs it, installs the whole group, with its data, its Google account and its keys.
This document extends the On-demand apps of [app-persistence-ondemand.md](app-persistence-ondemand.md).

The code is in `core/chooser` (`AppDeps`, `ProfileActivity`, `UnarchiveService`, `ChooserActivity`), in the worker
`core/vendor-common/bin/nowhere_roamd.sh`, and in the OS source patches named below.

## Why a group

An On-demand app is only an icon after a sign-in. Its APK and its data come back at the first tap. Play services often
has the most data of all apps in a profile, so it gains the most from this. But one app at a time does not work for
Google Play:

1. **A tap brings back one app.** Android's unarchive names one package. Play services is not a declared dependency of
   the Play Store or of an app that uses it; they talk to each other when they run.
2. **Play services cannot be tapped.** It has no launcher activity, so it has no icon to show.
3. **Each part needs the others.** The Play Store cannot sign in or download without Play services. Many Google apps
   look for the Play Store app itself: with Play services alone, YouTube said "device not compatible"
   (`DIA-20260803-01`). Another store app does not pass that check, because it has another package name.

The group is `sandboxed-play`: the Play Store (`com.android.vending`), Play services (`com.google.android.gms`) and,
where it exists, the Google Services Framework (`com.google.android.gsf`). GrapheneOS removed the framework for
Android 15 and later, so on Endospore the group is two apps.

## Which mode the group has

- `files/nowhere-appkeep` lists the kept apps, one line each: package, mode (Installed, Auto or On-demand) and an
  optional `group:<name>`. The Play packages have a built-in group (`DEFAULT_GROUPS`), so no tag has to be written.
- An app that uses Play services has the `com.google.android.gms.version` entry in its manifest. When such an app is
  kept, `nowhere-playdeps` records it. The record roams with the profile, because the manifest cannot be read while the
  app is only an icon.
- `reconcilePlayStack` runs at every change in "Your apps". It takes the strongest mode among the kept apps that need
  Play (Installed, then Auto, then On-demand) and gives that mode to Play services and the framework. These two do not
  show in "Your apps".
- The Play Store does show there. **A mode the user chose for it stays:** a Play Store set to On-demand stays On-demand
  beside an Installed app that needs it. Its own mode counts as a need, so a rule that raised it would hold it at
  Installed for good. A Play Store that only came along with another app follows the group.
- When no kept app needs the group any more, its data is no longer saved. Its code stays in the account, so that the
  group can come back (`NWP-20260826-13`, `NWP-20260830-08`).
- Once at every sign-in the same rule raises a group member whose mode is too low, except a Play Store whose mode the
  user chose (`NWP-20261201-06`). That step never adds, lowers or drops one.
- A list that cannot be read changes nothing.

**The user's choice for the whole profile.** On Endospore, Profile > Apps has a **Google Play** row
(`NWP-20261122-06`). While it is Off, the Play Store is not put back, and an app that needs it asks at its tap, with
Install anyway or Not now (`PlayNeed`). Installing the Play Store by hand turns the row On again. With no choice made,
with Google Play On, and always on Diaspore, a Play Store that is switched off comes back as long as a kept app needs it.

## Sign-out and sign-in

- **Saving.** The APK set of every kept member goes into the `name#apps` scope. For an On-demand or Auto member the
  APKs are marked as deferred, so a sign-in does not fetch them.
- **The icon's certificate.** With the APK set goes a small record from which the icon is raised: version, label, icon
  and signing certificate. It holds the app's current signer only (`captureArchivedMeta`). The Play packages have changed
  their signing key; an icon raised from the old and the new certificate looks like an app with two signers, and Android
  then refuses the real app over it (`INSTALL_FAILED_UPDATE_INCOMPATIBLE`).
- **Sign-in.** Only a member with a launcher activity gets an icon: the Play Store. Play services gets none and waits
  for the tap, or in Auto mode for the background install after the sign-in. The data of both stays in the store until
  then (`NWP-20261130-03`).
- **An Installed member** is installed during the sign-in. Its data was set aside first, and `RESTORE-ODDATA` puts it
  back right after the install.
- **GrapheneOS's install check.** GrapheneOS lets only its own app source and the adb shell install the Play packages.
  `editions/endospore/build/patches/endospore-gmscompat-chooser-exempt.sh` lets the chooser do it too, in three cases:
  the chooser started the install, the chooser is the installer of record (a tap keeps the original installer as the
  one that started it), or the install is only an icon with no code.

## The tap

1. **What comes first.** `appDeps` lists it: for the Play Store, the group's other members; for an app outside the group
   that is recorded as needing Play, the whole group. A member that is already installed with its data is skipped. One
   that is installed without its data gets only the data step.
2. **The question.** When a member of the group has to be fetched first, the tap shows the size and asks (decided
   2026-10-24, `PlayFetchAsk`). Not now, or no answer within 60 seconds, fetches nothing and leaves the icon. The
   background install of Auto apps does not ask.
3. **One member after the other**, Play services before the Play Store, and the tapped app last. For each one: fetch its
   data and its APKs, install it, then put its data, permissions and keys in place (`MATERIALIZE-APP`, the install,
   `RESTORE-ODDATA`). Nothing is installed before its data is on the phone.
4. **Progress.** A notification shows `Downloading <app> (n of m)` with the bytes. Android's own ring on the icon ends
   before a long download does.
5. **A failure.** When one member fails, the tapped app is not installed and its icon stays. An app installed without its
   group could not work, and the icon that could fetch the rest would be gone. The next tap fetches only the pieces that
   did not arrive (`NWP-20261210-10`).

Measured on a Pixel 10, build 2026082001, on 2026-08-20: a first tap on an app that needs Play fetched the group and the
app, about 130 MB, in about 2.5 minutes. On a Pixel 7a, build 2026111001, on 2026-11-11, two such apps were tapped one
second apart: one question, one fetch of the group, both apps installed. That took about 10 minutes, 4.5 of them for
Android's installation of Play services.

## The Google account and the check-in

- **When the account is placed.** The account databases are in the `name#sys` scope. The sign-in places the account at
  once, also when Play services is not installed yet. Only when the data of Play services was set aside on the phone for
  a later tap, as after a save from an older build, it leaves the marker `/data/nowhere/acct-deferred-<uid>` instead,
  and the data step of Play services places the account. Android deletes an account when the app that registered its
  type is gone; the reload below first removes the old registrations, so that the account is kept.
- **Android has to read the databases again.** Its account service keeps them open and would go on with what it read
  before. `editions/endospore/build/patches/endospore-ams-account-reload.sh` adds two shell commands that close them and
  open them again; the worker puts the databases in place in between (`acct_reload`).
- **The data step waits for the exact type.** Before it places the account, `wait_acct_authenticator` waits up to 30
  seconds until Android's list of authenticators has the whole type `com.google` (`acct_type_registered`). The list is
  binary XML, and a search for a part of the name is not enough: Gmail's own account types contain `com.google` too
  (`NWP-20261121-03`).
- **With Play services Installed**, the sign-in places the account itself and then stops the Play Store, so that it
  starts with the account.
- **The check-in does not roam.** A freshly installed Play services has no identity at Google until it checks in (which
  gives Play services an `android_id`). A Play Store that started before that shows "try again" until it is stopped. So
  at a tap the worker sends the check-in broadcast as soon as the data of Play services is back, before the Play Store
  is installed. What the broadcast does on a phone is not shown (see "Open work").

## An app can run before its data is back

Android makes an app's data folder at the install, so the data can only be moved in after it. The chooser suspends an
On-demand or Auto app right after its install until its data is back (`OdDataBarrier`, `NWP-20261130-03`), so the user
cannot open it in that gap. But the app may already run: GrapheneOS's compatibility layer (gmscompat) binds a service of
an app that uses Play the moment it is installed. The app then starts as new. It writes an empty store, and it makes its
own Keystore keys under the names that the user's real keys have. A doorbell app came back signed out this way
(`DIA-20260803-02`). Four rules keep the user's state:

1. **The restored key wins.** Android's key database accepts two live rows with one name, and every later lookup of that
   name then fails. `nowhere_import_keys` first releases the row that holds the name, then inserts the restored key.
2. **Restored keys are imported before a lookup**, not only after a miss. The app made the very key that it looks up, so
   a miss does not come.
3. **The app is stopped before its data is copied back** (`odrestore`). Otherwise it writes its empty state over the
   restored one. By default Android sends no broadcast to an app that was stopped in this way, so the check-in broadcast
   above carries `--include-stopped-packages`.
4. **The keys are handed over a second time after the data is in place** (`ks_restage`, `NWP-20261215-05`). The keystore
   reads a staged bundle only once, and the early start can use it up: the app then has its keys but no data, makes new
   keys, and the data that arrives later does not open with those. This rule has not been proven on a phone yet.

## Build notes

- Rules 1 and 2 are in `editions/diaspore/build/patches/keystore-roam.sh`, a source patch of keystore2: they need a new
  system image. Rules 3 and 4 are in the worker script in `/system/bin`.
- **A change to a framework `patches/*.sh` only takes effect if the build applies it to the OS tree again.**
  `stage-vendor.sh` and `m` handle `core/`, not the framework patches. The first build with the second and third case of
  the install exemption above shipped without them for this reason (2026-08-02). On Endospore `build-device.sh` applies
  the patches at every build; on Diaspore run `editions/diaspore/build/apply-patches.sh <tree>` before `m`.
- **`keystore-roam.sh` refuses to run over an older copy of itself.** Each of its steps replaces text of the untouched
  source, so a second run cannot work, and skipping would ship a build without the newer fix. Revert first, then run it
  again:

  ```
  git -C <tree>/system/security/keystore2 checkout -- src/
  rm -f <tree>/system/security/keystore2/src/nowhere_roam.rs
  ```

## Closed limits

- An Installed app with a group tag lost its data at every sign-in. *(Closed: `NWP-20260903-15`, proven on a Pixel 7a on
  2026-09-03, build 2026090202 with that day's worker, agent and chooser: an Installed app with a group tag keeps its
  data.)*
- A session PIN did not survive a roam. *(Closed: proven on a Pixel 7a, build 2026101302, on 2026-10-13: the PIN survives
  a sign-out and a sign-in.)*

## Open work

The rows in `docs/backlog.md`, by title:

- *"Carried Keystore keys fail every operation after a roam on the same phone (`VERIFICATION_FAILED`) ..."*: the phone
  run of rule 4 above, and stopping the early start itself.
- *"roamd's checkin kick on the on-demand Play path reaches nothing ..."*
- *"First tap on an on-demand Play-client app costs ~130 MB and ~2.5 min before the app opens"*: the question at the tap
  is built; the rest of its phone check is left.
- *"A Play stack member the user never switched off is dropped from the seal at logoff, and can then never come back"*
- *"Google Play services are reinstalled and compiled from scratch at every session, on every phone, after home"*
