# akita — Google Pixel 8a

`akita` is the device-tree **codename** for the Pixel 8a (Google's name; used by GrapheneOS + the build:
`lunch akita-cur-user`, `vendor/google_devices/akita`, `os-akita`). It is on the `zuma` platform (Tensor G3) with `husky` (8 Pro), but has a kernel of its own, `akita`.
This dir is the **device tier** (see AGENTS.md "Repository layout") under the Endospore (GrapheneOS) edition — only the
bits hardcoded to *this* device.

Status: **released from 0.5.68** (`docs/product-decisions.md`, 2026-12-30). Added by `NWP-20261224-43`; everything here is
frankel's except `os-ref` and `support-end`. The tested phone of its chip is `husky`, which is enough (the same
file, 2026-12-26). It has no dex2oat core pin of its own.
Not run on this model before 0.5.68. The first to have one looks at: the 5x5 home and page 2 on this
screen, the gate's clock and shade, relock, SIM, fingerprint.
