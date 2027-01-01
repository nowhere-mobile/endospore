# Move to nowhere — bringing your data in

**Status:** built as a web page, `/import` (nowhere-cloud), which runs on beta; production shows a coming-soon page
until launch. The phone's half ships in both editions (`Ingest.java` in `core/chooser`, `ingest_handoff.go` in
`core/agent`). The other direction, content **out**, is [`data-export.md`](data-export.md).

People who come from stock Android or an iPhone arrive with data: contacts, a calendar, photos, 2FA codes, notes.
Nowhere does not clone a phone. The system and the apps are different, so what moves is what fits a **standard file**.
In short: bring the contacts, the calendar, the photos and the files; set the apps up again; leave behind what the old
apps do not let go of.

## What the page does

1. **A new profile.** The person types a profile name and a passphrase. The page refuses a pair that exists already. It
   only makes new profiles and never writes into one that is there.
2. **One source.** They pick what to bring:
   - **Files from this computer:** a contacts file (`.vcf`), a calendar file (`.ics`), photos and other files.
   - **An old Android phone** on a USB cable, with USB debugging turned on. The page reads what the person ticks: the
     contacts, the calendar, and folders (camera, pictures, movies, music, recordings, downloads, documents, and the
     media that apps keep there). This needs a browser with WebUSB, such as Chrome or Edge on a computer. A phone may
     refuse the contacts or the calendar; the page then says to export that file by hand.
   - **A copy of a profile they have already.** The copy is a separate profile with a key of its own.
   - **Nothing.** The profile starts empty.
3. **The recovery words.** The 12 words appear as soon as the profile exists, before the long upload.
   The page tells the person to keep the passphrase too: until a phone has saved the profile once, they should count
   on the passphrase alone to bring back everything they put in here.
4. **The upload.** The page encrypts everything in the browser and sends it piece by piece.
5. **The first sign-in.** On a nowhere phone the person signs in with that name and passphrase. The data is in the
   profile, and from then on it roams like everything else in it.

A profile that was saved to a computer earlier does not come back through this page. `/profile-restore` puts it back as
the same profile.

## What moves, and where it arrives

| Data | How it gets in | Where it arrives |
|---|---|---|
| Contacts | a `.vcf` file, or read from the old phone | the phone's contacts |
| Calendar | an `.ics` file, or read from the old phone | the phone's calendar |
| Photos and files | picked files, or folders of the old phone | shared storage: picked files in `Pictures/Imported`, an old phone's files in the folders they were in |
| 2FA codes | by hand, with the import of the app (Aegis) | Aegis |
| Bookmarks | by hand, in the browser (Fennec) | Fennec |
| Loyalty cards | by hand (Catima) | Catima |
| Notes | by hand (Notally) | Notally |
| Passwords | by hand. KeePassDX is chosen as the default password manager, after one check on a phone (decided 2026-10-20), and is not in the image yet. Turning a CSV export into its database is, for now, a step on a computer (decided 2026-10-22). | KeePassDX, once it ships |
| Text messages and call history | does not move | — |
| Chats of iMessage, WhatsApp and similar apps | does not move. Files such an app keeps in shared storage can come along as files. | — |
| Apps, what is inside them, health data, tasks and to-do lists | does not move | — |

The apps themselves are installed anew on the nowhere phone and start empty there.

## Contacts and calendar, at the first sign-in

The page leaves them as files in `Documents/Imported`, in parts of less than 1 MiB. At a sign-in our app runs one step
inside the session (`Ingest`):

1. It asks the login daemon for the `.vcf` and `.ics` files in that folder (`GET-INGEST`). Android does not let an app
   read them itself. The daemon gives a session its own files only.
2. It adds each entry to the phone's contacts or calendar.
3. It looks twice more during the next minute and adds again what is missing.
4. When every entry is there, it marks the file as done, by the hash of its content. The mark is part of the profile, so
   a contact that the person deletes later stays deleted.

A file that does not complete is tried again at later sign-ins, three times in all, then it is left alone. The files
stay in `Documents/Imported` in any case.

What the step reads:

- **Contacts:** vCard 2.1, 3.0 and 4.0 with name, phone numbers, e-mail and postal addresses, organization, title, note,
  birthday and photo. Two entries with the same name and the same numbers and e-mail addresses become one contact.
- **Calendar:** events with title, start, end, place, description, repeat rule and exceptions. Reminders, guests and
  to-dos are not read, and cancelled events are skipped.

Its limits:

- A single contact or event larger than 1 MB is not taken in. It stays in the file.
- One changed occurrence of a repeating event arrives as an event of its own. The series may still show the original
  one.
- An event whose time zone is defined only in the file, in an unusual form, gets the phone's time zone.

What has been seen on a Pixel 7a: the calendar arriving (build `2026082801`, 2026-08-27); 1,500 contacts arriving, after
our app in that session was stopped by hand, and two files for one person ending as one contact (build `2026111001`,
2026-11-11). Contacts arriving without that help have not been seen yet.

## Photos and files

A file of 1 MiB or more does not have to arrive before the session starts. The phone lists it with its name and size and
fetches it when an app opens it ([`on-demand-media.md`](on-demand-media.md)). Smaller files are on the phone when the
session starts.

The free tier holds 1 GB. For more, the page takes the claim code of a plan.

## Security and privacy

- **Encrypted before it is uploaded.** The page derives the keys from the name and the passphrase and encrypts contacts,
  calendar and files in the browser, with WebAssembly, in the phone's own format. Our server passes the encrypted pieces
  on to the store. It sees their size and time and the IP address. It knows the profile by a hash, not by its name.
- **What the person trusts.** They type the passphrase into a page that we serve, so they trust the page as we serve it
  at that moment. On the phone, the program that takes the passphrase is part of the installed system.
- **The old phone.** What is read over USB goes from the phone into the page, which encrypts it like a picked file. USB
  debugging gives a computer wide access to a phone, so it is worth turning off again afterwards.
- **No way around other apps' locks.** What an app does not export stays where it is.

## Not built

- A program for the desktop that does the same job.
- An import into a profile that exists already. The page `/open` can add files to one in the browser. It has no step for
  contacts or a calendar.
- An import for 2FA codes, bookmarks, loyalty cards, notes or passwords. The app's own import is the way in.
- Reading an iPhone over the cable. From an iPhone the way in is files.
