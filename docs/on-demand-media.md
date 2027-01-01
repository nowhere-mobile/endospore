# On-demand media (#84): decouple store quota from device capacity

<!-- backlog: Stop the media split in the CE vault and `#de`; keep it for `#media` -->

A profile's large media files stay in the encrypted store at sign-in. The phone lists each one with its real name,
size and date, and fetches its bytes when an app reads it. The daemon `mediad` (`nowhere_agent mediad`, started by
`nowhere_mediad.sh`) does this with FUSE overlays. The choice a person makes per app (Essential, Auto, On-demand) is
described in [`129-media-tiers.md`](129-media-tiers.md).

## Goals

1. **Fast login.** A sign-in waits for what a session needs to start, not for bulk media.
2. **Decouple store quota from device capacity.** A 250 GB store profile must be usable on a 64 GB phone; the device
   holds a *cache* of media, not the whole thing.

Restoring the large files late, with no overlay, would meet the first goal and not the second. The second goal holds
for shared storage only: app-private data is not served this way, so it must fit on the phone.

The measurement behind the first goal, July 2026: a profile of about 2.5 GB, 891 MB of it offline maps, took about
10 minutes to sign in. Each chunk cost a round trip to the gateway and one to the store. With round trips of
187–609 ms that gave about 4 MB/s on a 260 Mbps link. The agent now asks for read permissions in batches of up to 512
chunks. In August 2026 four sign-ins of one profile restored 1.8 GB in 83–88 s, about 21 MB/s (`NWP-20260828-16`).

## What is deferred

The save decides, file by file (`classifyTier` in `core/agent/media_tier.go`). It defers a file when the scope
defers, no rule forbids it, and the file is in a media folder and at least as large as that folder's floor. The files
of an app set to Essential are not deferred, up to the profile's own size limit for them. Any other large file stays
in the sign-in set: a wrong guess may make a sign-in slower, never break it.

| Folder | Floor |
|---|---|
| any `files/` folder, such as `Android/data/<pkg>/files/` | 8 MiB |
| `Download/`, `DCIM/`, `Movies/`, `Music/` and `Pictures/` at any depth, and `Android/media/` | 1 MiB |

`files/` is tested first, because an app keeps small state files there beside its downloads. In the other folders a
file of a few MB is a photo. A browser import into a new profile defers every file of 1 MiB or more, in any folder;
a browser upload into an existing profile defers every file. The save keeps such a file deferred while it is not on
the phone. Once it is, the table decides; outside its folders the save defers the file again only from 8 MiB up
(`redeferTier`).

**Never deferred by the save**, whatever the size (`mediaDeferForbidden`; the browser applies no such list):

- databases, settings and keys: `databases/`, `shared_prefs/` and `no_backup/` folders, and `.db`, `.db-wal`,
  `.db-shm`, `.keystore`, `.jks`, `.p12` and `.pem` files;
- code: `.so` files, package files (`.apk`, `.apks`, `.xapk`, `.apkm`) in an app's private storage, and `il2cpp/`
  folders, which hold a game engine's start-up data;
- `logs/` folders, and the folder where an On-demand app's data is parked.

The list holds files that break as a stub even when the fetch works, with `il2cpp/` as the one recorded exception
(decided 2026-10-20). An app that loads a library through the overlay crashes at every start, and the worker may read
an overlay but not write through it.

### Only shared storage defers

The split runs on `#media` only (decided 2026-09-23, `NWP-20260923-02`; `scopeDefersMedia`). App-private data, in the
vault and in `#de`, is not deferred, because a private file can be a library, a log or a write-ahead log that its app
needs at once. All but one of the harms recorded by then came from such files in the vault. The accepted cost: this
data must fit on the phone, and each GB of it that a sign-in restores adds about 45–50 s (an estimate from the
August 2026 rate, not a measurement).

An older save, a restored snapshot, a copied profile or a phone on an older build can still put deferred entries into
a vault or `#de` head. Every sign-in deals with them (`core/agent/media_heal.go`):

- `#de`: fetched inside the sign-in, because `mediad` does not serve that scope.
- The vault, for an app the profile keeps: fetched inside the sign-in.
- The vault, for any other app: served on demand, and written to the phone in the background once the session is open
  (`core/agent/media_heal_late.go`, `NWP-20261202-17`; not yet checked on a phone).

