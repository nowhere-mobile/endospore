# App persistence across roam — design (DIA-20260724-07)

**Status:** built and shipped (P1 capture, P2 restore, P3 the Your apps screen). "Problem" and "Behaviour before
this work" describe July 2026.

## Problem

Apps a user installed *inside* a roamed session did not survive a logoff. Reported 2026-07-24: a user
installed **Thunderbird** (F-Droid) and **AliExpress** (sideloaded APK); both worked in-session and both were
gone after logoff → login. This broke the core promise — *your whole profile roams with you* — for
user-installed apps, and left their restored app data orphaned.

## Behaviour before this work (July 2026)

The seal captures the user's **app data** (`/data/user/N`), **files/media**, and a **list of installed
package names** (`GET-APPS`). On login, `provisionRoamedApps`
([`core/chooser/.../ChooserActivity.java`](../core/chooser/src/com/nowhere/chooser/ChooserActivity.java),
`provisionRoamedApps` / `baseApps` / `installExistingFor`) installs, for the fresh ephemeral user:

1. every launchable **system** app on the device (dynamic `baseApps()`), and
2. the sealed **name list** — each via `PackageManager.installExistingPackageAsUser` (**install-existing**).

`install-existing` only *enables* a package whose **APK is already on the device**. So:

- **Bundled/system apps** (Camera, Gallery, the browser, and any app baked into the image) always come back —
  their APK is in `/system`/`/product` and never GC'd.
- **User-installed apps did not.** They install into `/data/app` for that user only. On logoff the ephemeral
  user is **reaped**; it was the sole installer, so PackageManager **garbage-collects the APK**. On the next
  login `install-existing` had no APK to enable → the app never appeared, and the restored `/data/user/N` data
  for it was orphaned.

The code names this gap directly: *"device-local install-existing **for now** — the cross-device code fetch
from Aurora/F-Droid is the productionization."* It corresponds to backlog gaps **#29** (cross-device app-code
re-download) and **#157** (Aurora/F-Droid ecosystem).

Thunderbird was not a bundled/system app in that image, so it behaved exactly like the sideloaded AliExpress.
**The source (F-Droid vs sideload) made no difference** — there was no re-download path, and `install-existing`
is device-local only. Whether an app survived depended on whether it happened to be **bundled** in that build —
an inconsistency the user could not see and shouldn't have to reason about. The design had to erase that
distinction: *if I installed it, it comes back.*

## Goals

- A user-installed app — **any source, including sideloaded** — reappears, functional, after logoff→login,
  cold-lock→resume, **and** after roaming to a different device.
- Works **offline** — no dependency on the original source (F-Droid/Play) being reachable at login.
- Storage cost is **bounded, visible, and deduplicated** across a profile's saves and devices.
- **Amnesia preserved**: no readable app code persists on the OS between sessions; the code rides the
  encrypted, content-addressed store like the rest of the profile.

## Non-goals

- App **update** management / an app-store UX (separate: #157 Aurora, #169 bundled-app update gating).
- Making **DRM / hardware-attestation** apps (banking, some streaming) work across roam — best-effort
  re-install + re-auth; may refuse. Documented, not solved.
- Persisting **bundled/system** apps — already handled by `install-existing`.

## Options

| | Mechanism | Sideloaded APK (AliExpress) | Offline | Storage |
|---|---|---|---|---|
| **A. Seal the APK bytes** *(recommended)* | Capture the user's 3rd-party APKs into the content-addressed store; re-`pm install` on restore | ✅ | ✅ | APK bytes in footprint, but **CDC-deduped** within the profile (an unchanged APK is stored once) |
| **B. Record source + re-download** | Seal `(pkg, source, version)`; re-fetch from F-Droid/Aurora at login | ❌ no source for a sideload | ❌ needs network | tiny |
| **C. Hybrid** | Bytes for sideloads, re-download for store apps | ✅ | partial | medium |

**Recommendation: A.** It is the only option that handles sideloaded APKs, it works offline (matching the
roaming model — *everything* moves with the profile), the content-addressed store keeps an unchanged APK once per
profile, and it reuses the existing seal/restore machinery. (Two profiles never share chunks: each encrypts with
its own key.) B is a strict subset that fails the reported AliExpress case; C's complexity isn't justified once the
per-app opt-in bounds the storage.

## Recommended design (A)

### Capture (at seal, before the reap)

- **Which apps:** the kept apps among the roamed user's installed packages, and only those that are **not
  system** — i.e. genuinely user-installed 3rd-party apps. System and updated-system packages are left out by
  their `ApplicationInfo` flags.
- **What bytes:** the full APK set from `/data/app/<pkg-dir>/*.apk` — **base + every split** (density / abi /
  language). Missing a split makes the re-install fail, so capture is **all-or-nothing per package**.
- **Who:** the **root worker** (roamd/agent) reads `/data/app` (the chooser can't read other packages' APK
  files; root can). Capture must run at the **exit verb, while the user is still alive**, before the reap GCs
  the APKs — same ordering constraint as the seal and the Wi-Fi-mirror capture.
- **Where it goes:** APK bytes → the content-addressed store (CDC chunks → dedup). An **app-manifest** in the same
  scope (`manifest.tsv`) records one line per app: package, version code, sideloaded flag, keep mode and the names
  of its APK files. This adds to the **profile footprint** (billed).

### Restore (at the login provisioning window)

- The worker restores `name#apps` into the gate's `files/.appcode` with a manifest, and the **chooser** (device
  owner) installs from there: after the install-existing of the bundled set (`provisionRoamedApps`), it installs
  each Installed app with a **session-based `PackageInstaller`** (multi-APK / splits) for the roamed user,
  `INSTALL_REASON_USER`. An On-demand or Auto app gets a placeholder instead
  ([app-persistence-ondemand.md](app-persistence-ondemand.md)).
