# On-demand apps — an archived-app tier for app persistence (design)

<!-- backlog: A Play stack member the user never switched off is dropped from the seal at logoff -->
**Status:** built and shipped (P1-P5 below, and the Auto mode). The design is from 2026-07-25; "Problem" describes
that time. Open work is tracked in `docs/backlog.md`, not here. Extends app persistence
([app-persistence.md](app-persistence.md), #199–#202) and is the **app-tier analog of the 3-tier offline-media
model** ([#129 — 3-tier offline media](129-media-tiers.md); on the device, the `showOfflineMedia` tri-state in
`core/chooser/.../ProfileActivity.java`).

## Problem (July 2026)

App persistence (#201) was **binary and eager**: an app was either *kept* — sealed to the account **and
re-installed in full at every sign-in** — or off. Two costs fell out of "eager":

1. **Login cost.** Every kept app's APK set was materialised from the store and `PackageInstaller`-installed
   during the sign-in provisioning window, before the session was usable. A user who kept 15 apps but opened
   3 paid the full download+install for all 15 on every roam-in.
2. **Local storage.** Every kept app occupied `/data/app` for the whole session even if never opened —
   against the amnesiac model's "hold as little as possible locally" grain.

Meanwhile **media already had a third gear**: the offline-media screen (#129) lets each app's *maps & files*
be **Essential** (fetched at every sign-in), **Auto** (prefetched in the background), or **On-demand** (streamed
through the mediad FUSE layer on first access). Apps had no equivalent — the APK was always eager.

This gap also surfaced as a **UX confusion** (2026-07-25): the offline-media screen showed
"AliExpress — On-demand", which read as *the app* being on-demand, when it only meant the app's **data**
streamed on demand (the APK was fully installed). The missing app-tier concept was exactly what made that
label ambiguous. (A related label fix, done by NWP-20261105-10 — see *Related UX* below.)

## Goal

An app state — **On-demand** — that sits between *off* and *keep-installed*:

> The app is **sealed to the account** (its APK set rides `name#apps` like a kept app), but it is **not
> materialised locally at sign-in**. It appears as a **placeholder / archived icon**; the **first tap**
> fetches its APK set from the store, installs it, and launches — then it behaves like any installed app for
> the rest of the session.

**Auto** (#130) is the same placeholder, but the app is also installed by itself in the background after sign-in. So
the "Your apps" control has four states:

| App mode | Sealed to account? | At sign-in | On first tap |
|---|---|---|---|
| **Off** | no | nothing | — (not present) |
| **On-demand** | yes | placeholder icon only | fetch APK → install → launch |
| **Auto** | yes | placeholder icon, then installed in the background after landing when the network rule allows | opens at once; a tap before that fetches it |
| **Keep installed** (#201) | yes | full install | launches immediately |

The network rule is the one of offline media: Wi-Fi, or any network when "Download over mobile data" is on. What a
new app starts as depends on the store it came from (decision 2 below).

Wins: **faster sign-in** (materialise only what's opened), **less local storage**, and it extends the
roaming model's "materialise on demand" philosophy from files to apps. Best for users with many or large
kept apps (games, big shopping apps). Cost: a **first-tap download+install latency** and a **network
requirement at first open** (handled — see edge cases).

## Non-goals

- **Not** a replacement for keep-installed. Apps a user opens constantly should stay eager; on-demand is a
  per-app choice.
- **Not** partial/streamed *execution* of an app (no app-level FUSE). The unit is the whole APK set: it's
  fetched and installed in full on first tap, just **lazily**. (Media streaming stays media's job.)
- **Not** DRM/attestation-app rescue — same best-effort caveat as #201.

## Mechanism — two options for the placeholder + tap

The APK bytes ride `name#apps` as in #201 (CDC-deduped). For On-demand and Auto apps the seal adds a small metadata
snapshot (icon, label, signing certificates) and marks the APKs as deferred, so a sign-in does not fetch them. The
new machinery is (a) presenting a **placeholder** for an on-demand app, and (b) **materialising** it on tap. There
were two ways to get the placeholder + tap-to-materialise:

### Option A — native Android app-archiving *(chosen and built)*
Android 15+ (this build is Android 17) has **app archiving**: `PackageInstaller.requestArchive(pkg)` removes
the APK but keeps the app's data + a **launcher-rendered placeholder icon with a cloud/download badge**;
tapping it fires an **unarchive** flow (`ACTION_UNARCHIVE_PACKAGE` to the *installer of record*). We are
the installer of record (we install via our own `PackageInstaller` session, #200), so the unarchive
broadcast comes to **us** — and we service it by fetching the APK set from `name#apps` and completing the
install, instead of going to Play.

- **Restore:** the placeholder is registered as archived directly from the sealed metadata
  (`PackageInstaller.installPackageArchived`), with no install first. No APK is on the phone until the tap or, for
  an Auto app, until the background install.
- **Tap:** the OS shows the archived-icon UX for free; the unarchive intent routes to our `UnarchiveReceiver`
  in the roamed user; `UnarchiveService` fetches the APK set, installs it and opens the app.
- **Pros:** the placeholder + progress + tap affordance are **OS-native** — no Launcher3 fork, matches
  platform muscle memory. **What had to hold:** (1) the unarchive intent reaches our device-owner installer in
  the **roamed secondary user** under enforcing `endospore_priv` (sepolicy + installer-of-record), (2) archiving
  works for a **sideloaded** app: the placeholder comes from the sealed metadata, so no store record is needed,
  (3) the signer is preserved so app data still verifies: the placeholder carries the app's signing certificates.

### Option B — custom Launcher3 placeholder *(not built)*
Synthesise a launcher entry per on-demand app (icon from the sealed manifest); intercept its tap in
Launcher3 → call a chooser `MATERIALIZE-APP <pkg>` → fetch + `PackageInstaller` + launch, with our own
progress (reuse the #129 media-download ring). Full control, but a **Launcher3 fork** + we own the entire
placeholder/tap/progress UX.

**A was chosen** after a spike on the unarchive routing (P1 below).

## Data model

- **The keep-set has a per-app mode.** `files/nowhere-appkeep` holds one line per kept app, `pkg⇥mode` with
  `mode ∈ {installed, ondemand, auto}`, and an optional third column `group:<name>` for apps that come back
  together. **Back-compat:** a bare `pkg` line (no tab) reads as `installed`, so older keep-sets keep working.
- **Mode rides the sealed app-manifest**, not just the keep-set. `captureAppCode` writes `nowhere-appcode.list`
  (`pkg⇥versionCode⇥sideloaded⇥mode⇥apk…`), so the sealed `name#apps` manifest carries the mode. Restore branches
  on the manifest **without** needing the roamed keep-set readable at install time (it's mid-restore into the
  roamed user's CE).
- **The mode only changes how an app comes back:** the APK bytes in `name#apps` and the footprint/billing are the
  same for every mode.

## Phasing (all built)

- **P1 — mechanism spike + data model (no user-visible tier yet).** Prove Option A: from a device-owner
  `PackageInstaller` session in the **roamed user**, archive an installed 3rd-party app, confirm the
  placeholder renders, tap it, and confirm the **unarchive intent reaches our installer** so we can complete
  it from local bytes. In parallel, land the **back-compat keep-set mode** + the **manifest `mode` column**
  (capture writes it; restore reads it but still installs everything — no behaviour change yet). Deliverable:
  a go/no-go on A vs B, plus the data-model foundation. *Self-contained + review-ready: the data-model change
  is inert (mode defaults to `installed`) and the spike is throwaway.*
  **Spike done (2026-07-25): GO on A.** `pm archive` / `pm request-unarchive` are shell-available;
  the apps restored by #200 already showed `installerPackageName=com.nowhere.chooser`; `pm archive` returned
  *"Installer does not support unarchival"* — so the only missing piece was the chooser **declaring the unarchive
  receiver** (decision 1), which became the P2 entry point. Also observed: #200 installed the APK in **user 0**
  (installer = chooser), where it stayed across logoff. That is fixed (`DIA-20260730-06`): the install targets the
  roamed user only.
- **P2 — restore honours on-demand.** Restore installs `installed` apps and, for `ondemand` and `auto` apps,
  raises the **placeholder** (Option A) — nothing materialised beyond it.
- **P3 — materialise on tap.** The tap fetches the app's APK set from `name#apps` via caps → `PackageInstaller`
  session → launch, with progress (on the icon and in a notification) and a clean **offline-tap** message.
- **P4 — the mode picker.** Each "Your apps" row has a chip with the app's mode; it opens a picker with **Off /
  On-demand / Auto / Keep installed**. The sideloaded one-time warning is preserved, and the summary of the kept
  apps says how many are Auto and how many On-demand.
- **P5 — eviction (reclaim).** Built (#206): an On-demand app not used for 3 days goes back to its placeholder by
  default — the app-tier analog of on-demand-media eviction. Its bytes stay in `name#apps`, so the next tap
  installs it again. Your apps > ⋯ > Re-archive idle apps offers Never, 1 day, 3 days and 1 week. An app that works
  without being opened (the current keyboard, the always-on VPN, an accessibility service, a notification listener,
  a role holder) is kept. There is no storage budget.

## Edge cases

- **Offline first tap:** no network → cannot materialise. The user gets a clear "connect to the internet"
  message, never a silent failure or a crash: the service reports `UNARCHIVAL_ERROR_NO_CONNECTIVITY` and Android
  shows its own dialog. The next tap tries again. (Seen on a Pixel 7a, userdebug build 2026101402, 2026-10-15.)
- **First-tap latency:** a large app (game) may take a while. Progress UX is mandatory (P3), not optional.
- **Sideloaded on-demand:** works — the bytes and the placeholder's metadata are in `name#apps`.
- **Update drift:** the sealed APK is the in-session snapshot; on-device auto-update (Aurora/F-Droid) may
  bump an installed app later. An on-demand app materialises at its **sealed** version; document that.
- **Signature:** archive→unarchive must preserve the original signer so restored app data still verifies — same
  requirement as #201 restore.
- **Amnesia:** an on-demand app's local bytes are wiped at logoff like everything else; the account copy in
  `name#apps` is the only persistence. No new at-rest exposure.

## Related UX — the "installed app shows On-demand" label

The offline-media screen (`showOfflineMedia`) shows each app's **data** tier (Essential/Auto/On-demand), and an
*installed* app labelled "On-demand" there read as the app being on-demand. The two surfaces must clearly
distinguish "app: on-demand" from "app's data: on-demand."
**Done (NWP-20261105-10, Q074, decided 2026-10-20):** each row's control is captioned "Maps & files" and the words
stay; the media tier is not renamed.

## Decisions (sign-off)

1. **Mechanism → A (native archiving) or B (Launcher3 placeholder)? — RESOLVED → A** (P1 spike, lynx,
   2026-07-25). `pm archive` / `pm request-unarchive` are shell-available, and the #200-restored apps already
   carry `installerPackageName=com.nowhere.chooser`, so the unarchive intent routes to **us**. The one
   requirement A imposes: **the chooser (installer of record) must declare unarchival support** — until it
   registers the unarchive receiver, `pm archive` fails `Installer does not support unarchival`. No Launcher3
   fork. **B retired to fallback-only** (revisit only if the receiver can't be wired under the enforcing
   roamed user). That receiver is the entry point for P2.
2. **Default tier for a newly-kept app → `installed` or `ondemand`?** Recommendation: keep **`installed`**
   the default (least surprise; today's behaviour), with on-demand an explicit per-app choice — revisit once
   P4 measures real login-time savings.
   *(Overtaken 2026-08-25 by `NWP-20260825-15` and `-18`: the starting mode is per store. An app from nApps starts
   as Auto, one from any other source as Off; Google Play's own apps are kept On-demand while Google Play is turned
   on. Settings > Configuration changes the defaults.)*
3. **Eviction (P5) → automatic under a budget, or opt-in only?** Answered as built: automatic after idle time,
   3 days by default, no budget.
4. **Work id** for the build track: DIA-20260725-02, and DIA-20260813-11 for Auto.

## Tasks (all built)

- **P1** — mechanism spike (A: archive/unarchive routing in the roamed user) + back-compat keep-set mode +
  manifest `mode` column (inert). Go/no-go on A vs B.
- **P2+P3** — restore produces the placeholder + materialise-on-tap (fetch `name#apps` → install → launch) +
  offline handling + progress. First user-visible slice; ships together.
- **P4** — "Your apps" Off / On-demand / Auto / Keep installed + storage accounting split + copy.
- **P5** — eviction / reclaim (re-archive unused on-demand apps).

Relates to #201 (this is its P4+), #129 (the media tri-state this mirrors), and #168 (cross-device app-code
re-download — the same `name#apps` fetch primitive P3 uses).