The fetches inside a sign-in share one 40-minute deadline and leave 1 GiB free. A file that cannot be fetched stays
deferred and is never dropped. On a Pixel 7a (build 2026100505, 2026-10-05) a sign-in fetched the vault's deferred
files, and the next save deferred nothing in the vault while `#media` and `#apps` still deferred. After a snapshot
was restored on the same phone (test build 2026100506, 2026-10-05), the next sign-in fetched 17 files, 703 MB, in
42 s. What is left is in the `docs/backlog.md` row *"Stop the media split in the CE vault and `#de`; keep it for
`#media`"*.

The `#apps` scope uses the same manifest record for the packages of On-demand and Auto apps. They come from an
explicit list (`NOWHERE_DEFER_LIST`), not from the rules above; see
[`app-persistence-ondemand.md`](app-persistence-ondemand.md).

## The record in the manifest

A scope's manifest (`chunkManifest` in `core/agent/main.go`) holds the chunks of the sign-in set and, apart from
them, `Deferred`: a map from path to the file's chunks, their sealed and plain sizes, its size, mode, modification
time and tier. A sign-in restores only the first part. A manifest without `Deferred` is restored whole.

Small files in `DCIM`, `Pictures`, `Movies`, `Music`, `Download` and `Android/media` are part of the sign-in set, but
they land in the background once the session is open ([`129-media-tiers.md`](129-media-tiers.md)). That split does not
touch `Deferred`.

## How a deferred file is served

`mediad` reads the heads of the vault and of `#media`. For each folder with deferred files it binds the real folder
to a hidden path and mounts an overlay over the real one (`serveMediaScope`). One overlay serves a folder and
everything below it. All of one app's media under `Android/media/<pkg>` is one mount, so that the app can move a file
from one of its folders to another. An app's view of `/data` follows the global mount namespace, so the overlay
appears in it.

| An app | What happens |
|---|---|
| lists the folder, reads size or date | the manifest answers; nothing is fetched |
| reads | only the chunks that cover the read are fetched, about 1 MiB each. From the second chunk on, the rest of the file follows in the background |
| reads while the store cannot be reached | the read fails with an I/O error when the fetch times out |
| reads a chunk that is damaged in the store | an I/O error, at once for the rest of the session; the background fetch skips the chunk |
| deletes | the file is gone at once, and a tombstone makes the next save drop it. If the tombstone cannot be written, the delete fails |
| creates, renames or writes over it | the stored file gives way only after the new file is on the phone. An append, a read-write open or a change of size or mode fetches the old bytes first; a cut to zero does not |
| changes its owner or time | nothing is fetched and nothing is kept |
| renames or moves the file itself inside the overlay | the rename fails with "not found", because the real folder does not hold the file yet; nothing is lost |

A file saved without the plain sizes of its chunks is fetched whole when it is opened (`rangeable`). That was the
first design for every file. It made a map app, which opens every map at start, fetch about 2.9 GB again in each
session (measured 2026-07-03).

While a whole file is being fetched, the phone shows a "Loading" notification (`GET-MEDIA-STATUS`).

### Labels, owners and the kernel

- The overlay keeps the platform's `fuse` label, the one `/storage` has, which apps may read and write. The first
  design put one fixed label on the mount. Apps could read through it, but Android's MLS rule refused every new file
  (`NWP-20260901-01`). On a Pixel 7a (build 2026090103, 2026-09-01) a browser download into a folder with deferred
  files completed and survived a save.
- A new file gets the owner of the tree around it and the mode the app asked for (`fixNew`).
- On Endospore `mediad` has its own SELinux domain, `endospore_mediad`, the only Nowhere domain with
  `CAP_SYS_ADMIN`. On Diaspore it runs as `su:s0`.
- FUSE passthrough is off. With it, a 6.18 kernel refused every new file in an overlaid folder
  (`NWP-20261113-44`).
- Android's kernel sends `FUSE_CANONICAL_PATH` (opcode 2016), which stock go-fuse never answers, so a read hangs. The
  vendored copy answers `-ENOSYS`. `core/agent/third_party/go-fuse/fuse/nowhere_patch_test.go` pins the patch; a
  go-fuse update must keep that test passing.
- The overlay is not the slow part: a plain loopback mount read at 345 MB/s (measured 2026-07-02, Fairphone 3).

