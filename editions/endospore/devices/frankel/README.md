# frankel — Google Pixel 10

`frankel` is the device-tree **codename** for the Pixel 10 (Google's name; used by GrapheneOS + the build:
`lunch frankel-cur-user`, `vendor/google_devices/frankel`, `os-frankel`, `generate-release.sh frankel`).
It is on the `laguna` platform, alongside `blazer` and `mustang`. This dir is the **device tier** (see
AGENTS.md "Repository layout") under the Endospore (GrapheneOS) edition — only the bits hardcoded to *this*
device:

- `support-end` — the last month of GrapheneOS's full support for the 10; `build-device.sh` builds no image past it.
- `vendor/etc/os-ref` — `os-frankel`, the per-device OTA payload ref.
- `vendor/etc/default-home` — the page-2 home seed. **Required**: endospore.mk copies it to
  `/system/etc/nowhere/default-home`, so a device without this file fails the build with
  "missing and no known rule to make it" — which is exactly how the first frankel build broke
  (DIA-20260805-04).
- `vendor/overlay/...` — Launcher3 default workspace + the Settings boot-brand overlay.
- `patches/` — the Launcher3 source patches applied to the tree per build.

Identical to stallion's delta apart from `os-ref`, `support-end`, this README and one patch's header comment; the two
devices share a grid and app set.

## Bring-up (what a NEW device needs beyond this dir)

The whole checklist is in docs/device-onboarding.md. For the build:

1. `vendor/adevtool/bin/run generate-all -d <device>` — generates `vendor/google_devices/<device>`, without
   which there is no product to lunch. Needs Node 24.
2. The device's signing keys: this repository's `editions/endospore/build/gen-keys.sh <device>`, run from the root of
   the GrapheneOS tree. On a host with a keys home it makes them there and not in the tree. Then `script/encrypt-keys`
   on the keys home's `<device>` directory (`docs/release-runbook.md` §1b, §10).
3. This directory.
4. A catalog entry + `Available: true` in `nowhere-cloud/internal/installer` (and `DisplayOrder`).