- **Ordering:** after the install-existing of the bundled set, **before** `GRANT-PERMS` (permissions need the app
  installed). A resume from cold lock reinstalls nothing: the session's apps are still on the phone.
- **Failure is per-app non-fatal** — one bad/rejected APK must never blank the login (mirror the best-effort
  `untarFrom` pattern).

### Split of responsibility

| Step | Actor | Why |
|---|---|---|
| Resolve which packages + each one's APK + split paths | chooser (`ProfileActivity`, roamed user) | has live PackageManager visibility; the su:s0 worker **can't query `pm`** (the `cmd`→system_server fd denial), so it can't enumerate — it needs the paths handed to it (same reason `captureAppList`/`capturePerms` are chooser-side) |
| Read the APK bytes from `/data/app` + `push name#apps` | root worker (roamd) | can read `apk_data_file` + run `nowhere_agent push`; runs in the `out` verb (every save, and the logoff before the reap GCs the APKs) |
| Store (content-addressed) | agent `push` | existing dedup machinery |
| Re-install for the roamed user (`PackageInstaller`) | chooser (device owner) | `pm install` hits the device-owner wall for the worker |

## Decisions required (sign-off)

1. **Security posture — persisting executable code that auto-installs on every device the profile touches.**
   The verified-OS guarantee does **not** extend to user apps; a malicious APK in a profile would re-install
   (as device owner) on each roam-in. Options: (a) allow all — the user's own profile, own choice, same as any
   phone; (b) store-sourced only, block sideloads — safer but breaks AliExpress and re-introduces an
   inconsistency; (c) allow all but **explicit per-app opt-in** with a one-time warning for sideloaded APKs.
   **Recommendation: (c).** It doubles as the storage control and makes the persisted set intentional.
