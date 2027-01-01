# Endospore E.3b — Tying a profile to one phone (StrongBox / Titan M2)

Status: built. A person can tie a profile to the secure element of a phone, so that a guessed passphrase alone does not
open a copy of the stored data. A new profile is not tied, and a tie can be undone (decided 2026-10-06). It takes a
phone with a StrongBox secure element: the Pixels that Endospore runs on have one (Titan M2), the Fairphone 3 has none.

Related pages: what a tie does to settings, photos, files and apps ([tie-scope-keys.md](tie-scope-keys.md)), what it
protects against ([threat-model.md](threat-model.md) §6), the 12 words ([recovery.md](recovery.md)), the passphrase and
the security key ([credential-tiers.md](credential-tiers.md)).

## What it is for

The main part of a profile is encrypted with a random **data key**. The profile's header in the store holds that key
several times, each time encrypted with something that can open the profile: the passphrase, the 12 recovery words, a
security key together with the passphrase, or a phone's secure element together with the passphrase. Each of these
copies is a **key slot**.

A new profile has two of them, the passphrase slot and the 12-word slot. Whoever holds a copy of the stored data, the
operator of the store included, can try passphrases on computers of their own, at the cost of one Argon2id run for each
try. Nothing counts the tries, so only the strength of the passphrase protects the data.

A tie replaces the passphrase slot by one that takes the passphrase **and** a secret that only this phone's secure
element can compute. Once the tie is complete, a right guess alone no longer opens the stored data. The passphrase still
opens it on this phone, and the 12 words still open it.

## Tying and untying

Both are at **Profile › Settings › Tie to this phone**, in a signed-in session of a saved profile, and ask for the
passphrase.

**What it costs** stands on the screen before the tie: the data is saved again under the chip, once, which uses part of
the storage plan; every other phone needs the 12 words once; a Fairphone cannot open a tied profile; and if this phone
is reset, lost or broken, the 12 words are the only way back in. The person has to tick that the words are written down.

**A tie changes two things at once:**

- The header gets a slot for this phone and loses the passphrase slot.
- The small parts of the profile are encrypted again under new random keys, which this phone's slot opens and the
  passphrase alone does not: settings, the apps' Keystore keys, app data that Android can read before the first unlock,
  DRM licenses and the merged records of several phones (`#sys`, `#keys`, `#de`, `#drm`, `#rec`). Their kept earlier
  versions are encrypted again too. When one of these parts fails, the screen offers to finish the tie, and the next
  sign-in on this phone tries it again.

**Photos, files and installed apps follow in the background**, in sessions on this phone: over Wi-Fi, or over mobile
data if the profile allows downloads over it, and with the battery at 20 % or more or charging. The screen shows how far
this is. Until a part is done, the passphrase alone still opens it.

**Untying** gives the profile its passphrase slot back and removes the slots of all phones, not only this one's. No data
is uploaded again. Name and passphrase then open the profile on any Nowhere phone, and a copy of the stored data can be
guessed at as before. A profile with a security key gets no passphrase slot back: there the key is still needed.

## How it works

**The chip's key.** The gate creates one HMAC-SHA256 key in the secure element when it first needs it (`seSecretHex` in
`ChooserActivity.java`). The key cannot be exported. It belongs to user 0, which a power-off does not wipe, so it stays
on the phone; a factory reset deletes it. It is not bound to the screen lock.

**The secret.** For a profile name the chip computes `HMAC(key, "nowhere-se:" + name)`, 32 bytes. One phone always gets
the same value for a name, and another phone gets a different one. The gate sends it to the login daemon with each
sign-in. A session cannot compute it, because it cannot reach a key of user 0. A phone without StrongBox has no such
key, and its gate sends an empty value.

**The slot.** A slot of the kind `se` holds the data key, encrypted under a key made from the passphrase and the secret
(`kekSE` in `core/agent/main.go`):

```
salt = SHA-256("nowhere-se-salt:" + name + 0x00 + secret)
key  = Argon2id(passphrase, salt)      the same cost as for the passphrase slot
```

So the key that stays on the phone is of no use without the passphrase. A new slot also carries the phone's name,
encrypted under the data key. Every other part of the profile that a tie has encrypted again has a header of its own,
with a slot of the same kind.

**Signing in.** The passphrase slot is tried first, then this phone's `se` slot, then a security key together with the
passphrase. One that opens is enough. A tied profile has no passphrase slot, so the chip's answer is needed.

## What it does not do

- **It does not protect a copy taken before the tie.** That copy still has the passphrase slot. A right guess against it
  gives the data key, which a tie does not change, so it opens what is saved after the tie too.
- **A guess can still be tested.** The address of a profile in the store is made from the name and the passphrase.
  Whoever can see which addresses exist can check a guessed pair, at one Argon2id run for each, or less for a profile
  made before July 2026 ([storage.md](storage.md)). The tie keeps a right guess from opening the data, not from being
  recognised.
- **The chip does not count passphrase guesses.** It answers whenever the gate asks. The secret leaves the chip and is
  in the phone's memory at least while a session runs or stands by. Whoever reads it there, or controls the phone's
  software, can try passphrases against a copy of the stored data. The chip limits the tries at the screen lock only. A
  limit on passphrase guesses is slice S1 below, which is parked.
- **It is not attestation.** A tie does not prove to anybody which system the phone runs.

