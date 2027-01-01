# nApps: search and install F-Droid apps

**Built.** nApps, the store app on the phone, searches F-Droid's catalog and installs an app from it for the signed-in
user. The search runs on the phone, in a signed copy of F-Droid's index. No F-Droid client is bundled (removed
2026-08-01).

The code: the index and the search in `core/agent/index.go`, its signing key in `core/agent/index_key.go` and
`index_key_fetch.go`, the download in `core/agent/catalog.go`, the screen in `core/napps`, the installation in
`StoreService` and `StoreInstaller` of `core/chooser`, and the job that makes the index in
`core/vendor-common/prebuilts` (`trim-fdroid-index.py`, `build-icon-pack.py`, `publish-fdroid-index.sh`). Comments in
the code call that job "Phase A" and the daemon's part "Phase B".

## What leaves the phone

- **The search text stays on the phone.** nApps has no network permission. It asks the chooser, the chooser asks the
  login daemon, and the daemon searches its own copy of the index.
- **The index is one public file**, the same for every phone. nApps asks for a newer one when it opens (see "Refresh and
  rollback").
- **An app comes straight from its repository**: f-droid.org, or a vendor's own. That server sees the network address of
  the request and which file is asked for. Before the download the phone asks our gateway for the profile's storage plan
  and reads the profile's own records in the store, to see whether the app fits. No request to our servers names the app.
- **Icons.** An app that only the index has gets its icon from a pack on the phone. If the pack has none, the row shows
  no icon; it is never fetched. The curated list, with which nApps opens, is different: its icons are addresses on
  f-droid.org, and the daemon fetches the icon of each listed app that is not installed.

## The index

- **Two copies.** The system image carries a signed index and an icon pack (`/system/etc/nowhere/`), so the first search
  works without a network. A newer index goes to `/data/nowhere/index.json`. The icon pack changes only with the image.
- **One entry per app**, in the format of the curated catalog: label, short description, category, version, size,
  address and SHA-256 of the APK, the SHA-256 of its signing certificate, the lowest Android version it needs, its
  processor types and F-Droid's anti-feature flags.
- **Which version.** The highest version code wins. Among files with the same code, one without native code wins, then
  an arm64 one. A gap: some apps have one file per processor type, each with its own version code. The entry then names
  the file with the highest code. When that is not the arm64 file, nApps calls the app not built for this phone,
  although F-Droid has a file that is.
- **Vendor repositories** (decided 2026-12-01): repositories that the maker of an app runs, each added by its own
  decision when somebody asks for one of its apps, and never an aggregator. `fdroid-vendor-repos.txt` lists them; today
  it has one, Bitwarden's. Each is checked against its own pinned certificate. One that fails, or whose index is over 90
  days old, is left out, and the rest goes on. When F-Droid's main repository has the same app, that entry stays.
- **The curated list** is a second, small catalog: 11 apps in `core/vendor-common/etc/catalog.json`, signed with its own
  key. When an app is in both, the curated entry wins.
- **Numbers.** The first index (2026-07-31) had 4,112 apps in 2.7 MB, and the first icon pack 3,703 icons in 9.9 MB. The
  index published on 2026-12-14 had 5,146 apps.

The daemon parses the index once and keeps it in memory, so a search is a scan in memory. It loads the index again when
one of the files behind it changes.

## Trust

Each step checks the one before it:

1. **F-Droid.** `trim-fdroid-index.py` checks the signature of F-Droid's `entry.jar`, and that its certificate is the
   one pinned in the script. The certificate is self-signed, so the pin carries the trust, not a certificate authority.
   `entry.jar` names the SHA-256 of the full index; a file with another one is refused. `curate-catalog.py`, which makes
   the curated list, has the same check since 2026-10-20 (`NWP-20261030-06`). The entries in the list are older than
   that: they were read over HTTPS, without the check.
2. **The trim.** It drops an app whose entry names no signing certificate, is not exactly one APK file, or has an
   address outside its own repository.
3. **Our signature.** The trimmed index is signed with the index key (`indexPubKey`). The daemon checks the signature
   each time it loads the file. The icon pack is signed too; the phone trusts it as part of the verified system image
   and does not check that signature.
4. **The app.** The daemon compares the SHA-256 of the downloaded APK with the entry. Then the chooser compares the
   APK's signing certificate with the entry, before the installation starts. An entry without a certificate is refused
   before the download (decided 2026-10-20, `NWP-20261030-04`).

**What this promises:** the app is the file that the index names, from the signer that it names. It does not promise
that the app is safe. An installed app runs in the session, beside the user's restored data, with the permissions the
user gives it. So nApps marks every app outside the curated list "Not curated by nowhere".

**Why the index has its own key.** A scheduled job signs the index, so its key is online. The key of the curated catalog
is kept offline. A leak of the index key therefore cannot change the curated catalog.

**What a leaked index key could do.** The certificate in step 4 comes from the index itself. Whoever has the key, and
can also put a file where the phones ask for it, could list any file under any name. That could not change a curated
app, and it could not replace an app that is installed: Android takes an update only from the same signer.

**For how long.** A baked index key rotates only with an OS update, and the refreshed index is kept on `/data` across
power-off. So a poisoned index signed with a leaked key stays in use until a newer good index, a rollover or revocation
object signed by the release key (next section), or an OS update with a newer baked index replaces it.

### The rollover and revocation object

Decided 2026-11-02 and built (`NWP-20261124-25`, `NWP-20261126-14`, `NWP-20261129-18`). One small object, signed by the
release key, moves phones to a new index key or revokes old ones, without an OS update. A phone fetches it
(`ref/ota/index-key`) after each completed update check.

- **Format.** The line `nowhere-index-key 1`, a line with the signature in base64url, then a JSON body of at most 4 KiB:
  `{schema: 1, seq, issued, key?, revoked?: [...]}`, with at most 16 revoked keys. A key is written in standard base64;
  the new key must not be among the revoked ones. The signature covers `nowhere-index-key-v1\0` and the body, so a
  release manifest or a build warning cannot pass as this object. The phone checks it before it parses the body.
- **Replay.** `seq` must be above that of the last object the phone accepted. `issued` must be at most one day ahead of
  the phone's clock.
- **No expiry.** An expiry would put every phone back on the leaked key.
- **Effect.** A new key checks the refreshed index from then on, and a copy signed with the old key is ignored. If the
  baked key is revoked and no new key is named, the phone accepts no refreshed index. The index in the system image
  keeps the baked key and goes on working.
- **Damage.** The phone keeps the object and its `seq` in `/data/nowhere/index-key` and `index-key-seq`. A damaged `seq`
  is rebuilt from the object. If both are damaged, the phone refuses every object and uses the index of the image
  (decided 2026-11-04, `NWP-20261210-18`).

## Refresh and rollback

nApps asks the chooser for a refresh once each time it opens (`NWP-20261103-14`). On a metered network the chooser
passes this on only when the profile's "Download over mobile data" switch is on. A network whose type it cannot read
counts as metered. Nothing waits for the result, and nothing is shown.

The daemon asks its gateway for `/fdroid/index.json` (or the address in `INDEX_URL`, when one is set) and names the date
of the refreshed copy it uses, if it has one. If nothing changed, the answer is "not modified" and nothing more is
fetched. Otherwise it fetches the index, at most 32 MiB, and its signature, and checks them before it writes them. A
phone that has neither address keeps the index of its image.

The refreshed copy on `/data` is kept across power-off, by design: it is the same public file on every phone. It is
checked with the selected index key each time it is loaded, and ignored when it is older than the baked index. It is
also the rollback floor: a fetched index must be newer than the one in use, at most 45 days old, and at most one day
ahead of the phone's clock.

What is left: whoever controls the download channel can feed a phone an old signed index, if it is newer than the one in
use and at most 45 days old, or can keep every newer one away. Without a newer one the phone goes on with the index it
has, however old that is. A factory reset puts the floor back to the baked index.

A phone takes an index only when its time stamp is newer, so the stamp has to move when the content does. F-Droid's own
stamp does not move when only a vendor repository changed. The trim therefore compares its result with its last one
(`--prev`), and stamps a changed list with the publish time when F-Droid's stamp is not newer (`NWP-20261214-07`).

On 2026-12-14 a Pixel 10 showed an index of 2026-12-13, a day newer than the newest release (build 2026121201), so a
refresh had reached it.

## Store screen (nApps, with the chooser's StoreService behind it)

nApps is a package of its own. It cannot install an app or talk to the daemon; it asks the chooser's `StoreService`,
which is behind a signature permission.

- **Two lists.** A switch shows "Curated" or "All of F-Droid". From two letters on, each change of the text searches the
  full index and the curated list together. An answer that a newer letter has overtaken is dropped.
- **Order.** The exact name or package name comes first, then names that begin with the text, names with a word that
  begins with it, names or descriptions that contain it, and package names or categories that contain it. The daemon
  returns at most 50. nApps then drops a result whose name, package and category do not contain the text, so a match in
  the description alone does not show.
- **Status line** of a search. `Showing the top 50 matches. Refine your search to see more.` and `Catalog from <date>`,
  the date of the index.
- **On a row.** Size, source, "Not curated by nowhere", up to four anti-features, and "Needs a newer Android" or "Not
  built for this phone". With one of the last two, Get reads "Not compatible with this device" and does nothing. A tap
  on the row opens the app's page.
- **The button.** Get; Download, for an On-demand app of this profile that is not on the phone yet (it takes the
  profile's own copy); Update, when the listed version is newer and has the same signer; Added.
- **Get** checks the storage plan, downloads the APK, verifies it and installs it. A notification shows the progress. An
  app from nApps starts as Auto, unless the profile's Configuration screen says otherwise.
- **Updates.** There is no list of available updates. An On-demand app takes a newer listed version from the same signer
  at its next tap (`NWP-20261112-06`), which has not had its phone check.

[`managed-updates.md`](managed-updates.md) describes the version pins, and
[`app-persistence-ondemand.md`](app-persistence-ondemand.md) how a kept app comes back.

Seen on a Pixel 7a: an app that only the index has was installed from nApps (build 2026082005, 2026-08-20). A broad
search showed the top-50 line and the date, and an app with an x86_64 file was marked as not built for this phone (build
2026101402, 2026-10-15).

## Build

- `publish-fdroid-index.sh` makes the set. It runs the trim and the icon pack, signs both with the index key, writes
  `fdroid-index.lock` (the SHA-256 of the four files and the public key), and uploads the set when it has a target. It
  refuses a key that is not the one built into the agent.
- On Endospore, `stage-vendor.sh` puts the four files into the image. It stops the build when a file does not match the
  lock or the lock names another key (`NWP-20261029-15`). When one of the four is missing it takes none of them: the
  image then has no full search until its first refresh, and no icons for it.
- On Diaspore, `diaspore.mk` copies the four files when they are in its tree, but no step of the build puts them there.
- No lock is in the repository, so the source does not pin which index an image carries.
- The gateway serves the index as a public static file. The phone trusts the signature, not the server.

## When something fails

| What happens | What the phone does |
|---|---|
| no network, or a refresh that fails a check | keeps the index it has; the date in the status line shows its age |
| the image has no index and none was fetched | finds only the curated list |
| the listed file is gone (F-Droid drops old versions) | `ERR-FETCH`; a newer index names the newer file |
| the download gets no data for 30 seconds, or takes over 7 minutes in all | ends it, `ERR-FETCH` |
| the file has another SHA-256 | refuses it, `ERR-UNVERIFIED` |
| the APK has another signer | refuses it, `ERR-INSTALL` |
| the entry names no signer, or the app would go over the storage plan | refuses it before the download, in words |
| the user signs out during the download | stops it; nothing is installed |

## Decisions

**2026-07-31:**

1. **Curation = everything, with badges.** Ship **all** ~4000 F-Droid apps. Carry F-Droid's anti-feature flags (Tracking
   / NonFreeNet / UpstreamNonFree / Ads / KnownVuln / …) in the trimmed entry and surface them in the UI, plus a **"not
   curated by Nowhere"** badge on every index (non-featured) app. No allow-list gate — the badge + the existing
   `showSideloadWarning` route inform the user; they choose. True to "install any F-Droid app." *(As built, 2026-12-30:
   the sideload warning is for apps from no known store and does not show for an app from nApps.)*
2. **Icons = baked icon pack.** Bundle app icons **inside the signed `/system` artifact** so browsing reveals
   **nothing** to f-droid.org — the privacy win. A brand-new app surfaced only by a `/data` refresh has **no baked
   icon** → fall back to a generic placeholder (NOT a live fetch — that would reintroduce the leak). *(As built,
   2026-12-30: this holds for the index. The curated list's icons still come from f-droid.org, and the placeholder is an
   empty space.)*

**2026-10-20:** the refresh follows the profile's "Download over mobile data" switch and asks conditionally. There is no
separate Wi-Fi-only setting and no one-time notice. The trim refuses an app that is more than one APK file; a check of
the live index that day found 4,766 apps and none of that kind (`NWP-20261102-14`).

## Open work

These are rows of `docs/backlog.md`:

- *"Index-key rotation (a baked key rotates only via OTA)"*: the publisher accepts only the baked key, so an index
  signed with a new key cannot be published yet, and no phone has been moved to a new key.
- *"Nothing in the store's index refresh considers metered data ..."*: the phone check of the refresh on a metered
  network and of "not modified".
- *"Durable anti-rollback high-water mark for signed objects"*: a floor that survives a factory reset.
- *"F-Droid publish pipeline unset"*: among others, confirming the pinned F-Droid certificate once more.
- *"~407 F-Droid index entries ship no icon → permanent placeholder in store search"*
- *"nApps finds only F-Droid's main repository ..."*: Bitwarden installed from nApps on a phone.
- *"P1: apps sealed in our store have NO update path ..."*: the phone check of the update at the tap.
