# wifirecovery fixtures (NWP-20261217-17) -- ALL SYNTHETIC

Every file here is **synthetic**. No device capture exists and no Android source was read.
The files were written from the quoted lines of two `docs/backlog.md` section B rows:

- "The phone drops its own Wi-Fi at sign-out and at sign-in, ..." (`WIFI_DISABLED`, `WIFI_ENABLED`,
  `WifiSettingsConfigStore: Handling user switch for 0`, `setting wifi state to: 0`).
- "After a user switch on husky 0.5.61, Wi-Fi rejoined its network with no internet for minutes ..."
  (the router `REACHABLE` in `ip neigh`, the default route via the router on wlan0,
  `NETWORK_STATUS_UNWANTED_VALIDATION_FAILED`, then `NETWORK_STATUS_UNWANTED_DISABLE_AUTOJOIN`).

The comparison of these shapes with a real `dumpsys wifi`, `dumpsys connectivity`, `ip route` and `ip neigh` on lynx
and husky is device proof debt. Until a real dump is compared, a real device may print `-1` in some fields.

## The sections the parser reads

A section starts at its header line and ends at its end line. A missing end line, a repeated header or a line of
another shape makes the whole section unread. Lines outside the sections are ignored.

| Read | Header | End | Record line |
|---|---|---|---|
| `dumpsys wifi` | `WifiSettingsConfigStore user switch log (Nowhere synthetic):` | `end of user switch log` | `  <ts> <event>`; a switch is `Handling user switch for <n>`; the other known events are `WIFI_DISABLED`, `WIFI_ENABLED` and `setting wifi state to: <n>` |
| `dumpsys wifi` | `WifiConfigManager configured networks (Nowhere synthetic):` | `end of configured networks` | `  networkId=<n> ... lastConnected=<ts or never> allowAutojoin=<true or false>` |
| `dumpsys connectivity` | `Network event log (Nowhere synthetic):` | `end of network event log` | `  <ts> netId=<n> transports=<T> event=<E>` |
| `dumpsys connectivity` | `Validation logs (Nowhere synthetic):` | `end of validation logs` | `  <ts> netId=<n> probe=<DNS, HTTP, HTTPS, FALLBACK or PRIVDNS> result=<FAIL, SUCCESS, PORTAL or PARTIAL>` |

`<E>` is one of `CONNECTED`, `VALIDATED`, `NOT_VALIDATED`, `PARTIAL_CONNECTIVITY`, `CAPTIVE_PORTAL`, `DISCONNECTED`,
`NETWORK_STATUS_UNWANTED_VALIDATION_FAILED`, `NETWORK_STATUS_UNWANTED_DISABLE_AUTOJOIN`. Any other event is unread.
Any other record in the switch log makes that log unread (sw and valid -1, status 2): it could be a switch in a
new format, so the parser never skips it.
A network is Wi-Fi only when `<T>` is exactly `WIFI`: `CELLULAR` and `VPN|WIFI` are not.

`ip route show table all`: the one line `default via <IPv4> dev wlan<n> ...` names the router. Two different Wi-Fi
default routes give no router. `ip neigh show`: the router's line on that device, last word its state.

## Timestamps

- `YYYY-MM-DD HH:MM:SS.mmm`, read in the zone the verb gets (`+hhmm`, roamd passes `date +%z`).
- Epoch milliseconds, 10 to 16 digits.
- A year-less stamp (`11-23 01:27:58.120`) or an impossible date makes its section unread.

## Completeness

- A history section covers the window when its oldest record is at or before `since_ms`. A section that does not
  cover it makes every field derived from it `-1` and `status=2`.
- An identical (timestamp, event) record in one section counts once.
- The route and neighbour reads are snapshots at read time. They prove nothing about earlier times.

## The files

| File | What it stands for |
|---|---|
| `wifi-failed.txt` | husky's case: a switch to user 0 at 01:27:58.120 UTC, then Wi-Fi off and on; the last connected network has autojoin off. |
| `wifi-recovered.txt` | the same, with autojoin on (lynx's case: recovered in about 5 s). |
| `connectivity-failed.txt` | Wi-Fi network 105 connects after the switch and is never VALIDATED; it fails validation. Cellular and a VPN over Wi-Fi validate. DNS, HTTP and HTTPS probes fail. |
| `connectivity-recovered.txt` | Wi-Fi network 105 is VALIDATED 5780 ms after the switch; every probe succeeds. |
| `route.txt` | a Wi-Fi default route via the router and a cellular one. |
| `neigh.txt` | the router `REACHABLE` on wlan0. |

The tests make the other cases (year-less, truncated, uncovered, duplicated, missing sections) by editing these files
in memory, and each test checks that its edit applied.

**Private-looking values.** The files hold an SSID, BSSIDs, MAC and IP addresses, a package name and user ids. All are
invented. `TestWifiRecoveryPrivacy` checks that none of them reaches the reply or stderr, and checks first that the
fixtures hold them.
