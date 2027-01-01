# Nowhere — the OS update channel

A new release of the OS reaches the phones in use as a signed update over the air. This document says where a phone
gets that update today, why an update should have a channel of its own, and what is decided about that channel, which
is not built. The order in which the models get a release, and what the publish script refuses, is in
[ota-staged-rollout.md](ota-staged-rollout.md).

<!-- backlog: OS OTA still rides the per-user data store -->

## Today: the update comes through the phone's store

A phone reads its updates from the store it is set up with, the same store that holds the encrypted profiles. For
each device codename `<dev>` (`lynx`, `husky`, ...) that store holds:

| What | Store ref | Signed |
|---|---|---|
| The version marker: the version on offer, as plain text | `ota/<dev>/version` | no |
| The payload: an A/B update, stored as content-addressed chunks | `os-<dev>` | yes, with the model's update key |
| The release notes of one version | `ota/<dev>/notes-<version>` | no |
| The release data of one version: whether the update is mandatory, its date and the reason | `ota/<dev>/release-<version>` | yes, with the release key |

1. The agent reads the marker and compares it with the version in the phone's own image (`otaCheck` in
   `core/agent/main.go`). Only a higher version is offered. The agent keeps the answer and renews it about every 15
   minutes.
2. When an install starts, the update worker (`core/vendor-common/bin/nowhere_otad.sh`) checks once more and downloads
   the payload. It fetches only the chunks the phone does not hold: `/data/nowhere/otacache` keeps the chunks of the
   last update.
3. `update_engine` checks the payload's signature against the certificate in the phone's own image and writes the
   update into the slot that is not running. This needs no unlocked bootloader and no wipe of `/data`. The phone
   then restarts into the new slot.

**An update is not secret.** Its chunks are sealed like all others in the store, but with a passphrase that stands in
the source (`nowhere-os`). What protects an update is the signature. A hostile store can hold an update back, or
announce one that does not exist, but it cannot get a build of its own installed.

Two kinds of phones get no OS updates this way:

- **A phone with no store.** It has nowhere to ask until it is set up (`no-store` in `refreshOtaCache`).
- **A phone that uses its owner's own store.** It asks that store, and no release is published there.

## Why an update should have a channel of its own

| | The user's data | An OS update |
|---|---|---|
| Belongs to | one identity: one vault per name and passphrase | every phone of one model |
| Secrecy | secret: encrypted on the phone before it is uploaded | public: anyone may read it |
| Who hosts it | the managed service, or the user in a store of their own | the vendor |
| What must hold | confidentiality: only the key holder can read it | integrity: the phone can check who signed it |

As long as both come from one store, hosting one's own data costs the OS updates, and a phone that is not set up yet
gets none.

## Decided, not built

- **The phone reads updates from a vendor endpoint that is named in its image** (decided 2026-10-24). The read is
  public and does not depend on the phone's store. So a phone that is not set up, or that uses its owner's own store,
  gets the updates too.
- **Each release has a payload of its own, under `os/<dev>/`** (decided 2026-10-20). Today a model has one payload, and
  the next publish replaces it. A payload that is neither the current nor the previous release any more is kept for 30
  days and then deleted (decided 2026-10-21).
- **The layout is designed before any of it is built** (decided 2026-10-24). The design settles whether the endpoint is
  the object store itself or a small HTTPS service in front of it, whether the seal with the public passphrase stays,
  how the publisher knows that every phone reads the new layout, and what a phone gets that is further behind than the
  payloads that are kept.
- **There is no minimum version** (decided 2026-10-20). `update_engine` refuses a payload older than the running build,
  so the marker carries no floor. Whether a phone needs a further guard against an older signed build is measured
  first, on a relocked phone with a user build.
- **There are no update rings** (decided 2026-10-20). See [ota-staged-rollout.md](ota-staged-rollout.md).

The phone's side of an update stays as it is: the signature check, the two slots, the chunked download and its cache.
What changes is the place the agent and the worker read from. The path is the same for both editions. What differs from
model to model is the codename in the refs and the key that signs the payload.

## Open work

The rows are in `docs/backlog.md`:

- *"OS OTA still rides the per-user data store — the vendor OS channel split is unbuilt, so an un-enrolled or
  self-hosting device gets no OS updates"*
- *"The OS payload's end state: a registered operator identity or an `os/<dev>/…` namespace, and whether retired
  payloads are ever deleted"*
- *"The OS payload ref `os-<dev>` is one head for every ring and every release, so a beta publish replaces what stable
  phones download and a marker rollback serves the newer build"*
