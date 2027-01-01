# mustang — Google Pixel 10 Pro XL

`mustang` is the device-tree **codename** for the Pixel 10 Pro XL (Google's name; used by GrapheneOS + the build:
`lunch mustang-cur-user`, `vendor/google_devices/mustang`, `os-mustang`). It is on the `laguna` platform with `frankel` (Pixel 10)
and `blazer`, and the three share one kernel (`muzel`, 6.18). This dir is the **device tier** (see AGENTS.md
"Repository layout") under the Endospore (GrapheneOS) edition — only the bits hardcoded to *this* device.

Status: **released from 0.5.68** (`docs/product-decisions.md`, 2026-12-30). Added by `NWP-20261224-39`; everything here is
frankel's except `os-ref` and `support-end`. The tested phone of its chip is `frankel`, which is enough (the
same file, 2026-12-26).
Not run on this model before 0.5.68. The first to have one looks at: the 5x5 home and page 2 on this
screen, the gate's clock and shade, relock, SIM, fingerprint.
