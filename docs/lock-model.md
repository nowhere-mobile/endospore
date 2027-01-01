# Lock model — protecting a live session when the phone is left unattended

Status: **design (2026-06-19); Layer 1 + Layer 2 implemented and verified on FP3 (2026-06-23), PR #120.** The *Power off* line under *The gap this closes* superseded in place 2026-10-16 (`NWP-20261016-46`).
Core feature (both editions). Decision (Chester): **re-auth to resume + auto-logoff backstop.** Complements
the wipe that the next boot does after a power-off; lives in `core/` (chooser + agent), so Diaspore and Endospore
inherit it. **⚠️ L3
verification corrected a central assumption — screen-off does NOT FBE-lock CE; see
[Verified on FP3](#verified-on-fp3-2026-06-23).**

## What a phone does today

Added 2026-12-29 (`NWP-20261224-52`). The rest of this page is the design and its 2026-06 test record; where they
differ, this list is right.

1. **Screen off.** The keyguard asks for the passphrase, or the session PIN if you set one. The session's storage
   stays decrypted behind it.
2. **Standby, 15 minutes later by default** (5, 15 or 30 minutes, 1 hour, or Never). The session is stopped and its
   storage key evicted, so its data is ciphertext on the phone. Standby does **not** save. It waits for a call or a save
   in progress and, unless you turn these off, for playing audio (up to 2 hours) and app installs (up to 1 hour). About
   two minutes after the stop the phone checks that the data really is unreadable. If it is not, the session is wiped if
   its last save succeeded; otherwise it is kept, still readable, until it is resumed or wiped (item 3). With Never, an
   unattended session stays decrypted while the phone is on, and is not wiped.
3. **Wipe, 12 hours after that by default.** A session nobody resumed is removed, without another save. The choices run
   from "Right away, once saved" to "Only on power-off". "Right away, once saved" does not start a save: it removes the
   session about two minutes after standby if the last save succeeded, and after 1 hour if it did not.
4. **Five wrong unlocks** at the keyguard of a running session sign it out, which saves it and then erases it from the
   phone. A throwaway session is erased without a save, and a save that stored only part of the session is still followed
   by the erase. If the save fails, for example with no network, the session stays behind the keyguard, still decrypted,
   until standby. In standby there is no such count: a wrong entry is refused and the phone's hardware slows down
   repeated tries, but they do not erase the session.
5. **Saves** run about every 15 minutes by default while the session is live, at Log off, and when you tap Back up now.
   The interval can be set from 2 to 30 minutes in the gate's settings, and each profile can limit these saves to Wi-Fi
   or turn them off. Anything changed since the last save is lost when a session is wiped, or when the phone is powered
   off without a log off.

## The gap this closes

Two "unattended" states exist; only one was handled:

- **Power off** → ~~seal +~~ **wipe** → blank gate. ✅ (the core amnesiac behaviour) *(⚠ Superseded in place 2026-10-16, `NWP-20261016-46`: a correction against the code, with no decision behind it. A power-off does not seal. Nothing runs at shutdown (`core/vendor-common/etc/nowhere.rc`: the shutdown script is gone, and it was never started), so the last save is the login daemon's continuous seal and anything changed since it is lost. The session stays on the phone as ciphertext until the next boot, whose wipe (`BootReceiver`, `wipeLeftoverRoamedUsers`) removes it. Only Log off runs a final seal.)*
- **Screen lock, still powered** → *nothing*. ❌ Boot deliberately runs with the **keyguard disabled**
  (`locksettings set-disabled true`) so the **gate is the sole auth** and there's no lockscreen flash before
  it. The side effect: mid-session there is **no lock at all** — wake → straight to the launcher. Worse, with
  no keyguard credential the roamed user's FBE **CE storage stays unlocked the whole time the phone is on**,
  so a "locked" phone is exposed both at the UI *and* at rest.

## Objective

When the screen is off mid-session: (1) require re-authentication to resume (a UI gate); (2) if the phone
is left unattended past a bound, **revert to amnesiac** automatically. Without reintroducing a lockscreen
flash at boot. **(The original goal of `/data` *encrypted at rest while locked* proved unattainable via the
keyguard — CE stays warm while the user runs; see [Verified on FP3](#verified-on-fp3-2026-06-23). At-rest
protection therefore rests on objective (2), the auto-logoff.)**

## Design

### Layer 1 — session-scoped keyguard (re-auth to resume)
- The keyguard is **session-scoped**, not global: the device-owner chooser **sets a lock credential on
  login** and **clears it on logoff/shutdown**. A fresh boot therefore still has no keyguard → gate is the
  boot auth, no flash. This is what reconciles "no boot lockscreen" with "mid-session lock."
- A correct unlock resumes the **warm** session (no re-restore) — verified on FP3. ⚠️ **Correction (L3):**
  the assumption that a credential makes Android **FBE-lock CE on screen-off** is **false** on standard FBE —
  CE is evicted only when the user is **stopped** (logoff/power-off), not on screen-off, so a locked-but-
  running session stays `RUNNING_UNLOCKED` (CE warm). The keyguard is a **UI re-auth gate, not at-rest
  encryption**; see [Verified on FP3](#verified-on-fp3-2026-06-23).
- **Credential = the profile passphrase by default** (one secret, strongest). **Optional roamed session
  PIN** for convenience — safe to keep short on **Endospore**, where the Titan M2 secure element
  hardware-throttles brute force (on the FP3's TEE a short PIN is weaker, so default to the passphrase).
  Biometric unlock is a later convenience layer on top.
- **What may show over the warm lock.** Nothing from the session, by the #112 framework patch
  (`editions/diaspore/build/patches/keyguard-roaming-noocclude.sh`), with ONE exemption decided
  2026-10-13 (`docs/product-decisions.md`, “an incoming call in a warm-locked session can be answered or
  declined from the lock”): the session's default dialer, while a call rings or is in progress, so the
  call can be answered or declined from the lock. Its in-call screen, with the caller's name from the
  session's contacts, is visible over the lock for the length of the call, and the lock is back when the
  call ends. The exemption is per package (any show-when-locked activity of that dialer, during a call). A
  VoIP app's own call screen stays blocked: a ringing VoIP call opens the exemption for the default dialer
  only. Mechanism and its fail-closed rules: `docs/framework-patches.md`, `keyguard-roaming-noocclude.sh`.

### Layer 2 — auto-logoff backstop (revert to amnesiac)
*(⚠ SUPERSEDED IN PART by `DIA-20260626-03`, “#3 — resumable cold-lock” below, marked 2026-12-29 by
`NWP-20261224-52`: the idle timeout is 15 min by default, not 1 h, and it stops the session and evicts its key; it no
longer saves or wipes. The wipe is a second timer, 12 h by default. The failed-attempts item stands, with N = 5.)*

- ~~**Idle timeout:** screen locked + inactive ≥ T (configurable in gate→Settings, default **1 h** — strict-amnesiac
  means every login re-downloads the working set, so a longer default trades fewer re-downloads for a larger warm-
  CE window; high-security profiles can pick 2 min) → trigger
  the existing **logoff** (seal + wipe → gate).~~ Uses device-owner `setMaximumTimeToLock` + an idle watcher
  in the chooser's persistent process (same place as the reap/sync watchers).
- **Failed attempts:** N wrong unlocks (`AdminReceiver.onPasswordFailed`) → logoff. Note **logoff, not a
  factory reset** — we keep the device's provisioning/store config; reverting to the amnesiac gate is the
  goal.
- The **continuous sync** bounds what an unsaved end can lose: what changed since the last save, which runs about
  every 15 minutes by default unless the profile limits these saves or turns them off (item 5 of “What a phone does
  today”). *(Corrected 2026-12-29: this said it never strands
  data.)*

### Per-profile policy (later)
Hidden/duress or high-security profiles can opt into **lock = immediate logoff** or a shorter timeout. *(⚠ SUPERSEDED IN PART 2026-10-20 (Q138), `docs/product-decisions.md`, the entry *"eighteen recommendations accepted — the passphrase leaves `cmd lock_settings`'s command line ..."*: the override is built as "Right away, once saved" in the erase picker: idle still cold-locks first, then the session is erased as soon as the gate sees its last save landed; it is not today's idle logoff.)*

## Implementation hooks (chooser = device owner)
- **Login** (`handleLogin` / `markRoamSession`): set the lock credential (DPM
  `resetPasswordWithToken`, device-owner with an enrolled reset token) + `setMaximumTimeToLock` +
  failed-attempt limit.
- **Screen-off**: ~~Android FBE-locks CE storage automatically once a credential exists.~~ *(False, L3 below: only
  stopping the user evicts the key.)*
- **Wake**: standard keyguard prompts; correct credential resumes the session.
- **Idle/failed backstop**: ~~chooser watcher → trigger `LOGOUT` (the existing seal+reap flow).~~ *(Idle is now the
  cold-lock, “#3” below; five failed unlocks still sign out.)*
- **Logoff/shutdown**: clear the lock credential so the next boot → gate, no keyguard.

## Verified on FP3 (2026-06-23)

Layers 1 and 2 are **implemented and verified on hardware** (PR #120). L3 tested the at-rest assumption and
**disproved it** — the key finding of this pass.

**L1 — session-scoped keyguard (done).** Credential = the profile passphrase, set via
`resetPasswordWithToken` running **as the roamed user** (the API ignores a cross-user context, so a
`CredentialService` is started *into* the roamed user via `startServiceAsUser`; it enrolls a reset token —
which activates with no confirm on the fresh ephemeral user — and sets the credential). *Timing matters:*
enrolling a credential **locks the screen immediately**, so setting it at login dumped the just-authenticated
user onto a lockscreen (double passphrase). Fix: the gate **arms a one-shot `ACTION_SCREEN_OFF` receiver** and
sets the credential on the **first screen-off** (while the screen is already off) → **login lands on home**,
and the keyguard only appears once the user themselves sleeps the phone. Verified: login → home; screen-off →
wake → passphrase → unlocks.

**L2 — clear on logoff (done, automatically).** No explicit "clear credential" is needed: the roamed
identity was an **ephemeral** Android user, so logoff **reaped the whole user**, destroying its
credential (and CE key) with it. *(Corrected 2026-12-29, `NWP-20261224-52`: the user is no longer ephemeral. Log off still
removes it; after a power-off without a log off it stays, as ciphertext, until the next boot removes it.)* Verified: after logoff only user 0 remains; a fresh login starts
`CredentialType = NONE` — **no cross-session credential leak**. (The one-shot armer is also cancelled on the
logoff reap so it can't fire against a reaped user.)

**L3 — at-rest-while-locked: CORRECTION.** The spec assumed a credential makes Android **FBE-lock CE on
screen-off**, giving "`/data` encrypted at rest while locked (forensic-grade)." **This is false on standard
FBE.** Verified on the FP3: with the keyguard showing (`isKeyguardShowing=true`), the roamed user is still
`RUNNING_UNLOCKED` — its **CE storage stays decrypted (warm)** the entire time the phone is on. CE is evicted
**only when the user is stopped** (logoff / power-off / reboot). Therefore:

- The keyguard is a **UI re-authentication gate**, *not* at-rest encryption. A stolen **locked** phone still
  has the session's `/data` decrypted on disk until it is powered off.
- **Warm resume** is the upside: unlocking returns to the *same live session* instantly (apps + state intact,
  no re-restore) — verified.
- **Layer 2 / L4 (auto-logoff) is therefore the real at-rest guarantee** for an unattended locked phone, not
  a convenience. Its idle timeout directly **bounds the warm-CE exposure window**; a short timeout (or
  `lock = immediate logoff` for high-security profiles) is what actually delivers the amnesiac property when
  the phone is left locked. This raises L4's priority.

**L4 — auto-logoff backstop (done + verified).** The real at-rest guarantee (above). Two triggers, both
**reaping** the ephemeral session (seal + crypto-shred → blank gate) while keeping the device's
provisioning/store config — it is a logoff, **not** a factory reset:

- **Idle timeout** — the user-0 (persistent gate) process arms an **exact** alarm on `ACTION_SCREEN_OFF`
  (`setExactAndAllowWhileIdle` + the `USE_EXACT_ALARM` permission, so Doze can't defer it) and cancels it on
  `USER_PRESENT` (unlock). On fire it logs off **headlessly** — the user-0 receiver sends `LOGOUT` to the
  daemon directly, because launching the *locked* roamed UI cross-user is deferred by Android until unlock (so
  an attacker who never unlocks would otherwise never be logged off). A brief screen-wake from the gate
  Activity repaints the gate (the switch happens with the screen off). The timer counts from the **first**
  screen-off after the last unlock — a glance / notification doesn't reset it (#29).
- **Failed attempts** — `AdminReceiver.onPasswordFailed` (the chooser is profile owner of the roamed user) →
  after N wrong unlocks → auto-logoff. Requires `<watch-login/>` in `device_admin.xml`. **Not**
  `setMaximumFailedPasswordsForWipe` (that factory-resets the device).
- Verified on FP3: both triggers seal + reap to the gate; the exact alarm fires on time even in Doze.

**L5 — per-profile idle timeout (done + verified).** The idle timeout is a **per-profile** setting that roams
with the identity (like tz/locale) through `nowhere-prefs` (`idle=<min>`; `0` = Never; unset = the 1-h
default, 15 min since “#3” below), chosen in the Profile screen (5 / 15 / 30 min, 1 h, Never) and read by the gate on login. Chooser-only — the prefs file roams
whole, so no agent/roamd change. A high-security profile can pick 5 min (small warm-CE window), a relaxed one
30 min or Never. Verified on FP3: `idle=2` roamed → the alarm armed for exactly 2 min and fired after 2 min of
true idle.

⚠ **The shortest option is 5 min, not 2, since `NWP-20260913-17` (2026-09-13).** The FP3 verification above
stands as history — `idle=2` did exactly what it said. It was withdrawn because of what it did to DURABILITY,
not to timing: **at `idle=2` the periodic seal never runs.** A resume arms a seal-suppression window of
`loginWindowCap` = 180 s (`core/agent/main.go:9765`, armed at `:10451`) and only a LOGIN closes it early — the
sole `GRANT-PERMS` sender is `provisionRoamedApps`, inside `roamLogin`. The cold lock fires at 120 s and removes
`.roamsession`, stopping the sync (`main.go:10267`). With `syncIntervalDefault` = 120 (`main.go:8231`), no instant
exists at which a seal is both permitted and has a live session. Measured on frankel in one log either side of the
change: **10** `periodic seal -> OK` in the `idle=60` hour; **1** (PARTIAL) plus three `deferred: login` in the
`idle=2` hour. 3 min would be worse than either: 180 s is `loginWindowCap` exactly, so it leaves a zero-second
window. 5 min left one 120 s sync tick, the smallest non-zero value. *(⚠ No longer so, marked 2026-12-29,
`NWP-20261224-52`: saves now run every 15 minutes by default, so a session can go into standby with changes that no save
has stored. They stay on the phone, encrypted, and are lost if it is wiped or powered off before it is resumed and
saved.)*

**#3 — resumable cold-lock + hard-wipe thresholds (done; DIA-20260626-03).** Under the resumable-cold model
([resumable-session.md](resumable-session.md)) the idle action is no longer a seal+wipe logoff but a
**cold-lock** (stop the user → CE key evicted → ciphertext at rest, resumable via "Welcome back"). This slice
sets the **two-stage** idle backstop:
- **Cold-lock at 15 min** — the `IDLE_LOGOFF_MS` default dropped 1 h → 15 min (per-profile `idle=<min>`,
  `0` = Never). This is the first stage: the session is parked, resumable, no data leaves the device.
- **Hard-wipe at 12 h** — a SECOND alarm armed *at* cold-lock (`armWipeWatcher` → `ColdWipeReceiver`); if the
  cold-locked session is still un-resumed after the bound, it's removed (`coldWipe` → `doRemove`) — the same
  amnesiac removal a power-off boot-wipe does, just on a timer. Guarded by the daemon's `.coldlock` marker (a
  resumed session is never wiped; uid must match) and the marker is dropped via the new `CLEAR-COLDLOCK` daemon
  verb. Per-profile `wipe=<hours>` (`0` = Never; unset = 12 h). **No data loss beyond the existing amnesiac
  contract:** cold-lock doesn't seal (the continuous sync already backed it up), so the wipe loses at most the
  post-last-sync delta — identical to an unclean power-off.

**Calls and messages that arrive while the session is cold-locked** are not delivered live (the owner's keys are
evicted): the gate seals them to the owner's *persistent* public key, which survives the hard-wipe, and delivers
them on unlock or the next fresh login. That state row is the cold-locked row of the state matrix in
[telephony-owner-mode.md](telephony-owner-mode.md).

**Resume takes TWO locks, and both must open (`NWP-20260924-01`).** (1) The typed entry must open the cold-lock
marker's resume proof — the passphrase sealed under `coldWrapKey(name, unlock secret, key hmac)`, written for
every session — which holds whatever state the CE is in, offline included. (2) The keyguard must accept the
credential derived from it: roamd's verify op accepts only on `lock_settings verify`'s exit status, or on a CE
that was cold before the verify and readable after it. Before this slice (2) was an `ls` of the CE, which ANY
entry passes while the CE is still readable — before eviction, and indefinitely under EVICT-INCOMPLETE — and
the wrong entry then became the session’s seal passphrase, publishing the owner’s data as a new profile under
it. An entry that fails (1) never reaches `cmd` or `.roamsession`: a random 16-digit decoy spends the keyguard
attempt in its place, so **every attempt that gets that far costs exactly one hardware-throttled evaluation**,
and no log line says which attempts opened (1) — the refusal line is the same either way, because a log that
told them apart during a Gatekeeper timeout would be the unthrottled oracle the decoy exists to prevent. (A
keyed attempt that ends in NEEDKEY never reaches the keyguard; on a keyed marker with no NFC stash the key
re-assert carries the entry to the worker BEFORE (1) — a residual with its own backlog row.) A keyed resume adopts only a
RESUME-scoped key assertion (`.fido2hmac.resume`), never the login’s. The keyguard credential is cleared only
AFTER the resume has committed (roamd’s `resumeclear`), so a resume that fails part-way leaves the owner able
to try again. Not yet proven on a handset: the backlog’s cold-lock resume row carries the acceptance.

## Risks / open questions (validate on the FP3 with a live session)
- **Per-session credential mechanics**: ✅ resolved on FP3 (see [Verified on FP3](#verified-on-fp3-2026-06-23))
  — `resetPasswordWithToken` works as device owner with an enrolled token, set on first screen-off and cleared
  by the ephemeral reap. ❌ CE-key eviction does **not** trigger on screen-off (only on user-stop), so the
  at-rest goal moves to the auto-logoff backstop.
- **Passphrase-as-credential UX**: typing a long passphrase to unlock is tedious → the optional PIN matters;
  decide whether the PIN roams as a profile pref. *(Built: it does, sealed in the profile; `core/agent/pin.go`.)*
- **FP3 vs Endospore strength**: TEE-only throttling vs the Pixel secure element — the short-PIN option is
  only really safe on Endospore.
- Keep the boot keyguard-off intact; the session-scoped credential must be fully cleared on every exit.

## Implementation plan (2026-06-22; L1–L5 carried out, S1 not built; kept as history)

Status: **planned 2026-06-22**, sequenced after the Endospore `user` relock re-validation. The design above
is settled; this is the execution breakdown (tracked as tasks L1–L5, + the SE throttle **S1** in
[se-binding.md](se-binding.md)). **Key insight that drives the whole thing:** setting a *real* Android lock
credential on login is the single hinge — it makes Android FBE-evict the CE key on screen-off (the
encrypted-at-rest win) *and* routes unlock through the Gatekeeper/Weaver hardware throttle for free; the
per-session set/clear is what keeps the boot gate flash-free.

- **L1+L2 — session-scoped keyguard (the foundation).** Device-owner chooser enrolls a
  `setResetPasswordToken` at provision / first login; `resetPasswordWithToken(credential)` on login,
  **clear on logoff/shutdown**. Fresh boot → no keyguard → gate is the sole boot auth (`nowhere_gate.sh`
  re-asserts `set-disabled` as a backstop). *Resolve first:* whether the reset token needs a one-time
  on-device activation on these locked-down builds, **and** a boot-time stale-credential recovery — a
  stranded credential = keyguard-before-gate, a visible regression of the "gate is the only auth" property.
- **L3 — CE-at-rest-while-locked + warm resume (the payoff).** Verify on-device that screen-off evicts the
  CE key (`/data` encrypted at rest while locked) and a correct unlock resumes the *warm* session — no
  re-restore.
- **L4 — auto-logoff backstop.** `setMaximumTimeToLock` + an idle watcher (locked + idle ≥ T, default
  ~15 min) and `onPasswordFailed` (N wrong) → the existing seal+wipe→gate **logoff** (not a factory reset).
  Reuses the chooser's reap/sync watcher; continuous sync means it never strands data.
- **L5 — credential UX.** Default = profile passphrase; optional short **session PIN** that roams as a
  profile pref (safe-short only on Endospore's Titan M2; FP3 defaults to the passphrase). Gate→Settings
  toggles for the PIN + idle timeout. Biometrics are a later convenience layer.
- **S1 (Endospore) — SE Weaver throttle.** Bind the StrongBox `se_secret` release to *this* lock credential
  so on-device guessing is hardware-throttled — the complement to the already-closed offline path. Lives in
  [se-binding.md](se-binding.md); depends on L1+L2 (the credential is the throttle anchor).

**Order:** L1+L2 → L3 → L4 → L5 → S1. L1–L5 are core (both editions inherit); S1 is the Endospore-only
hardware delta.

**Build-first platform:** build + validate **L1–L5 on the FP3 (Diaspore) first** — the more mature platform,
and where the lock screen was originally scoped (the "validate on the FP3" note above). Endospore then
inherits L1–L5 **unchanged from `core/`** and adds **S1** on top. The FP3 has **no StrongBox**, so it relies
on TEE-Gatekeeper keyguard throttling and defaults to the passphrase (L5); only the `se_secret`-bound
throttle (S1) is Pixel-only. So this plan is *not* Endospore-specific — Diaspore gets the full lock screen;
Endospore gets the same lock screen plus the secure-element throttle.

**Decisions to settle at L-start:** idle-timeout default, failed-attempt N before auto-logoff,
passphrase-only vs. offering the PIN from day one, and whether S1 ships *with* the lock screen or as a
fast-follow.

## Exit
Lock the phone mid-session → wake **challenges for the passphrase** → re-auth resumes the *warm* session (CE
stays warm while locked — the keyguard is a UI gate, **not** at-rest encryption); leave it locked + idle past
the (per-profile) timeout → the session is stopped and its key evicted, and it is wiped later if nobody resumes it;
fail five unlocks → it seals, **crypto-shreds**, and returns to the blank gate.
**L1–L5 all implemented and verified on the FP3** (see [Verified on FP3](#verified-on-fp3-2026-06-23)).
