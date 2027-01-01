# Nowhere — Roaming boundaries (what roams, what can't)

Status: describes the phone as built, in both editions. Where something was measured on one phone only, or has not been
seen working on a phone, the text says so.

Nowhere's promise is "your data roams; a powered-off device holds none of your profile's data in readable form"
(what stays: [threat-model.md](threat-model.md) §2). This note draws the line
precisely: **Nowhere roams data; it cannot roam hardware-rooted trust.** That boundary isn't a bug to
fix — it's two security models colliding — so it's written down once, clearly, instead of rediscovered
every time someone asks "but does *my* app work?" A third class sits on the *roams* side of that line
and is the one that surprises people: a sign-in held in the app's own data, which roams because it is
data, whether or not anyone meant it to (layer 3).

## The three layers

### 1. Roamable — "your stuff" (the ~90%)
Anything that is just *data on the device* roams cleanly: sealed into the content-addressed store on a
save, restored at a sign-in, and erased from the phone at log off, or at the next boot after a power-off.
- Messages (SMS/MMS), call log, contacts — they live in system content providers
  (`com.android.providers.telephony` → `mmssms.db`; `com.android.providers.contacts` →
  `calllog.db`, `contacts2.db`). A call, SMS or MMS that arrives while you are NOT signed in roams too, by
  sealed delivery: on a SIM bound to your profile the gate seals it to your profile's public telephony key and
  your next login inserts it into those same providers (`core/agent/telephony_inbox.go`, and `TelIngest` in the
  chooser). The sealed copy waits in RAM, so a reboot first loses it.
- Files, photos, downloads, notes, and an app's OWN in-app settings (they live in its app data).
- Most app data, under `/data/user/N/<pkg>` and `/data/user_de/N/<pkg>`. An app's caches are not saved.
- What the OS keeps ABOUT an app, in part.
  - These roam: the permissions you granted or declined, five special accesses (all files, display over other apps,
    change system settings, install unknown apps, usage access), the network switch, and the choice of unrestricted
    battery use (`capturePerms`, `PermDeclines`, `DozeAppsMirror`).
  - GrapheneOS's hardening switches on `Settings > Apps > <app>`, such as exploit-protection compatibility mode, are
    recorded at log off and applied again at the next sign-in on Endospore (`GosState`; every Endospore build applies
    `gos-chooser-grant.sh`). No phone has shown it working yet, so treat them as reset at every sign-in until one does.
  - Storage Scopes and Contact Scopes do not roam ([gos-package-state-roam.md](gos-package-state-roam.md)).
- The call relay's profile side. The relay is to let a call to the SIM in one phone ring the profile's other phones. The
  profile's relay keypair, the list of the SIMs that it relays, the address at which its phones are rung and the list of
  phones that shall not ring are sealed in the profile's header (`sealRelay`, `core/agent/relay_pair.go`), so they roam
  with the profile. The profile's switch for a SIM is drawn only on the phone that holds the SIM, and a change of it is
  written to the store at once (`handleRelayPair`, `handleRelayOff`). The pairing, the ring and the signals that answer
  and end a call are built. Carrying the call's sound is not. The relay is off by default (`NOWHERE_CALL_RELAY`); on a
  beta image the phone's owner can turn it on in Owner settings.

The mechanism is the **per-user model**: every session is an Android user of its own, and what roams is that user's
data, which contains the providers and every app's data. Android keeps the users apart and runs the providers and the
apps. Nowhere seals and restores the data, and removes the user at log off.

### 2. NOT roamable — device-bound trust (the ~10%)
A whole class of apps *deliberately* anchor themselves to the physical device, for security. These do
not roam to another phone, by design:
- **Android Keystore keys.** The phone's secure hardware (TEE or StrongBox) wraps each key, and only that hardware can
  use it. Nowhere carries the wrapped key with the app's data ([framework-patches.md](framework-patches.md),
  `keystore-roam.sh`):
  - On the SAME phone an app's keys come back at the next sign-in. Keys that need the screen lock, a fingerprint or an
    unlocked phone are not carried. Keys bound to the screen lock or a fingerprint are also deleted when a cold-locked
    session is resumed (seen on a Pixel 10, build `2026092405`, 2026-09-25).
  - On ANOTHER phone the keys do not come back: the import refuses a set of keys that was made on a different phone. An
    app that keeps its sign-in behind such a key then asks for a new sign-in (seen on a Pixel 10, release 0.5.61,
    2026-11-24, after the profile had been used on a Pixel 7a).
- **Device attestation (Play Integrity)** — proves "genuine, unmodified device"; banking and payment apps may ask for
  it. On Endospore, sandboxed Google Play passes basic integrity, and an app that demands strong attestation refuses.
  The Diaspore preview has an unlocked bootloader and no Google Play services, so a Play Integrity check fails there.
  Neither depends on roaming.
- **Server-side device registration** — apps that bind your account to one device (WhatsApp, Signal):
  moving the data to a new device triggers re-verification (an SMS code), and rapid device-hopping
  trips anti-fraud.
