# Nowhere — Identity model (as built): names, Create vs Unlock, recovery codes, delete

Status: built, in both editions · pairs with [enrollment.md](enrollment.md), [recovery.md](recovery.md),
[roaming-boundaries.md](roaming-boundaries.md)

This document says what a Nowhere *identity* is, and what the gate does with a name and a passphrase. It surprises
people who expect an account with a username and a password. There is no account.

## An identity is `name + passphrase`, together — not a "username with a password"

A profile's address in the store is a one-way function of **both** the name and the passphrase:

```
K            = Argon2id(passphrase, salt = sha256("nowhere-salt:" + name))   # 1 pass, 64 MiB, 4 lanes
profileRef   = hex(HMAC-SHA256(K, "nowhere-ref-v2"))                         # the store key for this identity's head
```

These are the other addresses and keys that come from the same inputs (`core/agent/main.go`: `profileRefV2`,
`bootstrapRef`, `kekRecovery`, `recoveryRef`, `argon2Key`):

```
KEK_pass     = K                                                             # wraps the data key
scope        = the same two lines with name + "#de", "#sys", "#media", ...
bootstrapRef = hex(HMAC-SHA256(K, "nowhere-bootstrap-ref-v2"))               # store discovery
KEK_recovery = Argon2id(entropy, salt = sha256("nowhere-recovery-salt:" + name))
recoveryRef  = hex(sha256("nowhere-recovery-ref:" + name + NUL + hex(entropy)))   # entropy = the 12 words' 128 bits
```

A profile from before 2026-07 had its head at `sha256("nowhere-ref:" + name + NUL + passphrase)`. The agent reads that
address only as a fallback, and the profile's next save empties it.

Consequences (all intentional):

- **The name is not unique and is not an account.** It's just a label that, *combined with the
  passphrase*, derives the ref. `demo / pass-A` and `demo / pass-B` are **two completely independent
  profiles** — different data, different recovery codes, zero relationship. Two different people can both
  use the name "demo" with different passphrases and never collide; one person can keep several profiles
  under one name. A new name cannot contain `#`, the sign that marks the parts of a profile.
- **There is no username namespace to enumerate.** You cannot ask "does profile `demo` exist?" — only
  `(name, passphrase)` together resolves to a ref, and the ref is unguessable without both. This is what
  makes the gate **blind**: it says nothing about a name alone. Someone who holds a copy of the store can still test a
  guessed name and passphrase away from the phone, at one Argon2id run per guess ([storage.md](storage.md)).
- A **wrong passphrase** derives a *different* (unguessable) ref where nothing is stored. The gate cannot tell it from a
  name that was never created.

## Two gate paths: Create vs Unlock

| | **Create a profile** | **Unlock** |
|---|---|---|
| Daemon path | `handleCreate` → `createVault` | `handleRoamIn` → the worker's restore |
| What it does in the store | writes the new profile: its header, its head ref and its recovery ref | reads the profile. It never creates one |
| Recovery code? | **yes**: made once, shown once | only at the one-time upgrade below |
| Nothing is stored at this name and passphrase | the normal case: the profile is made | a **blind empty session**, which is not saved (a **throwaway**) |
| Something is stored | refused: the profile already exists | the profile is loaded, and later saves update it |

**Why Unlock into a never-created name+pass gives an empty session, not an error:** blindness. The gate must not reveal
that the profile does not exist. So an Unlock that finds nothing signs in like one that finds a profile (the daemon
answers `OK` to both), and the session is empty. A wrong passphrase, a deleted profile and a name that was never used
all end there. So does a profile that is tied to another phone, because this phone cannot open its data key
([se-binding.md](se-binding.md)).

**What does show a failure** is a fault: the storage cannot be reached, the phone is still busy, or the data does not
load. Each of these has a line of its own (`SigninFailure`), and none of them depends on the name or the passphrase. One
line, *"Couldn't sign in — check your name, passphrase, and Wi-Fi"*, covers every failure without a line of its own.
With no connection at all, any name and passphrase opens an empty session ([storage.md](storage.md), Design point 2).

**Three things make a stored profile:** Create at the gate, "Save to your store" in a throwaway session
(`handlePromote2`), and our import page on the web. Each of them shows a recovery code. An Unlock opens a profile that
exists, or hands out a throwaway.

## What a throwaway session shows

The gate gives nothing away, but the session itself does not hide what it is. In a throwaway the Profile app says
"Throwaway — lives only on this phone" and offers "Save to your store". It has only the tabs Session and Settings, and
Settings leaves out the rows for the passphrase and "Delete this profile", because no stored profile stands behind them
(`ProfileTabs`, `SettingsRows`). So whoever sees the unlocked session can tell that it did not open a stored profile.

