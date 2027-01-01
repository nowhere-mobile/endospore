# husky — Google Pixel 8 Pro

`husky` is the device-tree **codename** for the Pixel 8 Pro (Google's name; used by GrapheneOS + the build:
`lunch husky-cur-user`, `vendor/google_devices/husky`, `os-husky`, `generate-release.sh husky`). This
dir is the **device tier** (see AGENTS.md "Repository layout") under the Endospore (GrapheneOS) edition —
only the bits hardcoded to *this* device:

- `support-end` — the last month of GrapheneOS's full support for the 8 Pro; `build-device.sh` builds no image past it.
- `vendor/etc/os-ref` — `os-husky`, the per-device OTA payload ref.
- `vendor/dex2oat-husky.mk` — pins the compiling of an app at its install (`dex2oat`) to the four little cores.
- `vendor/etc/default-home` — the page-2 app list `seed_home()` injects into a fresh profile's `launcher.db`.
- `vendor/overlay/…/default_workspace_5x5.xml` — the home layout (dock-only; page 2 comes from the seed).
- `vendor/overlay/packages/apps/Settings/…` — the boot-brand image and the `FallbackHome` window that shows it.
- `patches/launcher3-*.sh` — per-device Launcher3 source patches.

## ⚠ This tier was scaffolded by copying `lynx/`, and the copy has NOT been reviewed for this screen

`os-ref`, `support-end`, `dex2oat-husky.mk`, this README and one patch's header comment are husky's own. Every other file
is still the `lynx` (Pixel 7a) one, byte for byte, and no record says that the display-dependent parts were looked at on
a Pixel 8 Pro:

- `patches/launcher3-grid.sh` reasons explicitly about *lynx's* dimensions — "lynx satisfies BOTH the 4x5
  'Pixel 2021' and the 5x5 'Large Phone' display-options … so FORCE the 5x5 grid" — and shrinks the home icon
  56 → 54 for that screen. It does not pin a grid. It removes the grids that win over 5×5 on lynx (from GrapheneOS
  `2026110100` on, the whole list of stock Pixel grids). Which grid a Pixel 8 Pro then picks, and whether 5×5 with a
  smaller icon suits its larger screen, is not recorded.
- `default_workspace_5x5.xml` is dock-only, so it is the least screen-sensitive of the three; it is still a
  5×5 layout inherited from a smaller phone.

**Check the home on the first boot of a fresh profile** — grid columns, dock capacity, icon size, and that
page 2 renders from `default-home`. If the grid is wrong, that patch is where to look first, and the fix
belongs here rather than at the edition level.

## What the device is for

`husky` is the **release canary**: a release is published to it alone first, and to the other phones only after its smoke
test has passed (`docs/product-decisions.md`, 2026-10-30, and again since 2026-12-07; `docs/release-runbook.md` §5). It
runs the `user` build, which `build-device.sh` makes by default for every device except lynx:

```
bash editions/endospore/build/build-device.sh husky <build-number>
```

`husky` was brought up as a **second adb-visible handset** (2026-09-08), because a fault that spans two handsets cannot
be read with only one side visible. For such a run build it with `VARIANT=userdebug` and an `OUT_DIR` of its own: the
default, `out-husky`, holds the `user` build. A `--release` pass refuses any build but `user`.

`device/google/shusky` is **not** in the checkout and is not needed: the build consumes the adevtool-generated
`vendor/google_devices/husky`, beside the `shusky-kernels` prebuilts.
