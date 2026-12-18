# Third-party licenses

This directory records the third-party components incorporated into this fork. Fila is distributed under `GPL-3.0-or-later`; the full text is in [../LICENSE](../LICENSE).

## hotd0g

| Field | Value |
| --- | --- |
| Component | `hotd0g` (AirBeep shim adaptation) |
| Upstream URL | https://github.com/lostfnm/hotd0g |
| Adaptation source | https://github.com/LinkPass888/AirBeep (`airbeep/Exploit/Hotd0gShim.{h,m}`) |
| License | `GPL-3.0-or-later` (full text: [hotd0g-GPL-3.0.txt](hotd0g-GPL-3.0.txt)) |
| Author / copyright | Copyright (C) 2026 Simon Münch (lostfnm) |
| Vendored location | `Packages/FilaKit/Sources/CFilaEscape/{Hotd0gShim.h,Hotd0gShim.m}` |

The vendored files keep their original copyright notices and GPL headers.

## worse_query

| Field | Value |
| --- | --- |
| Component | `worse_query` |
| Upstream URL | https://github.com/forcequitOS/worse_query |
| License | `GPL-3.0-or-later` (full text: [worse_query-GPL-3.0.txt](worse_query-GPL-3.0.txt)) |
| Author / copyright | Copyright (C) 2026 Taj C (forcequit) |
| Vendored location | `Packages/FilaKit/Sources/CFilaEscape/{worse_query.h,worse_query.m}` |

The vendored files keep their original copyright notices and GPL headers.

## GestaltAppGroupResolver

| Field | Value |
| --- | --- |
| Component | `GestaltAppGroupResolver` (App Group lookup helper) |
| License | `GPL-3.0-or-later` (full text: [hotd0g-GPL-3.0.txt](hotd0g-GPL-3.0.txt)) |
| Source | Adapted from the sandbox-escape implementation used alongside hotd0g and worse_query |
| Vendored location | `Packages/FilaKit/Sources/CFilaEscape/{include/GestaltAppGroupResolver.h,GestaltAppGroupResolver.m}` |

## blobswap

Sandbox-extension tokens for hotd0g can be issued by the [blobswap](https://github.com/YangJiiii/blobswap) helper app. No blobswap source code is vendored in this repository; Fila only imports tokens that the user pastes or copies into the app.
