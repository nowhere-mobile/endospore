# Enrollment and configuration (the "Day 0" flow)

**Status:** built, in both editions. This document covers the first day of a phone and of a profile: where the data is
kept, how a profile is created, and its recovery code. It pairs with [storage.md](storage.md).

> For the **as-built** identity semantics — why names aren't unique, Create vs Unlock, when a recovery code
> appears, and what "delete my profile" actually does — see [identity-model.md](identity-model.md).

Signing in answers **"Day N"**: open a profile that exists. This document covers **"Day 0"**: create a profile, write
down its recovery code, and choose where the data is saved.

## The first day of a phone

A freshly installed phone shows a welcome and then asks three things in a row (`ChooserActivity`, `buildFirstRunWelcome`
to `showFirstRunOwner`):

1. **Wi-Fi.**
2. **Where the data is kept** (section 3).
3. **An owner passphrase for the phone itself**, which the screens call the device passphrase. It guards the settings
   that belong to the phone and not to a profile. It is not a profile's passphrase.

**Skip setup** skips the first two. It never skips the owner passphrase. After that the gate appears: a form for a
profile name and a passphrase, and under it the link **Create a profile**.

## 1 — Create a profile (name + passphrase)

1. The person types a **profile name**, a **passphrase**, and the passphrase again. Nothing is listed. A **hidden**
   profile is created the same way, and nothing at the gate tells it from the others.
2. The login daemon refuses a passphrase that is too weak (it needs at least 12 characters, `passphraseStrong`), a name
   that contains `#`, and a name and passphrase that already have a profile.
3. It makes the key material (sections 2 and 4) and writes an **empty profile** to the store. The profile then exists.
4. The gate shows the **recovery code** once and waits until the person taps **I've written it down**. Then it signs in
   to the new profile.

The daemon's part is `handleCreate` in `core/agent/main.go`. A create needs a store and a connection. It is refused
while another session is signed in, and while one is parked behind a cold lock.

## 2 — Recovery code (not optional)

The store holds only ciphertext and we hold no key. So without a second way in, **a forgotten passphrase would mean data
that nobody can open again**. This is the second way in:

- A random 32-byte **data key `DK`** encrypts the profile's data.
- The profile's head in the store holds `DK` **wrapped** twice, in two key slots:
  - `wrap(DK, KEK_pass)`, where `KEK_pass = Argon2id(passphrase, salt(name))`;
  - `wrap(DK, KEK_recovery)`, where `KEK_recovery = Argon2id(recovery entropy, salt(name))`. The recovery entropy is 128
    random bits. The 12 words are their BIP39 form.
- Either slot opens `DK`: the passphrase **or** the 12 words.

This is the pattern that FileVault and BitLocker use, and it also gives **a change of passphrase without encrypting the
data again**: `rotateVault` wraps the same `DK` under the new `KEK_pass`.

At the gate, **Trouble signing in?** leads to **Forgot your passphrase?**. It takes the name, the 12 words and a new
passphrase (`recoverVault`). The slots a profile can gain later, for its phone's security chip and for security keys,
are in [se-binding.md](se-binding.md) and [credential-tiers.md](credential-tiers.md). The whole recovery path is in
[recovery.md](recovery.md).

## 3 — Where data is saved (store config on an amnesiac device)

A session's data lives in the store and is wiped from the phone. **Which** store that is belongs to the phone, not to a
session.

- The setting is `/data/nowhere/nowhere.conf`, readable by root only. It is part of the gate's own data, so a sign-out
  or a power-off does not remove it. A factory reset does.
- An image can carry a default in `/system/etc/nowhere/nowhere.conf`. At start the two files are merged, and the phone's
  own file wins, key by key (`nowhere_login.sh`).

First run offers two stores:

| Choice | What the phone keeps |
|---|---|
| **nowhere store** (recommended) | the address of our gateway and no store credentials (`SET-STORE-MANAGED`) |
| **Self-host your own** | the address, region, bucket, access key and secret key of an S3-compatible store (`SET-STORE`) |

Later the choice is under Owner settings, **Store settings**, behind the owner passphrase. A phone on a store of its own
can change it there. A phone on the nowhere store sees which store it uses and no fields to change it.

**Signing in on another phone** works with the name and the passphrase when both phones use the same store, as two
phones on the nowhere store do. A phone that is to use another store needs that store's settings first, by hand or by
discovery. A profile that is tied to one phone does not open on another one with the passphrase
([se-binding.md](se-binding.md)).

**Discovery** is the part that fetches those settings. It is built in the agent, and it is off unless an image or a
phone names a discovery store:

- The settings are `DISCO_*`, in `/data/nowhere/discovery.conf` or else in `/system/etc/nowhere/discovery.conf`. An
  image gets the second file only when the build was given one: `discovery.conf` is git-ignored, and the repository
  holds only `discovery.conf.example`. No ring configuration names a discovery store.
- **Publish.** After a create, after a throwaway is saved and after a sign-in, a phone that may write to the discovery
  store seals its store settings and puts them at the profile's **bootstrap ref** (`autoPublish`).
- **Look up.** A phone without a store derives the same address at a sign-in, fetches the record, opens it and takes
  over the settings (`tryDiscover`). A wrong name or passphrase finds nothing. A record is used only when it holds the
  settings of a store of one's own; the nowhere store needs no discovery.
- The discovery store sees only ciphertext, at addresses that need the name **and** the passphrase (section 4). So the
  look-up can do without credentials: with a **public-read** discovery bucket, the endpoint and the bucket name are
  enough (`discoCanLookup`). Only publishing needs write keys (`discoConfigured`).

## 4 — Ref binding

