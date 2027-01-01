# #129 — 3-Tier Offline Media

Split roamed bulk media into three per-app tiers so login stays fast, valuable media arrives on its own in
the background, and the rest streams on demand. Builds on #84 (on-demand media / mediad) and #108 (pin +
budget). Supersedes #128 (the icon-ring nicety, now folded in as P6). Relates to #126/#127.

## The three tiers

| Tier | When fetched | Blocks login? | Mechanism |
|---|---|---|---|
| **1 Essential** | at sign-in, inside the CDC restore tar; media files land right after the session opens (below) | **yes**, except those media files | `untarFrom`; for the media files, a background pass in mediad |
| **2 Prefetch** ("Auto" on the screen) | post-login, **async**, on **Wi-Fi**, or on any network when the profile allows mobile data | no | `materializePins` generalized, own budget; stays Tier-2 across saves |
| **3 On-demand** | when an app first opens the file | no | mediad FUSE (`fetchFile`/`ensureRange`) |

Only shared storage (`#media`) is split into tiers. App-private data (the vault) and `#de` defer nothing (decided
2026-09-23). Essential files in the media folders (DCIM, Pictures, Movies, Music, Download, `Android/media`) land in
the background right after the session opens, except `.nomedia` and files on the never-defer lists. On images built
for the beta release ring the same holds for the rest of shared storage.

**Key framing:** Tier-2 is not a new subsystem — it's the existing #108 pin-materialize (`materializePins`)
generalized into one of three fetch policies. `classifyDeferred` stays the single gate for "is this bulk
media at all"; `classifyTier` layers the tier on top, so a login/state-critical file can *never* be demoted
out of the login restore.

## Classification model (`classifyTier`, `core/agent/media_tier.go`)

Per file, highest priority first:

1. `!classifyDeferred(rel,size)` → **essential** (small / non-media / deny-listed — never demoted).
2. `#108` pin on the app → **essential** (a pin is a force-into-login override; #108/#125 unchanged).
3. per-profile override for the app → that tier.
4. the profile's own default for offline media (`media.default` in `nowhere-config`, set in Settings >
   Configuration > Offline media) → that tier.
5. curated default → built-in `curatedTiers` table (maps → prefetch; everything else → on-demand).

The app unit is `pinnedApp(rel)`, same as #108: the package name below `Android/data/`, `Android/media/` or
`Android/obb/` (e.g. `app.organicmaps`), otherwise the first path segment (e.g. `DCIM`).

## Config (all **roams per-profile** — Chester's decision)

Tier prefs travel with the profile like #108 pins, not as device policy. All live next to the #108 files
under `com.nowhere.chooser/files/` so they ride the seal and restore at login:

