# Nowhere — earlier versions of a profile, and the way back to one (#58)

Every save replaces the profile's current state in the store. The phone keeps a short list of earlier versions beside
it, and it can go back to one of them: from the Profile app, or at sign-in when the latest save does not load.

## Why

The phone already refuses to destroy a good save by itself:

- a restore that did not finish is never saved over the profile (#72);
- a failed or replaced session is removed, and a profile has one live user on the phone at a time (#73);
- a sign-out whose save failed keeps the session signed in (#86).

A save can still go bad in the store: a write that stopped half way, or a damaged object. In #207 one damaged chunk
ended every sign-in of a profile at the same place (`cipher: message authentication failed`). The current state of a
profile is one pointer that every save overwrites, so there was nothing to go back to.

## What is kept

The current state is a small signed header, the vault, reached through `ref/<profileRef>`. It names one manifest, and
the manifest lists the encrypted chunks of the saved data. The header also carries the list, `History`. Each entry
holds a version number, that version's manifest, the time of the save, and whether the save was made by hand
(`headSnap` in `core/agent/main.go`). The signature covers the list. What the header shows to someone who holds a copy
of it is in [recovery.md](recovery.md).

When a save writes a new manifest, the version it replaces goes to the front of the list (`pushSnapshot`), and the
list is pruned (`pruneSnapshots`). A save that changed nothing adds no entry. The list survives a passphrase change
and a recovery.

There are two kinds of versions, each with room of its own:

| Kind | Which saves | Kept | Shown as |
|---|---|---|---|
| Made by hand | "Back up now", and a sign-out that took over a running "Back up now" | the newest 4 (`NOWHERE_SNAP_MANUAL`) | "Backup · Dec 3, 4:59 PM" |
| Automatic | every other save: the timed save during a session, and a sign-out | up to 7 (`NOWHERE_SNAP_AUTO`), in three tiers | "Auto-save · Dec 3, 8:06 PM" |

By this rule an automatic save never pushes out one that was made by hand. The automatic tiers are:

- **Recent:** the newest 1 (`NOWHERE_SNAP_AUTO_RECENT`).
- **Hourly:** the oldest 1 (`NOWHERE_SNAP_AUTO_HOURLY`) inside the last 6 hours (`NOWHERE_SNAP_AUTO_HOURS`).
- **Daily:** of the versions older than that, the oldest one of each day (UTC) inside the last 5 days
  (`NOWHERE_SNAP_AUTO_DAYS`). It has the places that the other two leave of the 7, so 5.

Each tier has its own places, and an empty tier lends none to another. A version older than 5 days leaves every tier.
A version with no save time, which is the one that a profile's first save replaces, has no known age: only the recent
tier keeps it. The agent reads these numbers from its environment; no image sets them, so a phone uses the defaults
above.

**Why two kinds.** Apps write in the background: caches, settings files, databases. So nearly every timed save finds a
small change, even when nobody touches the phone. A plain "keep the last few versions" was tried on a phone on
2026-07-02. The list covered only minutes, and a version could be gone before the user had confirmed it.

**Why the hourly tier keeps its oldest version.** The list is pruned at every save, starting from what the save before
left. A tier that kept its newest version would replace it at every save, so nothing in it would ever grow old enough
to become a daily version. `core/agent/snapshot_tiers_test.go` feeds the rule 30 days of saves two minutes apart and
checks that five daily versions are there.

## What it costs

Chunks are named by their content, so an earlier version shares every unchanged chunk with the current one. Keeping it
costs its manifest and the chunks that have changed since, not a second copy of the profile.

The managed store keeps an object while it is leased. The phone therefore leases the manifest and the chunks of every
version in the list together with the current ones (`profileFootprint` and `scopeFootprintSink` in
`core/agent/billing.go`). They count toward the plan. Profile → Data → What's using space shows them as "Earlier
versions".

On a store of your own there are no leases, and the phone never deletes an object. What a version alone used stays in
the bucket after the version has left the list.

## Going back from a session

**Profile → Data → Restore a snapshot** lists the versions, newest first. A throwaway and an offline sign-in have no
list. A tap on a version asks "Restore this version?"; the green button keeps the current data. On "Restore"
(`ROLLBACK <version>`, `rollbackHeadStore`):

1. The phone writes a new current state that names the manifest of the chosen version.
2. The session ends **without saving**. A save would put the present data back over the version just chosen. What
   changed since the last save is lost.
3. The next sign-in loads the chosen version.

Nothing changes while a save is running or the session is already ending ("This phone is busy right now ..."), or when
the version has left the list since it was drawn ("That version is no longer available — pick another."). When the
step fails, the session carries on.

## Going back at sign-in

When a sign-in has begun to load the profile and the restore then fails, the sign-in screen says "Couldn't load your
data" and offers three ways: try again, **Restore last good version**, or not now. The second one goes back to the
newest version in the list (`ROLLBACK-GATE`) and signs in again. The request cannot carry the answer of a security key,
so on a profile that opens only with one the step can fail ("Couldn't restore ..."). Nothing changes then.

It is a step back to older data, so nothing else leads to that offer (`SigninFailure.of`). A store that cannot be
reached, a time-out, a phone that is still busy and a fault on the phone each have a message of their own. A wrong
passphrase and an unknown profile never get as far as loading, so they still look the same as each other.

## Going back is a new save, not a rewind

The version number goes up by one, and the new state names the older manifest. So the checks that guard the saved
state still hold: the restore receipts (#72), and the rollback check, which refuses an older header. The rollback check
is built but off: it runs only with `NOWHERE_ROLLBACK_ANCHOR=1`, which nothing on a phone sets. The state that was
current goes into the list like any other, so the step can itself be undone while that entry is kept. The restored
version keeps its kind.

Before it goes back, the phone opens the header and checks its signature, and it refuses a header that does not open or
does not verify. The list is checked the same way, except that a header which the phone cannot open, or one from before
headers were signed, is still listed. A list that does not verify, or a store that does not answer, is reported as an
error, not as an empty list.

The agent does the same from a shell, for a profile that opens with its passphrase alone:

```
nowhere_agent snapshots     <store> <name> <passphrase>
nowhere_agent rollback-head <store> <name> <passphrase> [version]      # no version: the newest one
```

## Deleting a version

Each row has its own Delete. It removes that one version, never the current state, and there is no "delete all". The
session carries on. The version leaves the list at once, and the next storage count leaves it out.

On the managed store, the objects that only this version used are released too. For each of them the phone sends a
proof that only the profile's own key can make, and the store collects the object at its next run. An object that was
first stored before these proofs existed, or whose release did not get through, stays until its lease and the store's
grace time after it are over. The versions that drop out of the list at a save are released the same way
(`core/agent/snapshot_delete.go`, `core/agent/seal_prune_release.go`).

## What it does not cover

- **Only the apps' own data goes back**, `/data/user/<n>`, which is the main part of a profile. The other parts have
  pointers of their own and stay at their latest save, among them app data in Android's device-protected storage
  (`#de`), files and photos (`#media`), the installed apps (`#apps`), system settings (`#sys`) and Keystore keys
  (`#keys`). So a deleted photo does not come back this way. A passphrase change, a recovery or a tie to the phone
  gives such a part a header with a list of its own, but no screen goes back to a version in it. Open:
  `docs/backlog.md`, the row *"Scope heads (`#apps`, `#de`, `#media`, `#sys`, `#keys`) keep NO rollback history, so a
  destructive scope seal is final from the device"*.
- **Versions share chunks.** One damaged chunk breaks every version that names it.

## Seen on a phone

On a Pixel 7a (`lynx`) with development builds:

- **2026-10-23, build 2026102201:** a restore from a session moved the current state, and the session ended without a
  save. The same request during a running save was refused as busy. A "Back up now" stood in the list as "Backup · ...",
  above the automatic ones.
- **2026-11-11, build 2026111001:** at sign-in, on a profile tied to the phone, after its restore had been stopped on
  purpose, "Restore last good version" went back and the sign-in went on with the data. Deleting one automatic version
  released the two objects that only it used.
- **2026-12-04, build 2026120203:** the list held one recent, one hourly and one daily automatic version, and all four
  made by hand.

Two things are open: `docs/backlog.md`, the row *"Restore a snapshot" keeps only the last few hours of automatic saves,
not the days its own design names ...*. Daily versions that reach back five days have not been seen on a phone. And in
the run of 2026-10-23 a version made by hand left the list within the hour while an older automatic one stayed, which
is not explained. It did not happen in the run of 2026-12-04.

## Decisions

- **2026-07-02:** two kinds of versions, "5 pinned manual + ~5 time-spaced automatic" *(superseded: 4 made by hand
  since the same day, and 7 automatic since 2026-11-02)*. Both ways back are built together, the list in the Profile app
  and the offer at sign-in. The kept versions count toward the plan: keeping them is not free. The feature looks
  forward only: a version from before it cannot be brought back.
- **2026-10-19 and 2026-10-20:** a user can delete one version, and its data leaves the store at the next collection,
  not at the end of its lease. The phone proves its right to that with a secret for each object.
- **2026-10-20, not built:** every other part of a profile gets a history and a way back on the phone. Files and apps
  keep automatic versions only, so that a deleted photo or an app switched off is not held by a "Back up now". That
  last rule is built, and holds wherever such a part has a list today.
- **2026-11-02:** 1 recent, 1 hourly and 5 daily automatic versions, with places of their own and at most 7 in all. The
  rule before it filled its places with recent and hourly versions and never kept a daily one.