A profile's name alone never names anything of the profile in the store. Every address is bound to **name +
passphrase**, so two people who both pick "alice" get different addresses, and nobody can probe whether a name exists
without its passphrase. The derivation (`profileRefV2`, `bootstrapRef`, `bootstrapKey`; all the formulas are in
[identity-model.md](identity-model.md)):

```
K            = Argon2id(passphrase, salt = sha256("nowhere-salt:" + name))             # 1 pass, 64 MiB, 4 lanes
ref          = hex(HMAC-SHA256(K, "nowhere-ref-v2"))                                   # where the profile's head is
KEK_pass     = K                                                                       # wraps DK (section 2)
bootstrapRef = hex(HMAC-SHA256(K, "nowhere-bootstrap-ref-v2"))                         # the discovery record (section 3)
bootstrapKey = Argon2id(passphrase, salt = sha256("nowhere-bootstrap-salt:" + name))   # seals that record
```

So each guess of a passphrase costs one Argon2id run, also for someone who can list the whole store. The labels differ,
so a discovery address never equals a head's address, and the two may share one store.

## 5 — Enrollment rate-limit (anti-flood)  *(DIA-20260615-41)*

Create is **open**: the gate has no profile list and no admin step, so anyone who holds the phone can create a new
`(name, passphrase)`. A script at the gate could therefore flood the store with junk. The agent throttles `CREATE` with
a **per-device token bucket** (`enrollAllow`):

- **Capacity** `NOWHERE_ENROLL_MAX` (default **5**), **fully refilled over** `NOWHERE_ENROLL_WINDOW` seconds (default
  **3600**). The refill is continuous (`MAX/WINDOW` tokens a second). So a fresh phone allows a burst of `MAX`, enough
  for a first setup, and then one create about every `WINDOW/MAX` seconds.
- **State** is a small JSON file `{tokens, ts}` at `/data/nowhere/enroll`. Like the store setting it outlives a
  power-off (only the `state` folder beside it is RAM), so power-cycling does not reset the limit. A factory reset does.
- The check runs in `createPrecheck`, **after** the `NOSTORE` guard and **before** any store I/O, so a throttled flood
  sends no store requests. On a refusal the daemon answers `RATELIMIT <retry-seconds>`, and the gate shows *"too many
  new profiles — try again in about N min"*. Signing in is **not** limited: a wrong passphrase costs its Argon2id run
  and looks like any other blank.
- `NOWHERE_ENROLL_MAX=0` **disables** it.

**A damaged state file starts a full bucket, on purpose** (decided 2026-10-31, harvest 49 item 11; `NWP-20261119-22`). A
missing file is an unseen device and starts a full bucket. The agent reads a file that is there but cannot be read, does
not parse or has no positive timestamp in the same way. Whatever can damage the file can also delete it. So failing
closed protects nothing, and it makes an honest user wait. For a damaged file the agent logs one line to login.log. The
line names no profile and none of the file's contents:
`[logind] enroll: the create throttle at /data/nowhere/enroll was unreadable (<why>) -- starting a full bucket of 5 (h49 #11, by design)`,
where `<why>` is `read-error`, `unparsable` or `no-timestamp`. A missing file logs nothing. The next save replaces the
damaged file (`saveEnroll`, a synced temp file and a rename, `NWP-20261118-23`), so one damage logs one line. A value
that parses but is out of range, such as a negative count, is still trusted. Pinned by
`core/agent/enroll_reset_line_test.go`.

**Scope: one phone.** A flood needs no phones, only a script against the gateway. For that the gateway has a bound of
its own (nowhere-cloud `NWC-20261112-10`): `GATEWAY_FREE_NEW_PER_DAY` caps how many new free profiles it admits per UTC
day. A profile is new when it holds no unexpired ref and no live plan. The count is a day and a number in memory, with
no profile, IP address or identity. A new profile over the cap is answered 402 *"free tier full today"* and can still
pay. A production gateway refuses to start with a free tier and no cap (`NWC-20261122-01`); a beta gateway may run
without one. A gate that admits each new profile on its own, with a token issued for it, does not exist.
<!-- backlog: Nothing stops a distributed enrollment flood -->

## What the gate offers

There is no profile list anywhere.

- **Unlock** — name and passphrase, then the restore.
- **Create a profile** — name, passphrase and passphrase again, then the recovery code.
- **Trouble signing in?** — a new passphrase with the 12 words.
- **Owner settings** — the phone's own settings, the store among them, behind the owner passphrase.

`nowhere_provision.sh` makes the gate app the device owner at the first boot, so a fresh phone comes up as a kiosk with
no manual step.

```
first boot of a phone ─ first run: Wi-Fi, store, owner passphrase ─► the gate
        │
        ├─ Create ─ new (name, passphrase) ─ recovery code ─ empty profile in the store ─► signed in, empty
        │
        └─ Unlock ─ (name, passphrase) ─ derive the address ─ restore ─► signed in, your data
                         │
                         └─ wrong passphrase or unknown name ─► an empty session, the same for both  (blind login)
log off ─► save what changed ─► remove the session's user
power-off without a log off ─► nothing is saved then; the next boot wipes the session
```

## What lives where

| Thing | Where | What removes it from the phone |
|---|---|---|
| OS, agent and gate app | the local OS image | nothing; an update replaces it |
| Store and discovery settings, the create limit | `/data/nowhere/` | a factory reset |
| Passphrase | in the person's head; while a session runs also in RAM | log off, power-off |
| Profile name | in the person's head; while a session runs also in RAM and in the phone's logs | log off, or the next boot |
| Recovery code | written down by the person | nothing: it is shown once and not saved |
| Data key `DK`, wrapped in its key slots | the profile's head, in the store | nothing: it is in the store |
| App data, settings and files | encrypted in the store; while a session runs also on `/data` | log off, or the next boot (until then ciphertext without its key) |
