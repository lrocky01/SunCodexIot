# Public source publication

- Goal: Publish a sanitized, independently versioned source preview to lrocky01/SunCodexIot under PolyForm Noncommercial 1.0.0, with prior written authorization required for commercial use outside its permitted purposes.
- Status: Completed. Public main and source-preview-2026.10.30 were pushed and verified against GitHub; repository web content was checked.
- Contents: Source, tests, public setup/architecture documentation, official license, commercial request process and third-party notices. Noto font glyph data uses SIL OFL; the M5Unified-derived battery approximation retains MIT terms.
- Validation: Mac regression and log tests, firmware display/controller/PTT/audio/input/standby sanitizer tests, 22 Python diagnostic tests, linked-backlight guard, fresh ESP-IDF build and Mac optimized build/signature passed. Markdown links and personal-data/credential checks passed.
- Source-only preview: Public Noto glyphs were rendered and compiled but not flashed to a real device. Deep standby, A wake/reconnect, one-hour automatic shutdown and sleep-current qualification remain pending.
- Privacy: New root history; no private development history, conversation identifiers, local user paths, hardware serials, raw logs, recordings, NVS, credentials, SDK or prebuilt installation binaries.
- Runtime: Publication performs no install, flash, app restart, permission change or device sampling.