## Other phones

**A phone that has no slot.** The right name and passphrase open an empty throwaway profile there, just as a wrong
passphrase does, and nothing is saved over the stored profile (`core/agent/locked_head.go`). The gate does not say why,
because it never tells which profiles exist.

**Adding a phone.** A second phone gets a slot next to the first one's. It needs the name, the current passphrase and
the 12 words: the words open the header, and the passphrase is part of the new slot (`enrollSEViaRecovery` in
`core/agent/add_device.go`, the daemon's `ADD-DEVICE`). The slot is added to the header that is there, so no other phone
loses its slot and the passphrase stays the same. The other parts of the profile get a slot for the new phone as well.
When an entry is wrong, the reply says which one to check, in a way that does not tell a stranger whether a profile
exists.

Two gaps are open there:

- The gate's screen for it, "Add this phone", is behind the line "Passphrase works on your other phone?". That line
  appears only after a sign-in that failed, and signing in to a profile tied to another phone does not fail, as said
  above. So the screen does not come up when it is needed. It has not been tried on a second phone.
- The step does not check that the profile is tied. On one that is not, it removes the passphrase slot, so it ties the
  profile to the phone it is done on, and other phones need the 12 words from then on.

Two ways work today. Untie the profile on the phone it is tied to. Or reset the passphrase with the 12 words at the gate
of the other phone; the profile comes back untied, with a new passphrase.

**A lost phone.** Changing the passphrase on a phone that still opens the profile removes the slots of all other phones,
the lost one's included. A phone that is kept has to be added again. When the profile was tied to the lost phone only,
the 12 words are the way back in.

## What else changes the slots

| Step | What happens |
|---|---|
| Changing the passphrase, on a tied phone | This phone's slot moves to the new passphrase. The slots of other phones are removed, and so are those of security keys other than the one used in this session. If this phone could not open the result, the change is refused and nothing is written |
| Resetting the passphrase with the 12 words | The header is built new, with a passphrase slot and a 12-word slot. The profile comes back untied and without a security key |
| Adding a security key to a tied profile | The key gets a slot and the phone keeps its own. From then on a sign-in asks for the key, on the tied phone too |
| Removing the last security key | A tied profile gets no passphrase slot back, because the phone's slot still opens it. An untied one does |
| Tying a profile that has a security key | Not offered. Remove the key, tie, then add the key again |

A profile with both a tie and a security key has two limits. On the tied phone the phone's software asks for the key;
the phone's own slot would open the profile without it. On another phone the passphrase and the key open the header, but
not the other parts of the profile, which have only the tied phone's slot. The second is read from the code and has not
been seen on a phone.

## Seen on a phone

| Date | Phone and build | What was shown |
|---|---|---|
| 2026-06-20 | Pixel 7a, a `userdebug` build whose number was not recorded | The passphrase alone did not open the stored profile, the passphrase with the chip's secret did. A profile was tied when it was created then |
| 2026-09-16 | Pixel 7a, `2026091501` | A security key was added to a tied profile and removed again, and no passphrase slot came back |
| 2026-10-06 | Pixel 8 Pro and Pixel 7a, `2026100603` | Tied to the Pixel 8 Pro, a profile opened on the Pixel 7a as an empty throwaway, and nothing was saved from there |
| 2026-10-07 | Pixel 7a, `2026100701` and `2026100702` | Apps stayed signed in across a sign-out while tied, and after an untie the passphrase opened the profile again |
| 2026-10-08 | Pixel 7a, `2026100802` and `2026100803` | Photos, files and installed apps went under the chip in the background. The work went on where it had stopped after the phone had been flashed with the second build |
| 2026-10-22 | Pixel 7a, `2026102201` | The stored headers themselves: after a tie the main one had a slot for the chip and one for the 12 words, the other parts one for the chip only. A reset with the 12 words left the profile untied |

## Names that other documents use

- **E.3b.5** — the first run on a phone, on 2026-06-20 (the table above).
- **S1** — a limit on passphrase guesses in the chip. The chip's key would be bound to the screen lock's credential, so
  that the chip answers only after that credential and slows down wrong tries. It is parked. Whether the Pixel's Weaver
  or a key with a limited validity after an unlock would do the counting is open.

## Decisions

- **2026-06-20.** Option A: "bind passphrase unlock to the Titan M2 so the passphrase is not brute-forceable offline".
  *(superseded in part 2026-10-06: only for a profile that its owner ties)* Confirmed by Chester the same day: the
  carve-out from the wipe, "amnesiac-for-data + persistent-SE-unlock". *(superseded 2026-06-20: no carve-out is needed,
  because the chip's key belongs to user 0, which is not wiped)*
- **2026-09-15.** A tied profile may live on more than one phone, and a further phone is **added**, never recovered in:
  the reset builds the header new, which would take the first phone's slot away.
- **2026-10-06.** Tying is opt-in, from the profile's settings, and can be undone. A reset with the 12 words does not
  tie. A tie covers every part of the profile, the large ones in the background.
- **2026-10-20.** A lost phone's slot is revoked by changing the passphrase, and each phone that is kept is added again.
  A way to remove one phone's slot alone is built only if tied profiles on several phones become common.
- **2026-10-22.** The tie screen says that a reset, lost or broken phone leaves only the 12 words, and asks for them to
  be written down before it ties.