- **DRM** — the licenses are bound to the phone's own device keys, so they are not expected to work on ANOTHER phone.
  - On the SAME phone they roam by design. Android keeps an app's offline licenses and its DRM certificates not in the
    app's data but in one store for the whole phone (`/data/vendor/mediadrm`). Since 0.5.63 they are sealed with the
    profile, wiped from the phone at every sign-out and laid back at the next sign-in. This has not been seen on a phone
    yet. A streaming app may still ask for a new download for reasons of its own.
  - The level: on a Pixel 7a with an unlocked bootloader the platform reports Widevine L1 (Endospore build `2026111001`,
    2026-11-10). A phone locked under our key, and Diaspore, have not been measured.
- **The SIM side of the call relay** (`/data/nowhere/relay-pairs`): a setting of the phone that holds the SIM, like
  `bindings.conf`. It never roams. It holds that phone's own device key for each pairing, and it is deleted with the
  binding, with the profile, or when the profile's switch for the SIM is turned off
  ([threat-model.md](threat-model.md) §2).

### 3. Roams whether you want it to or not — a session that is ordinary app data
A login or session token that an app keeps in its own CE app data — cookies, WebView IndexedDB /
leveldb, localStorage, SharedPreferences, a token file — is pure data. It is sealed and restored with
the rest of the app's data, so the app comes back **signed in**. It is neither device-bound (layer 2:
nothing ties it to the chip, so it survives a new Android user) nor optional: there is no per-app
"sign me out" control, because no predicate can tell from outside which bytes are the session
(decided 2026-08-30: *"drop the switch, always carry"*).
The only ways not to carry it are to sign out inside the app before logging off, or to set the app's
roaming mode to Off, which drops ALL of its data (`loadDropList` → `dropPkgForRel`,
`core/agent/incremental_seal.go`) — settings and content along with the session.

⚠ **A string scan cannot prove such a session absent.** WebView IndexedDB is a leveldb, and leveldb
compresses its tables, so `grep`/`strings` over the app's files reads nothing in them. A sweep that
finds no token is evidence of nothing; see *How to answer "does app X stay signed in across a roam"*
below.

**Worked example — Coach USA (`com.orbit_user_app`), frankel (Pixel 10), build 2026082001, 2026-08-20**
(`NWP-20260820-02`): a React Native + WebView app, Play-installed. It roamed and came back signed in
(the restored Cookies / localStorage / sessionStorage / AsyncStorage were md5-identical to what was
sealed). A sweep of all 72 non-cache files of its data found no credential anywhere a string scan can
see: cookies were consent/analytics only, localStorage empty, sessionStorage analytics only,
AsyncStorage just `fcmToken`/`isFirstTime`, the 8 `shared_prefs` files all Firebase/GMS plumbing, no
EncryptedSharedPreferences, and no Keystore entry — while the app was signed in the whole time. A
sign-out differential placed the session in the WebView **IndexedDB** for `https_www.coachusa.com`:
signing out in-app made that leveldb's `LOG` record its own manual compaction (1374 B → 28 keys /
658 B), while Cookies and AsyncStorage stayed byte-identical. ⚠ That attribution is
**correlational**, not subtractive: the store that changed at sign-out was IndexedDB, but no run
deleted IndexedDB alone and watched the session go.

This layer does not depend on the Keystore carry of layer 2. An app whose session also needs a Keystore key depends on
that carry as well (see the Authenticators / passkeys row below). This app had no Keystore key at all, so its session
came back on app data alone.