## Why a recovery code *sometimes* appears on Unlock

A recovery code on an Unlock comes from exactly one place: `handleRoamIn` calls `migrateVault`. That upgrades a profile
that is still in the first format, a bare list of the data without key slots. The upgrade makes the key slots, so it
also makes a recovery code, and the gate shows it once. The data is not encrypted again.

This happens **at most once per profile**. A name and passphrase with nothing stored have nothing to upgrade and show
no code.

## "Delete this profile"

The Profile app's Settings end with "Delete this profile" (`handleDelete`, `deleteProfile`). The agent's
`delete-profile` command does the same in the store.

1. **It asks for the passphrase again.** A wrong one deletes nothing.
2. **It empties the profile's refs**: the data export, the recovery ref, the head, and the ref of every other part of
   the profile. An emptied ref stays in the store as an object without content (a **tombstone**). Removing the object
   would be less safe: a store may refuse the removal, or serve the old content for a while (`delRef`). Then it reads
   the refs again, and says that the profile is deleted only when every one of them is empty.
3. **It gives the data up.** On the nowhere store the phone releases the profile's data objects for the gateway's next
   cleaning (`releaseDeletedProfile`), and what it cannot release goes when its lease has run out. On a store of one's
   own the phone removes no data objects. They stay there, encrypted, until the owner of the store removes them.
4. **It clears what the phone kept for the profile**: its place in the SIM bindings, and the calls and messages that
   waited for it (`purgeLocalProfileState`).
5. **It ends the session without a last save**, and removes the session's user.

A save never brings a deleted profile back: `pushProfile` skips a profile whose head is gone, and the delete first marks
the refs, so that a save that is already running does not write them again (`armSealFence`).

**After deletion, signing in with the same name+passphrase still "works" — into a blind *empty* session.** That is the
blind model again: the gate can't reject it, because that would tell that the profile was deleted. The name and the
passphrase are then like a pair that was never used, and a new Create with them makes a new, empty profile with a new
recovery code.

## A profile's telephony keypair

Every profile carries an X25519 keypair of its own for telephony (`newTelephonyKeypair`,
`core/agent/telephony_seal.go`), so that the gate can seal a call or message to it while the profile is signed out. The
design is [telephony-owner-mode.md](telephony-owner-mode.md).

- **Where it lives.** Both halves are fields of the profile's header (`vault` in `core/agent/main.go`), which is saved
  to the store with the profile: `tel_pub` in the clear, `tel_priv` wrapped under the profile's data key. The private
  half therefore opens only after a full login, like the session PIN (`telephonyPriv`), and the agent uses it at login
  to open the arrivals sealed to the profile.
- **When it is made.** When a profile is created, at the upgrade of a profile in the first format, and at a recovery
  whose header predates it (`ensureTelephonyKeypair`). A header made before the keypair existed has none until a
  recovery, and a SIM cannot be bound to it meanwhile (`GET-TELPUB` answers `NOKEY`). It is never replaced: a passphrase
  change, a recovery or a new signature carries both halves forward, so a public half already written into a SIM binding
  stays valid.
- **What the gate seals to.** The public half. Binding a SIM in owner mode reads it from the profile's head in the store
  with no login (`handleGetTelPub`) and writes it, with the profile's `profileRef`, into `/data/nowhere/bindings.conf`
  (`core/agent/bindings.go`). Each arrival on that SIM is then sealed to it (`deliverToOwners`). A profile that is
  signed in at that moment gets the arrival in its session at once.
- ⚠ **`GET-TELPUB` is an existence oracle,** an exception to the blind rule below: it answers whether a name +
  passphrase has a profile. The daemon answers it only to the user-0 gate (`refusedOwnerModeCaller`), and the chooser
  offers it only in owner mode, behind the owner passphrase.

## The blind rule, summarized

Wrong passphrase, deleted profile, and never-existed name are **all indistinguishable** at the gate: each opens an empty
session with the same answer. Only a fault shows a failure, and it says nothing about the name or the passphrase.

What does tell something:

- **The right name and passphrase together.** The profile loads, or the gate asks for the security key that the profile
  needs, or a Create says that the profile already exists.
- **A throwaway session**, which says that it is one (above).
- **`GET-TELPUB`**, in owner mode only (above).
- **An old data export.** A release older than 0.5.45 stores a copy made for the browser under the profile's name in
  clear, so that anyone can ask for it by name alone until it is deleted ([threat-model.md](threat-model.md) §2). Newer
  releases store it at an address that needs the name and the passphrase ([data-export.md](data-export.md)).
