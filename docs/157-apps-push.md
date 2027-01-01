# #157 — Play apps (Aurora) and push (UnifiedPush) without Google Play services

How a phone without Google Play services gets **Play-store apps** and **push notifications**. Companion to
[app-model.md](app-model.md). On Endospore a person can also turn on sandboxed Google Play, which brings Google's own
store and push ([ondemand-sandboxed-play-group.md](ondemand-sandboxed-play-group.md)).

Decided 2026-07-23: "anonymous Aurora Store" (no microG) and a "gateway-integrated UnifiedPush distributor". Here
"anonymous" means only that the person needs no Google account. The privacy summary below says what others still see.

**Status:** both parts are built, for both editions. The push part was seen working in part on a Pixel 7a (userdebug
build 2026111001, 2026-11-11): a test app registered, received pushes, and received them again after the connection was
cut. That run needed one step by hand, for a crash that is fixed since (`NWP-20261203-12`). Not seen yet on a phone: a
push that waits while the person is signed out and arrives after the next sign-in, and push on Diaspore.

---

## Part A — Aurora Store (Play apps without a Google account)

Aurora Store (`com.aurora.store`, free software, GPLv3) downloads apps from Google's own servers. It signs in there with
a **shared account** that Aurora's own service hands out. So the phone needs no Google account, no Google Services
Framework and no Google push connection. Push stays with UnifiedPush (Part B).

**microG is rejected** for this. On an OS with verified boot and without signature spoofing it is crippled, and its
Google push connection would compete with UnifiedPush. If a future banking-style app forces the issue, that is a
separate decision.

### In the image

- `AuroraStore` is the release pinned in `core/vendor-common/prebuilts/default-apps.manifest`, in `/product/app`, with
  Aurora's own signature.
- `AuroraServices` is its companion, a privileged app in `/product/priv-app`. An allow-list gives it
  `INSTALL_PACKAGES` and `DELETE_PACKAGES`, so an app from Aurora installs without Android's confirm dialog.
- Both are listed in `diaspore.mk` and `endospore.mk`.
- On Endospore a new version of Aurora itself comes only with the OS image, because GrapheneOS refuses the update of a
  system app by a store. On Diaspore it can be updated in place. See [bundled-app-updates.md](bundled-app-updates.md).

### At a sign-in

Nothing is fetched from Google at a sign-in. An app from Aurora is a user-installed app like any other: when the person
keeps it, its APK files are saved with the profile and come back from there ([app-model.md](app-model.md)). An app from
Aurora starts as Off, so it is gone at log off until the person keeps it or changes that default. A sign-in that fetches
kept apps from Aurora again (a `source=aurora` entry in the app list) is not built.

---

## Part B — push through our gateway (UnifiedPush, without Google's push service)

### UnifiedPush in one paragraph

An app that wants push uses a UnifiedPush **connector** library and broadcasts `REGISTER` to the **distributor** app on
the phone. The distributor gets an **endpoint URL** from its **push server** and hands it back (`NEW_ENDPOINT`); the app
forwards that URL to *its own* application server (Mastodon, Matrix, …). When there is a notification, that server
`POST`s the payload, encrypted for the app (RFC 8291 **webpush**), to the endpoint URL. The push server passes it to the
distributor over a link that stays open, and the distributor broadcasts `MESSAGE` to the app, which **decrypts it
locally** and shows it. **The push server and the distributor see only ciphertext.**

### The gateway is the push server, the distributor is our app

The relay is `internal/gateway/push.go` in nowhere-cloud. The distributor is `NowherePush` (`com.nowhere.push`,
`core/pushd`). The endpoints:

| Endpoint | Caller | What it does |
|---|---|---|
| `POST /push/register` | distributor | makes an endpoint `/push/{token}` (a random 128-bit token) and a **stream secret**, and returns both |
| `POST /push/{token}` | an app's server | hands over one webpush payload of at most 8 KiB. 201 when the relay took it, for a live stream or for the queue; 404 for an endpoint it does not know; 413 when it is too large; 429 past 10 pushes at once and 60 a minute; 503 when the relay is full |
| `POST /push/stream` | distributor | the long-lived SSE link for all endpoints of the session. The tokens and their secrets travel in the JSON body, `{"tokens":[…],"secrets":{…}}`, never in the URL or a header. The answer starts with a `gone: <token>` line for each endpoint that the gateway does not know, then come the waiting pushes, then live ones |
| `GET /push/stream?tokens=…` | distributor | the older form of the stream. `NowherePush` uses it only after a gateway answers the POST with 404 or 405. It carries no secret |
| `POST /push/unregister` | distributor | drops an endpoint and its queue |

- **The stream secret.** An endpoint's URL goes to an app's server, so its token must not be enough to read or drop the
  endpoint. Only the phone keeps the secret, and the gateway keeps its SHA-256. A wrong secret is refused. A request
  without a secret is still served, for older versions of `NowherePush`, until the date in
  `GATEWAY_PUSH_SECRETLESS_UNTIL`. No date is set yet.
