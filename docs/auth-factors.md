# Auth factors — what unlocks a session that is still on the phone

Status: the session PIN is built, in both editions. A fingerprint is decided for some phones and is not built.
Decision (Chester, 2026-06-26): on top of the passphrase, offer **convenience factors (PIN / pattern, fingerprint) for
the resume/unlock moment** — *not* the cold gate. *(Fingerprint narrowed 2026-10-20 (Q080, rule (b)): per-session
enrolment on the three Goodix devices only (lynx, tegu, stallion), frankel excluded until measured, nothing biometric
surviving sign-out, built after the single-prompt credential-capture fix.)*
<!-- backlog: BIOMETRIC ROAM: THE RECORD CONTRADICTS ITSELF -->

Other parts of the subject have their own page: when the phone locks, stands by and wipes
([lock-model.md](lock-model.md)), how a session in standby comes back ([resumable-session.md](resumable-session.md)),
the passphrase and the security key ([credential-tiers.md](credential-tiers.md)), and the tie to one phone
([se-binding.md](se-binding.md)).

## What opens what

| Moment | Passphrase | Security key, if the profile has one | Session PIN | Fingerprint |
|---|---|---|---|---|
| **The gate:** after a power-on or a log off, and on any other phone | yes | needed as well | never | never |
| **Lock screen:** the screen went off, the session still runs | when no PIN is set | not asked for | when one is set | only a finger enrolled in this session |
| **Standby:** 15 minutes later by default, the session is stopped and its storage key is gone | when no PIN is set | needed as well | when one is set | never |

A profile that is tied to its phone also needs that phone's secure element at the gate.

## Why the gate takes no PIN and no finger

At the gate the phone holds nothing that can open a profile. The secret has to come from the person, and it has to
withstand somebody who copied the store and tries secrets on a computer of their own.

- **A PIN is too short for that.** Four to six digits have at most a million values. If such a PIN protected anything
  in the store, whoever holds the store's data could try them all. A short secret is safe only where tamper-resistant
  hardware counts the tries.
- **A fingerprint is not a secret.** Android keeps a template in secure hardware and answers "match" or "no match". That
  can release a secret which is already on the phone. After a power-on there is none.

The tries can be counted in three places:

| Where | Does it follow the person to another phone? | In Nowhere |
|---|---|---|
| The phone's own hardware (Android's Gatekeeper, and Weaver in a Pixel's secure element) | no | slows down tries at the lock screen and in standby |
| A server with an attested enclave, the way Signal's PIN works | yes | not built |
| A security key that the person carries (FIDO2 `hmac-secret`) | yes, and it needs no server | built, as a second factor beside the passphrase |

## The session PIN

- **Setting it.** Profile app › Settings › Passphrase, key and PIN › Session PIN: 4 to 16 digits. A pattern is not
  offered. The PIN belongs to a saved profile, so a throwaway profile cannot have one.
- **Where it is kept.** In the profile, encrypted under the profile's data key (`setPinOnVault` in `core/agent/pin.go`).
  So it is set once and comes back at every sign-in, on any phone, after the passphrase has opened the profile. Whoever
  holds a copy of the profile's header can see that a PIN is set and how many digits it has, but cannot read or test it.
- **When a change counts.** A new, changed or removed PIN takes effect at the next sign-in. The PIN of the running
  session stays as it is, so the lock screen and standby always ask for the same one.
- **What it opens.** The lock screen, by itself. In standby it opens the session together with the security key, when
  the profile has one. A PIN never opens the profile at the gate.
- **Wrong tries.** Five at the lock screen sign the session out. In standby a wrong entry is refused and the phone's
  hardware slows down the next tries.
- **A forgotten PIN.** The passphrase still signs in. Set a new PIN in the Profile app then; it counts from the sign-in
  after that one. A session in standby is given up on this way, with whatever it had not saved.

## A fingerprint

**Today.** Nowhere has no setting for it. Android's own settings let a person enrol a finger inside a session, and that
finger then opens the lock screen (seen on a Pixel 7a, build `2026091104`, 2026-09-14). The gate never asks for a
finger, so in standby it does not help.

An enrolled finger does not last:

- **The first resume from standby removes it.** After a resume the phone clears the session's lock credential, so that
  one entry leads straight to the home screen (roamd's `resumeclear`), and Android deletes the enrolled fingers together
  with the credential. The credential is set again when the screen goes off next, the fingers are not.
- **Log off removes it.** Log off removes the Android user of the session, and Android removes the user's fingers with
  it. On the same Pixel 7a and day, the secure hardware no longer had the template after a log off and a restart.
- **It never travels.** Android has no way to read a template out of the secure hardware or to put one in, so it does
  not come along with the profile. After the next sign-in the finger has to be enrolled again.

An enrolment leaves a log behind. On the Pixel 7a, 9a and 10a the next boot removes it. What stays on a Pixel 10 has not
been measured ([threat-model.md](threat-model.md)).

**Decided for later.** A fingerprint for the lock screen only, enrolled in each session, on the Pixel 7a, 9a and 10a. It
waits for a change that lets a resume keep the lock credential without asking twice. Until then the finger would be gone
after the first standby. Nowhere will not keep a fingerprint across a log off, on any phone, even where the hardware
could.
