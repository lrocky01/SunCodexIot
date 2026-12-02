# Public source publication

- Goal: Publish a sanitized, independently versioned source preview to lrocky01/SunCodexIot under PolyForm Noncommercial 1.0.0, with prior written authorization required for commercial use outside its permitted purposes.
- Status: Completed. Public main and source-preview-2026.10.30 were pushed and verified against GitHub; repository web content was checked.
- Contents: Source, tests, public setup/architecture documentation, official license, commercial request process and third-party notices. Noto font glyph data uses SIL OFL; the M5Unified-derived battery approximation retains MIT terms.
- Validation: Mac regression and log tests, firmware display/controller/PTT/audio/input/standby sanitizer tests, 22 Python diagnostic tests, linked-backlight guard, fresh ESP-IDF build and Mac optimized build/signature passed. Markdown links and personal-data/credential checks passed.
- Source-only preview: Public Noto glyphs were rendered and compiled but not flashed to a real device. Deep standby, A wake/reconnect, one-hour automatic shutdown and sleep-current qualification remain pending.
- Privacy: New root history; no private development history, conversation identifiers, local user paths, hardware serials, raw logs, recordings, NVS, credentials, SDK or prebuilt installation binaries.
- Runtime: Publication performs no install, flash, app restart, permission change or device sampling.

## Mac reconnect update 2026-11-02

- Status: Completed source preparation and verification; this update is identified by the mac-v0.9.7 publication tag.
- Scope: Mac0.9.7/build23 connection cleanup, HFP-first recovery, stale callback/retry isolation and original safety thresholds. Firmware, fonts, license and running installed application are unchanged.
- Privacy: Current tree removes previously missed developer device binding constants, including diagnostic tools; public history is not rewritten. No private incident logs, process identifiers or conversation metadata copied.
- Validation: Public Mac core/reconnect regression tests, invalid/unconfigured binding checks, optimized Mac build/signature and both optional diagnostic-tool builds passed. Privacy and local link review passed; push main and mac-v0.9.7 together and verify the remote refs.

## Mac 0.9.12 · 2026-12-02

- 内容涵盖 HFP 优先准备、BLE 已连接时独立恢复 HFP，以及超长聊天和历史已完成聊天的状态读取。公开版继续从本机偏好获取蓝牙设备信息。
- 独立构建、签名验证、Mac 控制与重连回归、日志轮转测试通过。待机唤醒后的独立 HFP 重连仍待实物复测。
- 源码版本标签为 `mac-v0.9.12`。