- **The link is SSE**, one way from server to phone over plain HTTPS. The gateway sends a keep-alive comment every 25
  seconds. After 75 seconds of silence `NowherePush` drops the link and connects again, with a pause that grows from 2
  to 60 seconds.
- **The queue is per endpoint and holds only ciphertext**, in the gateway's memory. It keeps the newest 64 pushes. Each
  one expires 24 hours after it arrived, or sooner when its sender asked for that; a push with a TTL of 0 goes only to a
  live stream. An endpoint with no stream and no push for 24 hours is dropped. A restart of the gateway drops them all.
- **No accounts and no metering.** Endpoints are random tokens, and the phone does not tell the gateway which app or
  profile they belong to. The gateway does see all of one session's endpoints together, the same set at each sign-in,
  with the phone's IP address. That we keep no record of this is a no-logs policy, not a cryptographic property.

### While the person is signed out

- **Signed in:** `NowherePush` runs in the session as a foreground service and holds the stream. Pushes arrive live.
- **The registrations roam.** `NowherePush` keeps them in its own data (`registrations.json`), which is saved with the
  profile. An app that registers again gets the same endpoint. A new endpoint is made only when the gateway says
  `gone:`; the app then gets the new URL and hands it to its server.
- **Signed out:** no stream is open, and the gateway queues each push as described above. In the next session the stream
  opens when an app registers, and the waiting pushes come first. A push older than 24 hours is gone.

The payload is already encrypted by the app's server for the app, so nothing has to be sealed on the phone, and no
plaintext rests at the gateway.

### The distributor app

`NowherePush` has no screen. A sign-in enables it for the session's user (`ChooserActivity.provisionRoamedApps`).
`DistributorReceiver` takes `REGISTER` and `UNREGISTER`; `PushService` registers at the gateway, holds the stream and
sends `NEW_ENDPOINT` and `MESSAGE` to the app. It reads the gateway's address from the property `nowhere.gateway_url`,
which `nowhere_login.sh` sets at every start of the phone. A phone with a store of its own uses our relay too.

**One registration for every phone of a profile (the call relay only, `NWP-20261227-12`).** A profile has one ring
address for the call relay (decided 2026-12-07, `NWP-20261207-23`). App data is per phone, so each phone's
`registrations.json` is its own. The relay app therefore carries the gateway registration itself as
one blob, `nr1|<gateway token>|<stream secret>|<endpoint>` (each token 1-64 characters of
`[A-Za-z0-9_-]`, the endpoint as `PushLink.endpointShapeOk`, at most 1200 bytes). A `REGISTER` with
`com.nowhere.push.extra.EXPORT` mints a registration and returns its blob in `NEW_ENDPOINT` as
`com.nowhere.push.extra.SHARED`. A `REGISTER` with `com.nowhere.push.extra.SHARED` adopts that blob
and makes no `/push/register` call. `DistributorReceiver` honours the two extras only when the
`PendingIntent`'s own creator is `com.nowhere.relay`, never through the `application` string any app
can set. Both extras together, or a malformed blob, are refused with `REGISTRATION_FAILED`. The
registration is kept with `"shared":true`. Its `UNREGISTER` drops it on this phone only and never calls
`/push/unregister`, because another phone may still stream on it. A `gone:` re-mint keeps it shared and
hands the relay app the new blob, so the app can compare-and-swap it in the vault. The blob is a stream
credential: it is never logged and never put in a URL. The gateway fans one endpoint out to at most
four live streams (nowhere-cloud `pushMaxStreamsPerEP`). Two phones on one registration have not been seen working yet.

### Not built

- A part of the push app at the gate that holds the streams of people who are signed out and seals their pushes on the
  phone, so that not even ciphertext waits at the gateway. The queue holds only ciphertext and only for a day, so this
  would remove metadata alone: that *an* endpoint received *a* push at *a* time.

---

## Privacy summary

- **The gateway** sees webpush ciphertext and random endpoints: no account, no app name, no plaintext. It also sees IP
  addresses, push sizes and times, and which endpoints one session holds. That we do not log these is a policy, not a
  cryptographic property.
- **Google** sees each app that Aurora asks for, with the phone's IP address and the shared account, but no account of
  the person.
- **The app list** roams only inside the encrypted state, and so does the code of the kept apps. The network still shows
  parts of the list: the app store that a download comes from sees each app it is asked for.

## Checks

- The gateway: `internal/gateway/push_*_test.go` in nowhere-cloud. They need no store.
- The distributor: `core/pushd/test-push-*.sh`, the stream, its secret, the gateway address and a refused start among
  them.
- Aurora and `NowherePush` are part of the image. A change to one of them needs a build and a flash.
