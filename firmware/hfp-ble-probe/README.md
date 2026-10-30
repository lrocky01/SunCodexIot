# StickC Plus HFP + BLE controller firmware

Target: M5StickC Plus with Hat Mini JoyC attached. ESP-IDF v5.5.6 is pinned by
`tools/setup-sdk.sh` and `tools/idf.sh`. The public source profile is
`0.10.1-dev1`; the Mac companion source is `0.9.6`.

See the [project README](../../README.md), [installation guide](../../docs/SETUP.md)
and [architecture](../../docs/ARCHITECTURE.md) before building or flashing.

The public fixed-screen glyph subset uses Noto Sans CJK SC Regular under SIL
OFL 1.1; see [third-party notices](../../THIRD-PARTY-NOTICES.md). It has been
checked in host rendering tests and compiled, but not flashed to a physical
device for this public publication. Runtime title glyphs are rasterized by Mac.

Active controls and microphone coexistence were exercised on the original
device profile. Ten-minute deep standby, wake/reconnect and one-hour idle
poweroff still require physical validation. This source preview does not claim
full sleep or battery-runtime qualification.

The original project code is available for purposes permitted by PolyForm
Noncommercial 1.0.0. Commercial use outside those purposes requires prior
written authorization from the copyright holder. Third-party materials retain
their own terms.
