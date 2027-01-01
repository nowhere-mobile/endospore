# Nowhere — time zone and language (design of record)

How the phone chooses its time zone and its language at each sign-in. Pairs with
[roaming-boundaries.md](roaming-boundaries.md) and [identity-model.md](identity-model.md).

## The split: the zone follows where you are, the language follows who you are

- **Time zone = place.** A phone you sign in to anywhere should show local time: land in Tokyo, get Tokyo time. So the
  zone is automatic, unless the profile pins one.
- **Language = identity.** Nobody wants the phone in Japanese because they are in Tokyo. So the language is saved with
  the profile, and nothing detects it.

Everything below follows from this split.

## Where the zone comes from

Five sources, in this order, except that Android decides between 2 and 3. One that the phone lacks is skipped.

1. **The profile's own choice**, made in Profile → Settings → Time zone. The zone is pinned and nothing moves it.
2. **The mobile network (NITZ).** Needs a SIM and a network that sends the zone, and not every network does. It tells
   nobody anything new: the carrier already knows the cell.
3. **Location, worked out on the phone (Diaspore only).** Android's offline location provider looks the position up in
   a map of time zones that is part of the image: no Google services, no network request. Indoors a position takes
   long or never comes.
4. **The profile's last zone**, saved with the profile. It is a first guess: automatic detection stays on, and a zone
   from 2 or 3 replaces it.
5. **The default of the image**, `America/New_York`. A new profile, a throwaway and an offline sign-in have no last
   zone and start with this one.

Android's own time zone detector does 2 and 3 and decides between them. Nowhere adds no rule there, so the same code
serves a phone with a SIM and a phone without one.

What Nowhere adds is one rule, in `applyRoamedPrefs()` (`ChooserActivity.java`). It runs at every sign-in, before the
phone switches into the session:

- **The profile has a choice:** automatic detection goes off, and the chosen zone is set.
- **It has none:** automatic detection goes off, the last zone or the default is set, and detection goes back on.
  Detection has to be off for the middle step, because Android ignores a zone from the device owner while it is on. A
  last zone that the phone does not know is not used (`TzSeed.pick`).

The default stands in each edition's `.mk` file (`persist.sys.timezone` and `ro.nowhere.default.timezone`) and again
as a constant in the chooser, which is not allowed to read the second property. All of them must be the same.

**No web service is asked.** An earlier build asked `ipinfo.io` for the zone of the phone's public IP address. That
gave a rough location to a third party, and behind a VPN it returned the zone of the VPN's exit. The profile's own last
zone took its place. The cost: after a journey, a phone that gets nothing from 2 or 3 shows the old zone until you pick
another.

## Picking a zone

Profile → Settings → Time zone opens a list with a search field. The first entry is "Automatic — use your location",
and the line above the list says what is in effect, for example "Automatic: New York (EST)". A pick does two things:

- **It is saved with the profile**, as `tz=`, empty for Automatic. Every later sign-in applies it.
- **It takes effect at once.** Only the device owner or root can set the zone of the phone; an app in a session cannot.
  So the Profile app sends `SET-TZ` to the daemon, and the root worker does it (`settz` in `nowhere_roamd.sh`). For a
  zone it turns detection off and sets the zone. For Automatic it sets the default of the image and turns detection on.
  It reads the result back before it reports success.

A pick that was saved but could not be set at once takes effect at the next sign-in, and the app says so.

## How zone and language travel

They are part of the profile's own encrypted app data and have no object of their own in the store.

| What | Where | Written |
|---|---|---|
| the chosen zone | `tz=` in the chooser's `nowhere-prefs` | at the pick. A sign-out never writes the zone in effect there: that would pin a zone that was only detected |
| the language | `locale=` in the same file | when you sign out in the Profile app, from the language in effect |
| the last zone | `nowhere-lasttz`, a file beside it | at every save, from `persist.sys.timezone` (`tz_seal_capture`) |

The last zone has a file of its own because the Profile app writes `nowhere-prefs` as a whole, from a fixed list of
keys. At sign-in the root worker puts both files into `prefs.out` (the last zone as `lasttz=`), and the chooser reads
that with `GET-PREFS`. A read that fails is repeated for about ten seconds.

A time zone is a rough location, so Nowhere never writes the name of the last zone to a log, and the root worker's log
does not name a picked zone either. Two traces remain. The date on the lines of that log carries the short name of the
zone in effect, such as `EST`. And Android's own log, which a restart clears, names a picked zone.

## The language

`applyRoamedPrefs()` sets the saved language with Android's `LocalePicker`, or the default of the image
(`ro.nowhere.default.locale`, `en-US`) when the profile has none. This needs `CHANGE_CONFIGURATION` and
`WRITE_SETTINGS`, which the chooser holds as a platform-signed app. When a session's user is removed, and at boot, the
phone goes back to its own language (`revertDeviceLocale()`). A cold lock leaves the language as it is.

**The zone is not put back.** After a sign-out the sign-in screen stays in the zone of the last session, also after a
restart, until detection or the next sign-in changes it. When that profile had pinned its zone, detection stays off
until the next sign-in.

## The location source on Diaspore

It needs four things. When one of them is missing, the source gives no zone and the user sees no error:

- **The provider and its map:** `OfflineLocationTimeZoneProviderService`, `com.android.geotz` and the provider's
  privileged-permission file, all added in `diaspore.mk`.
- **Three framework settings** in the edition's overlay (`config.xml`): the provider's package name, the master switch,
  and `config_enablePrimaryLocationTimeZoneProvider`, which is off in Android's own source.
- **The location permissions** (`nowhere-geotz-location.xml`). They are runtime permissions, which a
  privileged-permission file does not grant. Without them the provider crashes at its first request, and Android waits
  longer and longer before it starts it again. They are granted when a user is created, because the provider runs for
  the user in front, and every session is a new user.
- **The setting "use location for time zone"**, which Android has off for every new user. `nowhere_provision.sh` turns
  the phone-wide default on (`location_time_zone_detection_setting_enabled_default`).

Endospore does not add the provider (`endospore.mk` lists it as left for later). It works with sources 1, 2, 4 and 5.

## Seen on a phone

2026-11-11, on a Pixel 7a (`lynx`) with the development build 2026111001: during two sign-ins a packet capture of ports
53, 853 and 443 showed nothing sent to `ipinfo.io`, and no TLS name of it. A zone set during a session was saved as the
profile's last zone. The next sign-in set it first and then turned detection on.

Not yet seen on a phone:

- the read-back after a pick: `docs/backlog.md`, the row *"Seven ops published an unconditional OK — vpnup's was
  actively FALSE (#122)"*;
- the location source on Diaspore with a real position. The last test, on 2026-06-17 with injected positions, recorded
  no build.

## Decisions

- **2026-06-16:** the zone is automatic unless the profile pins one; the language belongs to the profile and is never
  detected.
- **2026-10-10:** state that a save captures never goes into `nowhere-prefs` as a new key.
- **2026-10-20:** no lookup by IP address. The first guess is the profile's own last zone, with automatic detection
  still on, never as a pinned zone. A new profile and a throwaway get the default of the image. No network call.
