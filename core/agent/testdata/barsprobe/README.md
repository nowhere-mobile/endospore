# barsprobe fixtures (NWP-20261217-21)

SYNTHETIC. No device capture of `dumpsys statusbar` exists in this repository. Each file is written by hand from
the AOSP `StatusBarManagerService.dump` format (frameworks/base/services/core/java/com/android/server/statusbar):
one `  displayId=<n>` block per display with `    mDisabled1=0x<hex>` and `    mDisabled2=0x<hex>`
(`Integer.toHexString`), then `  mDisableRecords.size=<n>` and one `    [<i>] userId=.. what1=.. what2=.. pkg=..
token=..` line per record (`DisableRecord.toString`), then `mCurrentUserId`, `mIcons` and the tile requests.
`no-header.txt` is the older shape with no `displayId` line. The packages, tokens, icon slots and descriptions are
invented; the parser must never print any of them. The match against a real GrapheneOS dump is device proof debt.

`row.txt` holds the flags the backlog row read by hand on husky and lynx: `mDisabled1=0x7670000 mDisabled2=0x15`.

| File | Expected line |
| --- | --- |
| row.txt | `BARSPROBE d1=124190720 d2=21 recs=2` |
| two-displays-d1-first.txt | `BARSPROBE d1=124190720 d2=21 recs=1` |
| two-displays-d0-first.txt | `BARSPROBE d1=124190720 d2=21 recs=3` |
| clock-sysinfo.txt | `BARSPROBE d1=133627904 d2=21 recs=1` |
| no-header.txt | `BARSPROBE d1=124190720 d2=21 recs=0` |
| caps.txt | `BARSPROBE d1=0 d2=0 recs=99` |
| display1-only.txt | `BARSPROBE unread` |
| truncated.txt | `BARSPROBE unread` |
| bad-hex.txt | `BARSPROBE unread` |
| garbage.txt | `BARSPROBE unread` |