2. **Storage / billing.** Persisted APKs count toward the paid footprint. Options: automatic (all user apps) /
   per-app opt-in / a budget. **Recommendation: per-app opt-in** — a "keep on my account" toggle, reusing the
   offline-media pin UX (#108). Bounds cost and satisfies decision 1 in one control.
3. **Work ID** for the build track.

## Edge cases

- **Splits:** capture all; install as one `PackageInstaller` session.
- **Version drift:** the sealed APK is the in-session snapshot; on-device auto-update can bump it later.
- **Signature:** re-install preserves the original signer (same bytes → same key), so signed app data still
  verifies.
- **DRM/attestation apps:** best-effort; may re-auth or refuse (non-goal).
- **Large apps / games:** the per-app opt-in bounds the cost; an unchanged APK is not uploaded again.

## Phasing

- **P1 — capture (built, DIA-20260724-07):** the chooser resolves each opted-in package's APK + split paths at
  logoff (`ProfileActivity.captureAppCode` → `files/nowhere-appcode.list`, one line
  `pkg⇥versionCode⇥sideloaded⇥mode⇥apk…`, with an optional `group:` token at the end);
  the su:s0 worker (`appcode_seal` in `nowhere_roamd.sh`, in the `out` verb) copies the bytes to a disk staging
  dir → `push s3 name#apps` — a sealed **sibling scope** exactly like `#media` (own head, CDC-deduped, kept off
  the login-critical vault + its #58 snapshots); `profileFootprint` fans out to `#apps` so the bytes are billed +
  never GC'd, and `isPerUnitRef` treats `#apps` as account-shared so a kept app roams to a *different* device.
  Gated by the profile's keep-set (P3); what a new app starts as is under Decision 1 below. The
  `persist.nowhere.appcode` system property is a dev override: `"all"` = every user-installed app (the measurement
  mode), else a package list that is added to the keep-set. *Deliverable: measured real footprint of Thunderbird +
  AliExpress via a capture-all pass, to validate the storage model.*
- **P2 — restore (built, DIA-20260724-10):** the worker restores `name#apps` (an Installed app's code is sealed
  **essential** — `NOWHERE_ONDEMAND_MEDIA=0` on the push — so it never comes back as a mediad stub; the APKs of
  On-demand and Auto apps stay in the store until they are fetched) into the USER-0 chooser's
  `files/.appcode` staging (chown'd to the chooser). The device-owner chooser (`ChooserActivity.installRoamedAppCode`,
  run **before** the `GET-APPS` install-existing pass) installs each Installed app via a **`PackageInstaller` session**
  (base + every split), then `installExistingPackageAsUser` enables it for the roamed user. Per-app **non-fatal**;
  the staging is deleted after (amnesia). The unit test `TestAppsScopeRestoresWhole` covers the round trip.
- **P3 — opt-in UX (built, DIA-20260724-11):** the real opt-in is a per-profile **keep-set** (`files/nowhere-appkeep`,
  one line per app with its keep mode, seals + roams); `captureAppCode` reads it, and the `persist.nowhere.appcode`
  property is demoted to a dev/measurement override. The **Apps** tab of Profile (`ProfileActivity.showYourApps`, the
  Your apps screen) lists the user-installed apps (icon + label + ~size + "sideloaded") with a per-app **keep mode**:
  Off, On-demand, Auto or Installed. Keeping a *sideloaded* app shows a one-time warning (roamed ack marker).
  Accounting: a live total behind that screen's "⋯" button + a "Kept apps: N · ~X MB" line on the Storage screen.

## Sign-off (resolved 2026-07-25)

- **Decision 1 (security posture) → (c): allow all sources, per-app opt-in.** Any app — including
  sideloaded — may persist, but only the ones the user explicitly opts into ("keep this app on my account"),
  with a one-time warning the first time a *sideloaded* APK is kept. Nothing persists by default.
  *(Superseded in part 2026-08-25, `NWP-20260825-15` and `-18`: the default is per store. An app from nApps starts
  as Auto, so it is kept without a further choice; an app from Play Store, Aurora Store, the GrapheneOS App Store or
  anywhere else, a sideload included, starts as Off. Google Play's own apps are the exception: they are kept On-demand
  while Google Play is turned on. Settings > Configuration changes the defaults.)*
- **Decision 2 (storage/billing) → per-app opt-in.** The same "keep this app" toggle governs cost; it reuses
  the offline-media pin UX (#108). A budget-cap on top is deferred — revisit after P1 measures the real
  footprint of a couple of real apps.
- **One mechanism satisfies both**: a per-app *keep this app* toggle. It is the gate for capture (P1 stores
  only opted-in apps as a shipped default; a dev/measurement pass may capture-all to size the footprint) and
  the control the "your apps" surface (P3) exposes.
- Work ID: **DIA-20260724-07**.

## Tasks (raised — project tasks #199–#202)

- **T1 (P1) — #199:** capture user-installed APK sets at seal (roamd/agent) + write the app-manifest. **Built**.
- **T2 (P2) — #200:** restore — worker restores `name#apps` → user-0 chooser `.appcode`; chooser `PackageInstaller` (splits) + `installExistingPackageAsUser`, non-fatal per app. **Built** (PR #471).
- **T3 (P3) — #201:** per-profile keep-set (`nowhere-appkeep`) + "Your apps" toggle screen + one-time sideload warning + storage accounting. **Built**.
- **T4 — #202:** security sign-off — the persist-executable-code decision (decision 1 above).
- **Follow-on — on-demand app tier (built):** two more keep modes, On-demand and Auto, so a kept app can ride the
  account as a **placeholder** and get its APK on the first tap or in the background after sign-in — the app-tier
  analog of on-demand media (#129), for faster sign-in + less local storage:
  [app-persistence-ondemand.md](app-persistence-ondemand.md).

Relates to #29 / #157 (the Aurora/F-Droid ecosystem is the online-refresh complement to A's offline-first
seal-the-bytes approach).
