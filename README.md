# SunCodexIot

把 **M5StickC Plus + Hat Mini JoyC** 变成 Mac 上的 Codex 无线控制器：摇杆移动鼠标、倾斜微调、按住说话，手柄屏幕同步当前聊天、运行状态和周用量。

**非商业用途免费；商业使用需版权所有者事先书面授权。**本项目采用 [PolyForm Noncommercial 1.0.0](LICENSE)，属于源码公开项目，不是允许任意商用的 OSI 开源许可。商业授权见 [COMMERCIAL-LICENSE.md](COMMERCIAL-LICENSE.md)。

## 功能

- BLE 负责摇杆、按键和屏幕状态，经典蓝牙 HFP 负责板载麦克风，两者同时使用。
- Mini JoyC 保持安装；A 长按期间暂停摇杆，为板载麦克风让出共享引脚，松开后恢复。
- 使用 Codex 原生听写：长按 A 开始，松开结束，只留下草稿。
- 自动跟随前台本机 Codex 聊天，显示中文标题、运行状态、周剩余额度与重置时间。
- 屏幕顶部显示时间与整机估算电量；低亮度、倾斜速度及按键方式固定。

| 操作 | 功能 |
| --- | --- |
| 摇杆 | 移动鼠标，松手停止 |
| 中心键 | 鼠标单击 |
| A 长按 / 松开 | 原生听写 / 结束并保留草稿，恢复摇杆 |
| A 单击 | 有灰字建议时接受为草稿；已有草稿时发送 |
| B 单击 | 切换最近完成的本机聊天 |
| B 双击 | 开关小幅倾斜微调，开启时保持舒服握姿定中心 |
| B 长按约 3 秒 | 打开配对窗口 |

**A 单击可能发送消息。**首次验收请先验证长按听写松开只留草稿，检查文字后再决定是否发送。

## 版本与验证范围

当前公开源码基于固件 **0.10.1-dev1**、Mac **0.9.7 / build 23**。活动控制、听写、中文名称与状态同步已有实物使用反馈；IPC 优先、生命周期事件补充，以及取消、失败、重启隔离具有自动回归测试。Codex 更新后会继续尝试现有协议，无法确认时显示未知，不靠版本白名单拦截。

Mac0.9.7修复蓝牙失效后旧连接对象挡住自动重连的问题，保留HFP优先、原有按键/听写/鼠标停止保护。真实设备上已确认同一进程清理失效传输并恢复连接，用户反馈操作正常；偶发BLE回执延迟仍未根治，详见[自动重连说明](docs/RECONNECT.md)。

公开版将固定界面字库换为 SIL OFL 许可的 Noto Sans CJK 点阵子集。它与原设备的字形不同，已单独构建和检查；公开版字库尚未刷入实物验证。动态聊天标题仍由 Mac 在运行时渲染为小位图，无需板端完整中文字库。

**10 分钟深待机、A 唤醒重连、连续闲置 1 小时关机及睡眠电流仍待实体验证。**相关代码标为开发状态，不承诺省电幅度。过往偶发蓝牙延迟和听写中断没有被宣布完全根治。

首次发布提供源码和构建方法，不包含私人开发历史、原始诊断文件、录音、账号信息、配对数据、SDK 或预编译安装包。

## 硬件与系统

