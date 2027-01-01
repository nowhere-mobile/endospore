# Nowhere — Storage (the roaming store)

**Status:** built, and used by both editions. What is only planned is named so in its place and under “Open items”.

Where does a person's data live? A phone that is switched off holds none of a profile's data in readable form (what the
phone's own gate keeps is listed in [threat-model.md](threat-model.md) §2). The private state roams, encrypted, in a
**store**. This document says what that store is.

## Principle

**The store is a thin, swappable backend behind a content-addressed API, and the content is encrypted on the phone
before it leaves it.** The store holds ciphertext under opaque names, apart from a small header that is readable
(below). So the backend is *untrusted for confidentiality*, and it can be our managed store or one that the person runs:
the encryption is the same.

Argon2id turns the profile name and the passphrase into the key that opens the profile ([recovery.md](recovery.md)).
The phone cuts the data into chunks by content, compresses them and encrypts them with AES-256-GCM. The store just keeps
bytes. When a profile is made or filled on our import page, the browser does the same work.

> Creating a profile, the recovery code, and where the phone keeps the store's address are covered in
> **[enrollment.md](enrollment.md)**, which pairs with this document.

## What gets stored (object model)

Two kinds of objects, and only two:

1. **Immutable content-addressed blobs**, stored as `blob/<hash>`. They are the bulk: encrypted chunks of app data,
   settings and files, the encrypted manifests that list them, and the headers. The name is the SHA-256 of the stored
   bytes. A chunk that did not change encrypts to the same bytes again, so it is not uploaded twice. That holds inside
   one profile only, because the encryption depends on the profile's key. The phone hashes a chunk again after each
   fetch and refuses one that does not match its name (`getChunk`, `core/agent/main.go`).
2. **Mutable refs**, stored as `ref/<name>`. They are small pointers. A profile has one for its main part, its **head**,
   and one for each of its other parts, such as settings, photos and files, app code and the wallet. The head names the
   **header**, the header names the latest **manifest**, and the manifest lists the chunks. A second ref, for the 12
   recovery words, names the same header. The ref of another part names its manifest directly, or a header of its own
   after a passphrase change, a recovery or a tie to the phone; the wallet's ref names the encrypted wallet. A few refs
   hold their data themselves, such as the zip file of a copy made for the browser ([data-export.md](data-export.md)),
   which is encrypted as well.

**The header is readable.** It is JSON, and only the secrets in it are encrypted. Whoever holds a copy of the store can
read which kinds of keys open the profile, the save count, the last save time and the list of kept earlier versions
([recovery.md](recovery.md), “Vault header”).

**The name of a ref** is a hex string made from the profile name **and** the passphrase through Argon2id, so the store
cannot list profiles by name ([kdf-refs.md](kdf-refs.md)). The ref for the 12 recovery words is made from the name and
those words. Three limits:

- A store can still test a guessed name and passphrase, at the cost of one Argon2id run per guess.
- A profile made before July 2026 had its head at a plain SHA-256 of the name and the passphrase. The next save moves
  the head and leaves an empty object at the old name (`putHeadSingleGuarded`). While an object is there, a guess for
  that profile can be tested without the cost of Argon2id.
- A data export made by a release older than 0.5.45 was stored under the profile's name in clear
  ([threat-model.md](threat-model.md) §2).

The agent (`core/agent`) reaches a store in one of three ways:

| Store | How the agent reads and writes `blob/<hash>` and `ref/<name>` |
|---|---|
| Managed ("nowhere store") | The phone holds no store credentials. The gateway gives it short-lived signed URLs, one per object, and the phone moves the bytes straight to and from the object store. Reading is free; a write needs a lease on that object |
| Self-hosted | Any S3-compatible object store. The phone keeps the endpoint, the bucket and the access keys that the owner typed in, and talks to the store directly |
| Test store | Plain HTTP: `POST /blob`, `GET /blob/<hash>`, `GET` and `PUT /ref/<name>`. Only the test suites use it |

Pointing a phone at another store is a change of settings, not of code. It does not move a profile's data.

## What can be the store

| Option | What | Trade-off | State |
|---|---|---|---|
| **Managed object store** *(recommended on the setup screen)* | our S3-compatible object store, behind our gateway | reachable anywhere, nothing to run; a provider exists and sees what the table under "Threat model" says | built |
| **User-controlled** | an S3-compatible bucket that the person rents, or a server of their own, such as MinIO | full control; the person sees to it that it is reachable, and pays its provider if there is one | built |
| **Decentralized** *(ethos stretch)* | **IPFS** for the blobs, whose names are content hashes already, and a small signed pointer for the head | no single provider; peer-to-peer from a phone (NAT, battery) and the mutable head are hard | not built |

A phone uses **one store at a time**. Copying a profile to several stores at once, to fetch from whichever answers
first, was an early idea. It was retired on 2026-10-22 (#60, dn-1109 #12): one store is the design.

In the managed store every object has a lease, and the gateway may delete what has not been renewed for longer than the
lease and its grace time. The phone renews the leases of everything that a profile refers to: during a session when a
renewal is due (`maybePayRent`, `core/agent/main.go`), and at a log off that saved (`renewAtSignOut`,
`core/agent/logout_renew.go`).

## Design point 1 — the mutable head (the only hard part)

A blob proves itself, because its name is its hash. The pointer to the latest state is mutable, so it needs two
protections that a blob does not:

- **Signed updates (built).** Every save signs the header under a key from the profile's data key (`signVault`). A
  sign-in refuses a signed header that does not verify, so a store cannot forge a head or change a signed one. The
  limit: a header with no signature at all is still accepted, for profiles older than signing. So a store could strip
  the signature and change the header's readable fields. The data itself stays encrypted and authenticated.
- **Rollback protection (built, off by default).** Each header carries a version number that only grows. The phone could
  remember the highest one it saw and refuse an older one (`checkRollback`). That would leave a lasting record on the
  phone of every profile that signed in there, so it is off. A store can therefore serve an **older** head without the
  phone noticing.

## Design point 2 — availability is critical

The phone keeps no lasting copy of a profile, so the store holds the only one. What follows from that:

- **No connection at a sign-in.** The person gets an empty session that stays on this phone. Once the phone is online
  again, a notice offers "Load my saved data": if the name has saved data, the empty session ends and the profile is
  loaded.
- **The data does not load.** The gate offers to try again, or to restore the last good version
  ([snapshot-history.md](snapshot-history.md)).
- **Power-off.** Nothing runs at a power-off, so what changed since the last save is lost. A session is saved about
  every 15 minutes by default (`syncLoop`, `core/agent/main.go`), at "Back up now" and at log off. A profile can limit
  the timed saves to Wi-Fi or turn them off.
- An **encrypted cache** of the last state on the phone, so that a sign-in without a connection still shows something,
  is an idea and not built.

This is the main reason why the default is a managed object store and not a peer-to-peer network.

## Design point 3 — metadata / traffic analysis

Encryption hides *contents*, not *shape*. A store, or someone who watches the network, still sees blob **sizes**,
**counts** and **access timing**, which can hint at the apps in a profile. What there is against it:

- **Padding, half built.** Chunks and manifests are to be padded to fixed steps, so that their sizes say less. Decided
  2026-11-02 (h54 #2). **The reader is built (NWP-20261124-22), the writer is not:** the agent reads the format below,
  and nothing in the seal writes version 3 yet. The writer is slice (b), behind its flag, after a release carrying this
  reader has reached every phone.
  - A **version-3 chunk** is `seal(key, zstd(chunk) || 0x80 || 0x00*k)`, k >= 0. The writer chooses k so the
    stored object length (`len(payload) + 28`, the GCM nonce and tag) is a multiple of 256 KiB. The 0x80 marks
    where the pad starts: a zstd frame can end in 0x00 bytes (its checksum), so zeros alone are not a boundary.
  - A **version-3 manifest** is `seal(dk, cdcMagic || JSON || 0x20*n)`. The writer chooses n so the plaintext
    length is a power of two. `json.Unmarshal` already ignores the trailing spaces, so a padded manifest reads
    with no code change.
  - A manifest that mixes padded and unpadded chunks is to be labelled **version 2** (decided 2026-11-06, h60 #20).
  - **Heads are not padded.**
  - Read rules (`unpackChunk`, `core/agent/main.go`; `unpadChunk`, `core/agent/chunk_pad.go`):
    (a) version >= 3: strip the pad (trailing 0x00 bytes, then exactly one 0x80; no 0x80 is an error), then
    zstd; either failing is the error. (b) version 2: zstd as before; ONLY when zstd refuses the bytes, strip a
    pad and try zstd again, and return the ORIGINAL zstd error if that also fails. A V2 chunk that decodes is
    never unpadded. (c) below 2: raw; a V1 chunk is never stripped.
  - Why rule (b): a seal carries old chunk hashes across manifest versions with no version check (deferred
    files, the `Ess` carry, the content cache). Once the writer is on, a phone that has only this reader and
    seals over a padded version-3 head writes those padded chunk hashes into its new V2 manifest. A reader
    keyed strictly on the version would then fail them.
- **Access order.** A sign-in fetches every chunk it needs, whatever the person opens first. Large photos and videos can
  stay in the store until they are opened ([on-demand-media.md](on-demand-media.md)), so the store sees when their
  chunks are read.
- **Cover traffic** (decoy fetches) is not built.

## Threat model — what the store can and cannot do

| The store **cannot** | The store **can** |
|---|---|
| read your data (it is encrypted on the phone), unless it guesses a weak passphrase offline | see the sizes and the number of the objects, the times, and the IP address of each request |
| list profiles by name (refs are derived; except an older release's data export, above) | read a profile's header: the kinds of keys, the save count, the last save time, the kept versions |
| forge or change a signed head *(an unsigned one is still accepted, see above)* | withhold data or go down |
| change a chunk undetected (its name is its hash) | serve an older head *(the check for it is off by default, see above)* |

Net: **confidentiality and integrity rest on the phone and the math, not on trust in the store.** The store is trusted
for **availability**, and for serving the newest head.

## What is built

- **S3 backend** in the agent (`minio-go`), for a self-hosted store. The managed store goes through the gateway's signed
  URLs instead, with the same objects.
- **Signed heads**, and the rollback check that is off by default (Design point 1).
- **Delta saves.** `cdcSplit` cuts the data into chunks by content, about 1 MiB on average and at most 4 MiB, and a save
  uploads only the chunks that the store does not have. This is what makes saving every few minutes affordable.
- **Saves during a session** (Design point 2).
- **Kept versions.** The header lists earlier manifests, and the apps' own data can go back to one of them. Photos,
  files and the other parts stay at their latest save ([snapshot-history.md](snapshot-history.md)).

## Open items

- [ ] Encrypt the header as well. *(Its format is in the code, `core/agent/sealed_heads.go`, `NWP-20261224-47`; nothing
      writes it yet.)*
- [ ] Size-bucket/pad chunks. *(The pad reader is built, NWP-20261124-22; the writer is not.)*
- [ ] (stretch) IPFS blob backend + signed-ref/IPNS head for the decentralized story.
- [ ] Encrypted warm cache for a sign-in without a connection.
