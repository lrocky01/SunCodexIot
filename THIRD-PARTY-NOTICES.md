# 第三方材料与许可

项目的非商业条款仅覆盖版权所有者有权许可的原创内容。第三方材料不因放在本仓库中而改用非商业许可。

## 固定界面字体点阵

`firmware/hfp-ble-probe/main/display_font.h` 是从 **Noto Sans CJK SC Regular** 生成的固定字符点阵子集；字形数据按 **SIL Open Font License 1.1** 分发，不受本项目非商业限制。完整上游版权及许可原文保存在 [third_party/noto-cjk/OFL.txt](third_party/noto-cjk/OFL.txt)，来源和校验和见同目录 `provenance.json`。

公开仓库不含原字体文件或 macOS 系统字体派生的旧点阵；只含重新生成的 Noto 字形子集。Mac 动态标题使用系统字体在本机运行时渲染，不随项目分发系统字体文件。

普通构建无需重新生成。若固定界面新增字符，请从 [Noto CJK 官方仓库](https://github.com/notofonts/noto-cjk) 获取许可兼容的字体并核对 provenance 中的哈希，使用独立 Python 环境：

```sh
python3 -m venv .venv
.venv/bin/pip install Pillow
.venv/bin/python tools/generate-display-font.py --font /absolute/path/NotoSansCJKsc-Regular.otf
```

生成器负责栅格化，不替用户取得所选字体的再分发权。使用其他字体时，必须同步更新生成文件的来源、版权、许可证和 provenance，不能沿用当前 Noto 许可注释。保留所需许可与署名；不要把字体本身单独收费销售或使用上游保留字体名命名修改字体。

## ESP-IDF 与底层组件

固件通过固定版本的 [Espressif ESP-IDF](https://github.com/espressif/esp-idf) 构建。SDK 及其组件未放入本仓库；`tools/setup-sdk.sh` 从上游获取。SDK 主体使用 Apache-2.0，具体组件、蓝牙库及其他外部材料可能有不同许可证，以相应版本上游文件为准。项目的非商业条款不改变 SDK 的授权。

如果再分发链接后的固件、SDK 或第三方代码，需要一并履行所含组件的版权、NOTICE 和许可义务。首次公开发布提供项目源码，不发布链接 SDK 的固件二进制。

## M5Unified 电量估算

`firmware/hfp-ble-probe/main/power_core.c` 的 `estimate()` 电压近似参考了 [M5Stack M5Unified](https://github.com/m5stack/M5Unified) 中的 AXP192 电量估算。该上游派生部分保留 **MIT License**，版权声明为 `Copyright (c) 2021 M5Stack`，完整许可见 [third_party/m5unified/LICENSE](third_party/m5unified/LICENSE)。项目自身增加的读取、滤波、状态检查和控制实现不因此自动改变许可。第三方原有商用许可不受本项目的非商业条款限制。

## 开发和系统依赖

Mac 使用 Apple SDK 与系统框架，未复制系统框架源码或二进制。字体生成工具可使用 Pillow；Pillow 未随项目分发，遵守其上游许可证。SDK 构建工具及依赖同样由用户从各自上游取得。

OpenAI、Codex、M5Stack、StickC、Espressif、ESP32 等名称用于说明兼容目标，不表示项目拥有这些商标，也不表示得到这些厂商背书。
