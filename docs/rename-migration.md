# Nowhere — package rename is a device-owner migration

Status: the rename is done and the detection below is built · written 2026-06-23 · pairs with the provisioning
(`core/vendor-common/bin/nowhere_provision.sh`).

The chooser is the Android **Device Owner** (DO). The DO is **bound to the package name**, so renaming the
chooser package (the `com.diaspore.chooser` → `com.nowhere.chooser` rename) is a **breaking change for any
device already provisioned under the old name** — it cannot be fixed by a reflash; it needs a **factory
reset**. This doc records why, the migration, and the policy that follows.

## Why a rename breaks an already-provisioned device

- Android allows **exactly one Device Owner**, settable only on an **unprovisioned** device. Ownership can be
  handed to another package (`transferOwnership`), but only the current owner app can do it, and after the
  reflash that app is gone.
- The DO record lives in **`/data/system/device_owner_2.xml`** (its `package` is `com.diaspore.chooser`).
  A **system-only reflash does not touch `/data`**, so after flashing a `com.nowhere` build:
  - `/data/system/device_owner_2.xml` **still names `com.diaspore.chooser`** (a package that no longer
    exists in the new image);
  - `dpm set-device-owner com.nowhere.chooser/.AdminReceiver` **fails** ("already a device owner"), so first-boot
    provisioning does not try it and logs why ("Provisioning aid" below);
  - `owner_ok()` (which matches `com.nowhere.chooser`) stays false → the gate **never kiosks**, the device
    is stuck as a non-Lock-Task gate.
- The stale DO **cannot be cleared from outside** the owning app: `clearDeviceOwnerApp()` can only be called
  *by* the DO app — and that app (`com.diaspore.chooser`) is gone. So there is **no in-place fix**.

## The migration: factory reset (user data is safe, except a profile tied to this phone)

For a device provisioned under the old name, the only path is a **factory reset**, which wipes `/data`
(including the stale DO record).

⚠ **First look at every profile that is tied to this phone.** The reset deletes the security-chip key that such a
profile needs. Untie it before the reset, while the old build still runs, or be sure its 12-word recovery code is at
hand. Without either, no one can open it again. (Two exceptions: a second phone that was added to the profile still
opens it, and a security key that was enrolled still opens its main app data, together with the passphrase.)

Then:

1. Factory reset → `/data` wiped → first boot.
2. `nowhere_provision.sh` (fresh `/data`, no marker) runs `dpm set-device-owner com.nowhere.chooser` →
   **succeeds** (no existing DO) → the gate kiosks normally.
3. Re-enter **Wi-Fi** + the **store config** at the gate (the first-run setup, or Owner settings → Store settings),
   or re-provision `/data/nowhere/nowhere.conf`.
4. Set the **owner passphrase** again and bind the SIMs again.
5. Each user **logs in** → their vault **roams back** from the store.

### What is lost vs. safe

| Survives the reset? | Item | Notes |
|---|---|---|
| ✅ **Safe** | **User data**, except of a profile tied to this phone | It lives in the client-encrypted store, not on the device — logging in roams it back. This is the amnesiac model working *for* us. |
| ⚠ **Lost without the 12 words** | A profile **tied to this phone** | The reset deletes the security-chip key it needs; from then on only its 12-word recovery code opens it. Untie it before the reset, or have the code at hand. |
| ❌ **Lost** | The **owner passphrase** and the **SIM bindings** | They live only on the phone. Set them again at the gate. |
| 🔁 Re-done (automatic) | Device-owner / kiosk provisioning | `nowhere_provision.sh` re-runs on the fresh `/data`. |
| 🔁 Re-done (manual) | **Store config** (`S3_ENDPOINT`/keys) | Re-enter at the gate or re-provision the conf. **Back it up before the reset** (the admin already holds it; it's never committed). |
| 🔁 Re-done (manual) | Wi-Fi | Re-enter at the gate. |

So a rename migration costs the **device's local config** (re-entered), and the user's data roams back, with one
exception: a profile tied to this phone. The reset deletes the security-chip key it needs, so untie it before the
reset, or be sure its 12-word recovery code is at hand; without either, no one can open it again.

## Policy (the important takeaway)

- **`com.nowhere.chooser` is now the permanent package id.** Do **not** rename the chooser package again
  after any real device ships — a rename is a **fleet-wide factory-reset migration**.
- The `diaspore → nowhere` rename was done in the **dev/pilot phase (FP3 only, no fielded devices)**, so its
  migration cost was effectively nil (the dev FP3 was factory-reset once and re-provisioned). This doc exists
  so the constraint is understood **before** there are devices in the wild.

## Provisioning aid (graceful detection)

`nowhere_provision.sh` now detects a **foreign device-owner** (a DO record present that is **not**
`com.nowhere.chooser`) and writes a clear, actionable line to `provision.log`
("FOREIGN device-owner present … a FACTORY RESET is required to re-provision") instead of silently burning the retry
budget. It also **skips** the (doomed) `set-device-owner` retry loop in that case. The gate stays without its kiosk
lock until the reset.

## If a rename were ever unavoidable on a real fleet (not pursued)

A factory-reset-free path would need a **transitional build** that still ships the *old* package as DO. That app
would hand the ownership to the new package (`transferOwnership`, above), or call `clearDeviceOwnerApp()` to release
it, so that a follow-up build under the new name claims the now-unowned device. The second way is fragile (a window
with no DO → no kiosk; two coordinated OTAs). Neither is needed for the one-time `diaspore → nowhere` move, so this is
**documented but not implemented**. The standing recommendation is: **don't rename**; if you must, **factory-reset
migrate**: user data roams back, except of a profile tied to that phone, which must be untied first or needs its
12-word recovery code.