## Worked examples
| App / data | Roams? | Why |
|---|---|---|
| SMS / call log / contacts | **Yes** | Provider databases — pure data (per-user model). |
| Calls / SMS / MMS that arrive at the gate while you are signed out | **Yes, on a SIM bound to your profile** | Sealed to your profile's public telephony key at the gate and delivered into your providers at your next login (`core/agent/telephony_inbox.go`); held in RAM, so lost if the phone reboots first. On an unbound SIM they go to the device owner's inbox instead (`core/agent/telephony_owner.go`). |
| Files, photos, notes, an app's own in-app settings | **Yes** | Pure data, inside the app's own storage. |
| `Settings > Apps > <app>`: permissions, special accesses, network, battery | **Yes** | Recorded in the session and applied again at the next sign-in (layer 1). |
| `Settings > Apps > <app>`: GrapheneOS's hardening switches | **Not yet** — DECIDED 2026-08-21 they must | They are state of the Android user, and every sign-in makes a new user. The carry is built on Endospore and in every release since 0.5.8, but no phone has shown it working. Storage Scopes and Contact Scopes do not roam. The permissions beside them do, which makes the screen look like it all roams. |
| Most app data (games, readers…) | **Mostly** | It is the app's own data. Its Keystore keys come with it on the same phone, except keys bound to the screen lock or a fingerprint (layer 2). |
| WebView / web-session logins (e.g. Coach USA, `com.orbit_user_app`) | **Yes — whether you want it or not** | The session is ordinary app data (cookies, WebView IndexedDB/leveldb, localStorage), so it roams with the app (layer 3). Only an in-app sign-out before logoff, or roaming mode Off (which drops all the app's data), stops it. A `grep`/`strings` sweep cannot see it in a compressed leveldb; answer with the sign-out differential below. |
| WhatsApp / Signal | **Data yes; the login belongs to one phone** | Chats roam (file-encrypted DB); registration is device-bound → re-verify on another phone. |
| Banking / payments | **Might not work** | On Endospore five mainstream US banking apps are maintainer-reported working with sandboxed Google Play (2026-10-16; phone, build and compatibility-mode setting not recorded). An app that demands strong attestation refuses (layer 2). Whether those five stay signed in across a sign-out is not measured. The one app tested for that, a managed work app, does not, and the cause is open. A bank's own device binding may see a new device at each sign-in. |
| Netflix (HD), other DRM | **DRM video may be limited to SD.** An offline download: by design yes on the same phone, no on another | The licenses are bound to the phone. They roam with the profile since 0.5.63, which has not been seen on a phone yet (layer 2). HD in a real streaming app is not measured: the app picks its level, and HD also depends on the service's own device list. |
| Authenticators / passkeys | **Mostly on the same phone.** On another phone an app's keys do not come back | An app's Keystore keys come back with its data on the same phone, except keys bound to the screen lock or a fingerprint (layer 2). So an app's fingerprint unlock does not survive a sign-out or the resume of a cold-locked session. A TOTP app such as Aegis keeps its seeds in its own data, which roams; whether they open on a second phone is not tested. Synced passkeys are not tested either. |

## How to answer "does app X stay signed in across a roam"
Answer it by **measurement on a device, with a sign-out differential** — not by reading the app's
files for something that looks like a token.

1. Sign in to the app. As root, capture **every** store under the app's data dirs (`/data/user/<N>/<pkg>`
   and `/data/user_de/<N>/<pkg>`): `shared_prefs/`, `databases/`, `files/`, and the WebView tree
   (`app_webview/…`: Cookies, Local Storage, Session Storage, IndexedDB). Record a hash of each file and
   keep a copy.
2. Sign out **inside the app**, by its own control.
3. Capture the same stores again the same way.
4. Diff the two captures file by file. The files that changed at sign-out are where the session lives;
   files that stayed byte-identical are not carrying it.
5. For every leveldb (IndexedDB, Local Storage), read its `LOG` file: leveldb writes its own compactions
   there, and a compaction logged at the moment of sign-out names the store that dropped the session —
   in `com.orbit_user_app` it was the only store that moved.
6. Say how strong the answer is. A differential is correlational: it shows which store changed, not that
   the session lived only there. To make it subtractive, delete that one store on a signed-in copy and
   confirm the app comes up signed out.

Whether the app comes back signed in at all is then an ordinary roam (log off, log back in, open it). If
it does and step 4 points only at app data, the app is layer 3; if it does not, look at layer 2 (a
Keystore key, attestation, server-side device binding).

⚠ **`grep`/`strings` sweeps are blind to compressed stores.** A leveldb table is compressed, so a sweep
that finds no token there has not looked. This is the #39 lesson — *assert the value, not the marker*:
an instrument that looks authoritative and silently reads nothing proves nothing. The sweep of
`com.orbit_user_app`'s 72 files found no credential while the app was signed in.

## Design stance
- Nowhere **owns the data + privacy story**: messages, contacts, files, settings, most apps, and what stays on the
  phone afterwards. At log off your SMS history is erased from the device; after a power-off
  without a log off it stays only as ciphertext, until the next boot erases it. (Android's own SMS store on user 0 can
  keep the parts of an incomplete text for longer: [telephony-owner-mode.md](telephony-owner-mode.md).)
- Nowhere is **honest about the boundary**: device-anchored trust (banking, DRM, attestation, the
  WhatsApp/Signal login handshake) re-attests or re-registers per device. We don't pretend to defeat
  attestation — that's a different, adversarial problem.
- Nowhere is equally honest about the other side of it: a session an app keeps in its own data roams
  with that data (layer 3), and we do not offer a per-app sign-out we cannot deliver.
- Framing: **roamable data is your life; device-bound trust is the stuff someone deliberately nailed
  down.** Nowhere moves the first and is upfront about the second.

## Implications for the build
- The **per-user model** carries the roaming of SMS, contacts and app data, and it makes log off simple: the session's
  Android user is removed.
- **Volume**: app data can be GBs. The working copy is on the phone's own encrypted disk, not in RAM, and a save uploads
  only the chunks that changed ([storage.md](storage.md)). Large photos and videos can stay in the store until they are
  opened ([on-demand-media.md](on-demand-media.md)).
- For device-bound apps the realistic UX is: the data is there, but the app re-registers/re-attests on
  first use per device. Set that expectation rather than promising seamlessness.