- [M5StickC Plus](https://docs.m5stack.com/zh_CN/core/StickC-Plus)，ESP32 双模蓝牙版本；其他 StickC 型号未验证。
- [Hat Mini JoyC](https://docs.m5stack.com/zh_CN/hat/Hat_Mini_JoyC)，保持装在手柄上。
- 支持蓝牙的 Mac，macOS 14.2+；当前公开构建流程在 Apple Silicon Mac 验证。
- Codex 桌面端及已登录的本机 Codex CLI。额度来自本机 CLI 账户，应与桌面端账户保持一致。
- Xcode Command Line Tools、Git、Python 3；固件使用固定 ESP-IDF v5.5.6。

本项目是独立社区项目，与 OpenAI、M5Stack、Espressif 无隶属或官方认证关系。

## 构建 Mac 应用

```sh
git clone https://github.com/lrocky01/SunCodexIot.git
cd SunCodexIot
xcode-select --install  # 已安装时跳过
bash tools/build-mac-stickc-bridge.sh
```

构建输出 `mac/SunCodexIot.app`，只编译和本地签名，不启动或控制电脑。构建使用当前 Mac 架构；Intel Mac 尚未验证。

退出已运行的 SunCodexIot 后安装：

```sh
bash tools/install-mac-stickc-bridge.sh mac/SunCodexIot.app
open "$HOME/Applications/SunCodexIot.app"
```

安装器会备份旧包；它不自动授予权限或改变登录启动偏好。此构建为本地临时签名，未经过 Apple 公证。按系统提示核实来源、登记同一应用所需权限；重新构建后系统可能要求重新登记。不要为了安装关闭系统安全保护。

## 编译与刷入固件

```sh
bash tools/setup-sdk.sh
bash tools/idf.sh -B build-public build
```

SDK 由官方仓库下载并锁定到 v5.5.6 的固定提交；未随本项目再分发。显示字库已经生成并随源码提供，不需要额外安装字体即可编译。需修改固定界面字符时，见 [字体与第三方说明](THIRD-PARTY-NOTICES.md)。

刷机步骤及首次整机安装、仅升级应用分区的区别见 [安装指南](docs/SETUP.md)。不要把其他设备的整片备份或 NVS 写入自己的设备。

## 配对与原生听写

1. 先按[本机设备绑定步骤](docs/SETUP.md#mac本机设备绑定)配对并配置自己的手柄，然后启动 SunCodexIot 并启用控制。公开源码不绑定开发者设备；未配置时会显示 `Configure your controller binding first`。首次配对或唤醒后等待 HFP 与 BLE 都就绪。
2. 按 macOS 提示授权蓝牙及控制电脑所需的辅助功能权限。应用每次启动仍需手动启用控制。
3. 在 Codex 快捷键设置中，将“按住听写 / Hold to dictate / Push to talk”对应操作设为 **Control + Option + Shift + D**。应是按住生效的听写操作，而非实时语音聊天或单击切换录音。
4. 点击 Codex 消息输入框，长按 A，看到“录音中”再说话；松开等待转写。确认文字只留在草稿、摇杆恢复。
5. Mini JoyC 不需要拆卸。验证完成后可拔掉 USB，通过电池及两条蓝牙连接使用。

不同 Codex 版本的快捷键名称、窗口结构和内部消息可能变化。本项目保留格式、身份、会话及新鲜度校验，遇到未知状态不会猜测为空闲。详细原理见 [架构与隐私](docs/ARCHITECTURE.md)。

## 测试

```sh
bash tools/test-mac-ptt.sh
bash tools/test-mac-management.sh
bash tools/test-display.sh
bash tools/test-controller.sh
bash tools/test-ptt.sh
bash tools/test-audio.sh
bash tools/test-input-tx.sh
bash tools/test-standby.sh
python3 -m unittest discover -s tests
```

测试不配对设备、不发送 Codex 消息，也不改变已安装程序。固件主机测试使用 AddressSanitizer / UndefinedBehaviorSanitizer，不能代替实体硬件验收。诊断工具源码保留，日常启动不会自动运行额外采样。

## 许可与反馈

- 原创代码：[LICENSE](LICENSE) 与 [NOTICE](NOTICE)。
- 商业许可申请：[COMMERCIAL-LICENSE.md](COMMERCIAL-LICENSE.md)。
- 字体和依赖：[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。
- 问题反馈：[GitHub Issues](https://github.com/lrocky01/SunCodexIot/issues)。请提供版本和现象，不上传聊天正文、账号文件、密钥、配对数据、录音或未经检查的完整日志。

Free for purposes permitted by the PolyForm Noncommercial License. Commercial use outside those purposes requires prior written permission from lrocky01. Third-party licenses remain unchanged.
