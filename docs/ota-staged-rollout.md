# Nowhere — staged OTA rollout: the canary first, then the fleet (#83)

An Endospore release goes to one model first, the canary. Every other model gets it only after the canary has passed
a smoke test. This document says how that order is enforced, what the publish script refuses, and what is left of the
older idea, the update ring. The channel itself is in [ota-channel.md](ota-channel.md). The whole release, step by
step, is in `docs/release-runbook.md`.

The scripts are in `editions/endospore/build/`: `e4-ota-publish.sh`, `e4-ota-promote.sh` and `canary-guard.sh`.

## What a phone asks for

For each device codename `<dev>` (`lynx`, `husky`, ...) two things in the store decide what is offered and installed:

| What | Store ref | What reads it |
|---|---|---|
| The version marker | `ota/<dev>/version` | the agent's update check (`otaCheck` in `core/agent/main.go`) |
| The payload: a signed A/B update, stored as content-addressed chunks | `os-<dev>` | the update worker, `nowhere_otad.sh`, when an install starts |

- A phone is offered an update only when the marker names a higher version than the one in its own image.
- The agent keeps the answer and renews it about every 15 minutes, so the first look after a publish can still show
  the old one.
- The worker downloads only the chunks the phone does not already hold. `update_engine` writes the update into the
  slot that is not running, and the phone restarts into it.
- **There is one payload per device, not one per release.** The worker installs whatever `os-<dev>` holds. It does
  not compare it with the version that was offered. So a publish replaces what every phone of that model downloads,
  and moving a marker back does not bring an older payload back.

Most of the rules below follow from that last point.

## The canary goes first

1. The release is published for the canary, on its ordinary marker. The canary is `husky`, the Pixel 8 Pro
   (`CANARY_DEVICES` in `canary-guard.sh`).
2. The canary installs it and is put through the smoke test, on a test profile. A large profile signs in; its restore
   and its automatic app installs finish; its settings apply (an idle lock of "Never", the time zone); the phone
   locks, resumes, signs out and saves. The update itself, applied over the release before it, is part of the test.
3. When the test has passed, `editions/endospore/canary-pass/<version>` is written in the checkout that publishes. It
   is exactly three lines: the canary, its build number, and the day the test passed.
4. Every other model is published from the same checkout. The pass file is committed with the version bump that
   follows each release.

```bash
# 1. The canary. <release-dir> holds what the signing step wrote for that model.
editions/endospore/build/e4-ota-publish.sh --device husky \
    <release-dir>/husky-ota_update-2026122403.zip 0.5.67 <store.conf>

# 2. The smoke test passes on husky. editions/endospore/canary-pass/0.5.67 is written:
#      canary husky
#      build 2026122403
#      smoke pass 2026-12-24

# 3. Each other model.
editions/endospore/build/e4-ota-publish.sh --device lynx \
    <release-dir>/lynx-ota_update-2026122403.zip 0.5.67 <store.conf>
```

`e4-ota-publish.sh` and `e4-ota-promote.sh` both run `canary-guard.sh` before they write anything to the store. A model
that is not the canary is refused while the pass file is missing. `--without-canary` is the only way past a missing
file, and the guard logs it. A pass file that is not exactly those three lines is refused with or without that flag.

Why (decided 2026-10-30, in this form 2026-11-04): release 0.5.49 reached every model with two faults that one sign-in
on one phone would have shown. A fault that only another model's hardware shows can still get through; that risk is
accepted.

## What the publish script refuses

All of this is checked before the payload is pushed:

- **No `--device`.** There is no default, because a wrong guess offers one model's image to the phones of another.
- **A model with no canary pass**, and a model past GrapheneOS's full support (`support-guard.sh`).
- **A version that is not the one inside the image**, which is read from `<dev>-target_files.zip` beside the update.
  A higher marker would offer the same update for ever; a lower one would never be offered.
- **Missing or wrong release notes:** none for this version; notes that are not valid, or not the ones inside the
  image; or a release before this one whose notes were never published (`--first-notes` is for the release that starts
  the series; a model's first update starts its own series without it).
- **A signed manifest that fails the check a phone makes**, or none at all for a release marked as mandatory.
- **A marker that cannot be read, or that already names a higher version.** `--force` allows the second, never the
  first.
- **An agent binary known to be older than its source.**

The writes come in a fixed order: the payload, the notes, the signed release data (is the update mandatory, by when,
and why), and the marker last. A phone that sees the new marker finds everything else in place.

## Rings: a marker that no phone follows

`--ring <name>` (or `--beta`) writes `ota/<dev>/version-<name>` instead of the ordinary marker. No phone reads such a
marker by itself. The agent reads `ota/<dev>/version`, and no setting puts a phone on a ring.

The device ring was retired by decision on 2026-10-20. Every release image carries the same store settings, so with a
ring in them every phone would have followed the beta marker and none the ordinary one. A rollout by ring waits until
there is a production fleet, and the ring then gets a setting of its own.

What the scripts still do with a ring:

- **A ring publish needs `--stable-current`.** It pushes the same `os-<dev>` that every phone of the model downloads.
  A phone that is still behind the ordinary marker would be offered the older version and would install this build.
  With the flag the operator states that every phone already runs the current release. Without it the script refuses.
- **`e4-ota-promote.sh <store.conf> --device <dev> --from beta --to stable`** copies one marker to another and uploads
  nothing. It runs the canary guard for the version it copies, asks before it writes, refuses a move that is not
  forward unless `--force` is given, and reads the marker back afterwards.
- **A check by hand** is possible on a development build: the agent's `ota-check s3`, run as root with the phone's
  store settings exported and `NOWHERE_OTA_VERSION_REF=ota/<dev>/version-beta`, answers for that marker. It installs
  nothing.
- **A signed release build** starts by reading the old `version-beta` markers too (`ota-field-guard.sh`), so a new
  version is above every marker the store still holds.

## When a release is bad

- **Before the other models are published**, only phones of the canary model are offered it. The test phone's previous
  factory image is kept, so it is one reflash away from the release before.
- **After that, the way out is forward:** a fixed build with a higher version, canary first.
- **Moving the marker back is not a way back.** `os-<dev>` still holds the bad build, so a phone further behind would
  be offered the older version and install the bad one. Publishing the older release again with `--force` puts back
  both its payload and its marker. That helps only the phones that have not updated: a phone already on the bad
  release is offered nothing older, and `update_engine` refuses a build older than the one that is running.

## Open work

The rows are in `docs/backlog.md`:

- *"The OS payload ref `os-<dev>` is one head for every ring and every release, so a beta publish replaces what stable
  phones download and a marker rollback serves the newer build"*. Decided 2026-10-20: each release gets a payload of
  its own under `os/<dev>/`. The layout is designed first.
- *"THE BETA OTA RING IS A DOWNGRADE TRAP ..."*: old `version-beta` markers are still in the store.
