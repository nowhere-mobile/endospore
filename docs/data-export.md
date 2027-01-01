# Export your data (port-out)

> **Which export is this?** This one is the **port-out**: a person takes their content out in open formats (contacts,
> calendar, text messages, calls, photos and files). The web half is served at **`/data-export`** (renamed from
> `/export` by nowhere-cloud `NWC-20260917-09`).
>
> It is NOT the profile export, which copies a WHOLE PROFILE as a **ciphertext folder** to the person's own disk, at
> **`/profile-export`**, and puts it back at `/profile-restore`. Two features share one word.

**Status:** built. The phone half ships in both editions: **Export a copy** in the Profile app, on the Data tab
(`ProfileActivity`), over the agent's `EXPORT` and `EXPORT-MEDIA` verbs. The page `/data-export` (nowhere-cloud) runs
on beta; production shows a coming-soon page until launch. The other direction, content **in**, is
[`move-to-nowhere.md`](move-to-nowhere.md).

A person can take their data and leave. They hold the key, and the store holds only ciphertext, so an export needs
nobody's permission: it packs what the person already has into files that other phones and computers can read.

The Data tab has two actions that sound alike:

- **Back up now** saves the open session to the store at once. It keeps the data safe. It does not take it out.
- **Export a copy** writes standard files and puts them where a browser can fetch them. The rest of this document is
  about this one.

## What a copy holds

| Kind | File | Format |
| --- | --- | --- |
| Contacts | `contacts.vcf` | vCard, written by Android's own contacts provider |
| Calendar | `calendar.ics` | iCalendar: title, start, end, place, notes, repeat rule and exceptions (`IcsExport`) |
| Text messages | `messages.xml` | XML in the shape of "SMS Backup & Restore": number, time, type, read mark, text |
| Calls | `calls.xml` | XML: number, time, duration, type |
| Photos, videos and other files | a ZIP of their own | the files themselves, in their folders |

The first four are one small ZIP. It also holds `manifest.json`, with the counts and the date. A kind with nothing in
it has no file.

The photos and files are a second download, because they can be large. They are the session's shared storage, which a
file manager shows as internal storage. The folders that apps keep there (`Android/data`, `Android/obb`) come along,
without the apps' caches and without the apps whose data the person switched off.

## What a copy leaves out

- **Picture messages (MMS).** `messages.xml` holds text messages only.
- **What is inside apps:** 2FA codes, notes, bookmarks, loyalty cards and every other app's own data. The line under
  the button says so, and so does the line that ends an export (`ExportCopy`).
- **A calendar event's guests, reminders and time zone.** Start and end times are written in UTC.
- **A kind the person does not allow.** Android asks for permission to read contacts, the calendar, text messages and
  the call log. What is refused there is left out, and nothing more is said about it.
- **Text messages and calls, on a phone where no SIM is assigned to the profile.** Android does not let such a session
  read them. The line that ends the export says so, and `not-in-this-copy.txt` inside the ZIP repeats it. A kind that
  could not be read for another reason is named in the same two places (`NWP-20270107-22`).

## Making a copy

1. **Tap Back up now first** when there are new photos or files. The media half of a copy is what the last save
   stored. A session is saved every 15 minutes by default.
2. **Tap Export a copy.** The Profile app reads the four kinds, packs the ZIP and hands it to the login daemon, which
   encrypts and stores it (`EXPORT`, at most 64 MiB). Then the daemon pins the stored state of the shared storage as
   the media half (`EXPORT-MEDIA`). Nothing is uploaded twice: those files are in the store already.
3. **Read the last line.** It counts what went out, says what a copy never holds, and names a half or a kind that
   failed. Either half can stand alone.

A second export on the same day replaces the first one's ZIP. After an export on another day, the page finds the new
one.

A throwaway profile has no store to export to, so its Profile app has no Data tab. **Save to your store** gives it both.
A session that was opened without a connection has no Data tab either.

## Where it goes

The copy goes into the profile's own store, encrypted. It does not go to a cable or a drive, for two reasons:

- A session is a secondary Android user. USB file transfer shows the gate's user, never the session
  (`ProfileActivity.runExport` records this as the reason for the store).
- A Nowhere phone mounts no removable storage (`DISALLOW_MOUNT_PHYSICAL_MEDIA`, `ChooserActivity`). A file written to
  a USB drive or an SD card would outlive the wipe.

Two small objects lead to a copy: one names the day of the newest ZIP, the other names the pinned state of the shared
storage. Their keys, and the key of the ZIP itself, are hashes derived from the name **and** the passphrase together:
one Argon2id run, then HMAC-SHA256 and SHA-256 (`core/agent/export_rekey.go`). So nobody can find or replace an export
by knowing a profile's name.

## Opening it on the web

The person opens `/data-export` on any computer and types the profile name and the passphrase. The page derives the
keys in the browser with WebAssembly, fetches the ciphertext, decrypts it there and offers the files:

- The ZIP with contacts, calendar, messages and calls is saved at once, as `nowhere-export-<name>.zip`.
- **Download media** fetches the photos and files. A browser with a save picker writes one ZIP. Any other browser gets
  parts of at most 2 GiB, and a larger file is a part of its own. A piece that fails is tried four times. Then the
  download pauses, and the same button continues from that piece.

A profile that is tied to its phone, or that has a security key, cannot be opened with the passphrase alone. For those
the page also asks for the 12 recovery words.

The page reads our store only. A copy in a store of the person's own is opened on a computer with the agent, built from
`core/agent`, with that store's `S3_*` settings in the environment:

    nowhere_agent export-fetch       s3 <name> <passphrase> <file.zip>
    nowhere_agent export-fetch-media s3 <name> <passphrase> <folder>

These two verbs take the passphrase and not the 12 words, so they do not open a copy of a tied profile or of one with a
security key.

## How long it lasts, and what removes it

- **On our store, about 7 days.** The gateway deletes the ZIP and the two small objects at its first cleanup after the
  seventh day. The phone names the 7 days only when the gateway has confirmed them. The photos and files themselves are
  the profile's live data and stay with the profile.
- **On a store of the person's own, no limit.** Nothing there deletes a copy after some days. A copy made on a later day
  becomes the one that is found, and the older ZIP stays in the store, encrypted.
- **Delete this profile** first empties the two small objects and every ZIP of the last nine days. On our store that is
  the whole copy; on a store of the person's own an older ZIP stays. If this step fails, nothing else is deleted and the
  phone says so.
- **Change passphrase** empties the same objects of a copy made under the old passphrase. This is best effort: when the
  store does not answer, that copy stays, on our store until its 7 days end.
- **A recovery with the 12 words** cannot name the copy made under the lost passphrase. That copy stays too.

## What our servers see

- **Never the content.** The ZIP is encrypted on the phone under the profile's data key (AES-256-GCM). The photos and
  files are the same encrypted chunks that a save stores.
- **That an export was made.** The phone marks the copy's objects for the 7 days, so the gateway can tell that a profile
  exported, when, and how large the ZIP is. It knows the profile by a hash, not by its name.
- **What the page asks for.** The browser sends keys and never the passphrase. Our server sees those keys, the time and
  the IP address. When a half is missing under the keys above, the page also asks for the key that releases before
  0.5.45 used. That key contains the profile's name, so in that case our server sees the name that was typed.

The downloaded files are plain files. That is the point of an export. From then on the person protects them.

## Not built

- An export of each app's own data, such as 2FA codes, notes, bookmarks and loyalty cards. It would be separate work for
  each app.
- Picture messages in the copy.
- A copy written straight to a USB drive or an SD card.
