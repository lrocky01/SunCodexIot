# 安装与设备验证

请先阅读根目录 README 的版本限制和许可。Mini JoyC 全程保持安装；不要在长按 A 录音时操作摇杆。

## 首次安装固件

1. 在 Mac 上安装 Xcode Command Line Tools，克隆仓库并执行 `bash tools/setup-sdk.sh`。
2. 执行 `bash tools/idf.sh -B build-public build`，确认构建及固定2600mV背光检查通过。
3. 关闭正在使用串口的程序，USB连接手柄。通过 `ls /dev/cu.*` 找出本机实际串口，例如 `/dev/cu.usbserial-EXAMPLE`。下列示例值必须替换。
4. 首次安装需要本次构建对应的 bootloader、分区表和应用，使用 IDF 的构建配置统一刷写：

```sh
STICKC_PORT=/dev/cu.usbserial-EXAMPLE
bash tools/idf.sh -B build-public -p "$STICKC_PORT" -b 115200 flash
```

这会写入启动相关分区，必须先确认自己的设备和已有固件备份。不要执行全片擦除，也不写入项目之外的 NVS 或配对备份。首次安装不能仅凭应用偏移假设原有分区表兼容。

## 同一分区方案下升级应用

仅当设备已安装本项目且分区方案相同时，可只写应用分区、保留现有启动程序、分区表与配对数据：

从仓库根目录执行，镜像使用绝对路径，避免包装器切换工作目录后指向错误位置：

```sh
STICKC_PORT=/dev/cu.usbserial-EXAMPLE
STICKC_IMAGE="$PWD/firmware/hfp-ble-probe/build-public/stickc_hfp_ble_probe.bin"
bash tools/idf.sh esptool --chip esp32 --port "$STICKC_PORT" --baud 115200 \
  --after hard_reset write_flash --flash_mode dio --flash_freq 40m --flash_size 4MB \
  0x10000 "$STICKC_IMAGE"
```

看到 `Hash of data verified` 后退出刷机工具。若仍停在下载模式，拔 USB，长按电源约6秒关机，等5秒后重新开机。刷后优先通过蓝牙及实体屏幕检查，不反复打开串口；部分 USB 串口的 DTR/RTS 会触发复位。

## Mac 与日常验证

按 README 构建和安装 App；它不会自动开启控制。配对手柄，授权系统所需权限，设置 Codex 按住听写快捷键，再启用控制。

- 先关闭倾斜，只试摇杆四向、松手停止和中心单击。
- 双击 B，以舒服握姿静止定中心，验证倾斜四向和回中停止。
- 点击测试用 Codex 聊天输入框，长按 A，看到录音提示后说话，松开后确认只留草稿。
- 用鼠标切换两个聊天，检查文字标题、空闲/运行中与额度。未知可能表示当前证据不完整；它不等同于空闲。
- 最后拔 USB，检查上述操作及屏幕仍可使用。A 单击会接受建议或发送已有草稿，验收时不要误按。

显示电量是电压估算，不是校准后的剩余容量。深待机、A唤醒及1小时关机尚待公开版实物确认，不能以屏幕熄灭单独认定已经深睡眠。