| File | Meaning |
|---|---|
| `nowhere-media-tiers` | per-app overrides, one `app.segment tier` per line (`tier` = `essential`\|`prefetch`\|`ondemand`); `#` comments + malformed lines ignored |
| `nowhere-config`, key `media.default` | the profile's default tier for every app without an override (same three values); absent → the curated defaults |
| `nowhere-tier2-budget` | Tier-2 async-prefetch byte budget; absent → `defaultTier2Budget` (2 GiB); explicit `0` → unlimited |
| `nowhere-prefetch-metered` | `1` = allow Tier-2 prefetch on **mobile data**; absent/`0` = **Wi-Fi-only (default)**. A metered Wi-Fi hotspot counts as Wi-Fi. Read by the user-0 gate via the `GET-PREFETCH-METERED` daemon verb (per-profile → can't read cross-user directly). |
| `nowhere-media-budget` *(existing #108)* | Tier-1 essential/pin budget — **unchanged**; governs Tier-1 alone |

Tier-1 and Tier-2 budgets are **independent caps, not a shared pool**. There is no device `NOWHERE_TIER1_BUDGET`
(decided: keep the #108 per-profile budget only).

**Curated defaults** (Chester's decision — feature "on" for known heavy apps out of the box): a built-in
table in `media_tier.go` (`curatedTiers`) is the curation point. Ships with `app.organicmaps → prefetch`;
extend as needed. When the profile has set its own default (`media.default`), that default applies to every app
without an override and the table is not used. Otherwise an app in neither the overrides nor the table → on-demand.

## Manifest (`deferredFile.Tier`, `core/agent/main.go`)

One new field, `Tier int json:"tr,omitempty"`. `0`/absent = on-demand (Tier-3), `2` = prefetch (Tier-2).
Essential files are not deferred (they ride the tar), so they never appear here. Because on-demand is the
zero value and the field is `omitempty`, **every pre-#129 sealed manifest stays byte-identical and
signature-valid** and reads as on-demand.

## Tier-2 prefetch engine (mediad + chooser gate)

- **Runs in mediad** (the Go daemon), not a new scheduler. The shared `materialize` is a filtered, sorted,
  budget-capped background fetch: it writes real bytes to `.under`, tombstones the stub, and publishes #90
  progress. mediad runs it for pins (eager) and for Tier-2 (gated, with its own budget, the file
  `nowhere-tier2-budget`). Both use the same no-teardown-seal / tombstone / write-back-safety machinery.
- **The gate lives in the chooser** (the network is known to the app layer, not the daemon): the
  `nowhere-backup-watcher` thread evaluates the network only: on Wi-Fi, or on any network with internet when the
  profile's "Download over mobile data" switch is on. Charging, idle and screen state do not count (decided
  2026-07-15). On a change it sends `PREFETCH-ARM` or `PREFETCH-DISARM`. mediad checks a `prefetch.armed` tmpfs
  flag between files and parks on disarm. It stops only at a file boundary, and a file is renamed into place only
  when it is whole, so a Wi-Fi drop never leaves a half-written file.
- **Cache safety:** writes go through the same `.under` + materialize-then-tombstone path as `materializePins`;
  `kickMediad` already refuses to start during `sealInFlight`/reap/switch. A downloaded Tier-2 file is seen by the
  next save as a real `.under` file, is classified again and stays Tier-2; it is not promoted to essential, so it
  does not join the sign-in restore. A Tier-2 file whose prefetch never completes stays a valid deferred stub →
  mediad serves it on-demand (graceful degradation to Tier-3).

## Progress (Σ chunk bytes → launcher)

Per app: `total(a) = Σ deferredFile.Size` over that app's Tier-2 files (free from the manifest, reuses the
`LIST-MEDIA-APPS` grouping); `done(a)` = the files that have landed plus the bytes of the fetches in flight. mediad
publishes them in the file `media.appprog` (separate from the #90 `media.progress`), one line per app that is still
downloading. The `GET-MEDIA-APP-PROGRESS` daemon verb relays it. The chooser polls the verb every second and sends
the lines to the launcher in the roamed user (`createContextAsUser`) as the broadcast `app.nowhere.MEDIA_PROGRESS`.
There is no progress file for the launcher.

## Launcher icon ring (out-of-repo launcher patch)

Stock Trebuchet/Launcher3 cannot show this progress, and an overlay can't add Java logic, so the ring is a source
patch: `editions/diaspore/build/patches/trebuchet-media-progress-ring.sh` on Diaspore (same pattern as
`trebuchet-leading-landing-page.sh`, run before `m`) and
`editions/endospore/devices/<device>/patches/launcher3-media-progress-ring.sh` on Endospore. The patched icon view
paints a partial arc (0–360°·pct), driven by the `app.nowhere.MEDIA_PROGRESS` broadcast. It is drawn only while the
app's download is above 0 and below 100 percent.

## Reconciliation / no-regressions

- **#84 mediad** — Tier-3 serving untouched; Tier-2 reuses the same cache + fetch primitives; a file is Tier-2
  or Tier-3, never both. No-teardown-seal, tombstone, damaged-chunk (#109), range-serving (P4) invariants hold.
- **#108/#125** — pins remain a Tier-1 forcing override evaluated before the tier map; the per-profile pin
  budget is unchanged; a never-completed Tier-2 file still serves on-demand.
- **#127** — the carry-forward guard is tier-aware since P4 (un-materialized Tier-2 stub carried deferred,
  materialized classified again as Tier-2) — the belt-and-suspenders #127 asks for, generalized to 3 tiers.
- **#126** — untouched; Tier-2's separate budget avoids entangling it. Its re-defer-on-tighten analog is a
  later Pn, explicitly out of P1–P6 scope.

## Slice plan (smallest-first; each merges behind `NOWHERE_ONDEMAND_MEDIA` + `default=ondemand`, no regression)

| Slice | What | Status |
|---|---|---|
| **P1** | manifest `Tier` field + `mediaTier`/`classifyTier` + curated table + `loadTiers`/`loadTier2Budget` + tests | **done** (agent unit-tested; no behavior change) |
| **P2** | seal three-way split in `walkChunks` (essential/prefetch/on-demand); stamp `deferredFile.Tier` | **done** (real-seal unit test `TestSealTiersMedia`; #108 pin/budget preserved) |
| **P3** | Tier-2 prefetch engine in mediad (refactor `materializePins` → shared `materialize` + gated `prefetchTier2` + own budget) | **done** (unit-tested; gated on `prefetchArmed()` → inert until P4 arms it, so merge-safe) |
| **P4a** | daemon `PREFETCH-ARM/DISARM` verbs (create/remove `prefetch.armed` + re-kick) + mediad mid-run pause (`materialize` `stillOK`) | **done** (agent unit-tested; verbs inert until the chooser calls them → merge-safe) |
| **P4b** | chooser Wi-Fi + idle/charging gate → the verbs *(superseded 2026-07-15: the network is the only condition)*; mediad **polls** `prefetch.armed` (the gate arms after mediad starts, so a one-shot check always missed it); + #127 tier-aware carry (re-tier walk-unseen deferred files) | **done** |
| **P5** | per-app progress **data pipeline**: mediad publishes `media.appprog` (Σ Tier-2 chunk bytes done/total per app) + `GET-MEDIA-APP-PROGRESS` daemon verb | **done** (unit-tested `TestPublishAppProg`; drives the P6 ring live) |
| **P6** | Launcher3 icon ring via the Trebuchet patch `trebuchet-media-progress-ring.sh` and its Endospore twin `launcher3-media-progress-ring.sh`, fed by a chooser **cross-user broadcast** (`app.nowhere.MEDIA_PROGRESS`, NOT a file — sidesteps the CE/SELinux read) carrying `GET-MEDIA-APP-PROGRESS`. Ring drawn in `BubbleTextView` **and** `DoubleShadowBubbleTextView` (workspace/hotseat icons take a double-shadow `onDraw` path that never calls `super.onDraw`, so they must invoke the ring themselves). | **done**. On a Pixel 7a (userdebug build 2026111001, 2026-11-11) the ring is drawn from the first prefetch progress and stays for the whole fetch. Supersedes #128 |

**Shipped alongside P6** (same PR): (a) the Profile **Offline media** screen's per-app control became a **3-way segmented picker** (Essential / Auto / On-demand) — Essential = the #108 pin, Auto/On-demand = `nowhere-media-tiers` entries; `LIST-MEDIA-APPS` now returns `app bytes tier` so the picker shows the right default without duplicating `curatedTiers` in Java; (b) a **"Download over mobile data"** switch writing `nowhere-prefetch-metered`; (c) the #90 download notification gained a **heads-up advisory** ("Apps that use these files may take longer to open or respond until this finishes.") since a T3 open blocks on the FUSE chunk and a big T2 prefetch adds I/O contention.

## Open questions (all resolved)

Resolved by Chester (2026-07-08): tier config **roams per-profile**; **curated defaults** (maps→prefetch);
**Tier-1 uses the #108 budget only** (no separate device cap).

Resolved by what is built:
- **App-segment → launcher package mapping** for the ring (P6): config keys by data-dir segment, the launcher
  by package name. The two are taken as equal; there is no mapping table.
- **Launcher progress channel:** the chooser relays `GET-MEDIA-APP-PROGRESS` to the launcher as the cross-user
  broadcast `app.nowhere.MEDIA_PROGRESS`, not as a file with a `FileObserver`.