## The cache

Fetched bytes are in the signed-in user's private storage and go with the session at sign-out. The vault's cache is
`.nowhere-media`, the one of shared storage is `.nowhere-media-ext`, both in the chooser's files folder.

| Entry | What it is |
|---|---|
| a name of 64 hex digits | a whole fetched file; the name is a hash of its chunk list |
| `.part` with `.have` | a file fetched in part, and which of its chunks are there |
| `.fetch-*` | a whole-file fetch in progress |
| `.deleted` | the tombstones |
| `.under/` | the hidden binds: the user's real files, not cache |

- **Eviction** (`evictCache`) runs when a whole file has landed, at most once in 15 seconds. It deletes whole fetched
  files, oldest first, while `/data` has less than 2 GiB free (`NOWHERE_MEDIA_CACHE_MIN_FREE`, 0 turns this off) or
  the cache is over an optional cap (`NOWHERE_MEDIA_CACHE_MAX`, none by default). It does not touch the file that just
  landed or a file fetched in part. There is no fixed cap, because one of 2 GiB threw away maps on phones with room to
  spare. An app that has an evicted file open can read on; the next open fetches it again.
- **Clear** on the "Streamed maps and photos" row (Profile > Data > What's using space) deletes the whole fetched
  files of both caches, and the screen measures again. It keeps everything else in the table: without the tombstones,
  every file deleted in this session would come back at the next sign-in. "Free on this phone" on a folder's row does
  the same for that folder. Neither deletes anything from the store.
- **The row counts** both caches without `.under/` (`storage_breakdown.go`). The real files under `.under/` count on
  their app's row or with the user's own files. A `.part` counts by the blocks it uses, because it is created sparse
  at the file's full size.

## Saving

A save must read "not on the phone" as "still in the store", never as "deleted" (`pushProfile`, `walkChunks`).

- A file that still defers and is on the phone unchanged keeps its record. Nothing is read or uploaded.
- A deferred file that the walk does not find is carried into the new manifest with its chunks. It is dropped only
  when it is known to be deleted (a tombstone), when the person switched its app off, or when its path does not roam
  (an app's cache, a staging folder).
- A file that an app wrote is a real file. It is saved like any other, and the rules above decide again.
- A periodic save runs with the overlays mounted. It reads an overlaid folder through its hidden bind, which `mediad`
  names in `media-unders`, so it never fetches a deferred file. If a bind is missing, the folder is skipped and its
  records are carried. If the mount table cannot be read, the save fails.

`NOWHERE_ONDEMAND_MEDIA=0` turns the split off, and for `#media` it turns the carry off with it: a save then drops
every deferred file that is not on the phone. Do not set it for a profile that has deferred files.

## Lifecycle

- **Start.** `mediad` starts after the last step of a sign-in and after a cold lock is resumed. A periodic save
  starts it again if it has stopped. It does not start for a session without a stored profile, or while a sign-out, a
  switch of profile or a cold lock runs, and it serves nothing for a profile tied to another phone.
- **The Gallery.** When the overlays are up, and when files land in the background, the session runs a media scan, so
  that the Gallery lists files that are still in the store. The scan opens each file and so fetches part of it. A
  switch on the Offline media screen, off by default, makes this scan wait for an unmetered network.
- **Sign-out.** The apps are stopped, then `mediad`. The worker unmounts every overlay and checks the mount table
  before the last save reads the real folders. If an overlay stays mounted, the sign-out is refused and the session
  is kept.
- **Cold lock.** The overlays are unmounted before the user is stopped, so that the storage key can be evicted.
- **Never** abort everything under `/sys/fs/fuse/connections`: Android's own shared storage is one of those
  connections.

## Open work

These are rows of `docs/backlog.md`:

- *"Stop the media split in the CE vault and `#de`; keep it for `#media`"*
- *"Download after a roam: deleted files come back as stubs, and the Files app renders EVERY entry twice"*: a file
  that is deleted while its real bytes are on the phone leaves no tombstone and can come back at the next sign-in.
- *"After a slow-network spell the session's offline-media prefetch never recovers: every attempt times out on its
  cap request until the session ends"*
- *"`mediaKeepEagerDirs` is one hardcoded `/il2cpp/`"*: whether other game engines need an entry on the never-defer
  list.
