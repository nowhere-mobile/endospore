# komodo — Google Pixel 9 Pro XL

`komodo` is the device-tree **codename** for the Pixel 9 Pro XL (Google's name; used by GrapheneOS + the build:
`lunch komodo-cur-user`, `vendor/google_devices/komodo`, `os-komodo`). It is on the `zumapro` platform (Tensor G4) with `tegu` (9a)
and `stallion` (10a), but `komodo`, `caiman` and `tokay` have a kernel of their own, `caimito`. This dir is the **device
tier** (see AGENTS.md "Repository layout") under the Endospore (GrapheneOS) edition — only the bits hardcoded to *this* device.

Status: **released from 0.5.68** (`docs/product-decisions.md`, 2026-12-30). Added by `NWP-20261224-41`; everything here is
frankel's except `os-ref` and `support-end`. The tested phones of its chip are `tegu` and `stallion`, which is
enough (the same file, 2026-12-26). The kernel and the fingerprint sensor differ from theirs.
Not run on this model before 0.5.68. The first to have one looks at: the 5x5 home and page 2 on this
screen, the gate's clock and shade, relock, SIM, fingerprint.
