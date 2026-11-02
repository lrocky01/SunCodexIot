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

### Mac本机设备绑定

Mac伴随程序和可选诊断工具从本机偏好读取设备标识，不在公开源码内保存真实地址或标识。新用户须先绑定自己的手柄；不要将这些值提交到仓库。

1. 将自己的手柄开机，在系统蓝牙设置中配对并连接HFP。可用 `system_profiler SPBluetoothDataType` 查看该手柄的设备地址，注意不是Mac蓝牙控制器的地址。
2. 退出伴随程序，确保没有其他手柄采集器。构建并短时运行设备探测工具，在需要时长按手柄B打开配对窗口：

```sh
bash tools/build-mac-ble-probe.sh
firmware/hfp-ble-probe/build/mac/mac-ble-probe --seconds 15
```

工具会扫描指定服务并打印所发现设备的名称及 `id=`。请仅对自己已确认的手柄进行此步骤，系统出现配对提示时核对设备；不要对未知设备确认配对。探测结束退出后，将手柄的设备地址和这台Mac上的BLE UUID写入本机偏好：

```sh
# 下列值为示例，必须替换成自己的手柄地址和本机查询出的UUID。
defaults write local.suncodexiot.stickc-bridge controllerBluetoothAddress -string "AA:BB:CC:DD:EE:FF"
defaults write local.suncodexiot.stickc-bridge controllerPeripheralID -string "11111111-2222-4333-8444-555555555555"
```

3. 按README构建、安装并启动App。更换手柄或Mac后重新绑定，修改偏好后重启App生效。空值、占位零地址或零UUID不会启动连接。可选功耗和输入诊断工具同样使用该本机UUID，默认不运行。

### 功能验证

App不会自动开启控制。授权系统所需权限、设置Codex按住听写快捷键后启用控制。

- 先关闭倾斜，只试摇杆四向、松手停止和中心单击。
- 双击 B，以舒服握姿静止定中心，验证倾斜四向和回中停止。
- 点击测试用 Codex 聊天输入框，长按 A，看到录音提示后说话，松开后确认只留草稿。
- 用鼠标切换两个聊天，检查文字标题、空闲/运行中与额度。未知可能表示当前证据不完整；它不等同于空闲。
- 最后拔 USB，检查上述操作及屏幕仍可使用。A 单击会接受建议或发送已有草稿，验收时不要误按。

显示电量是电压估算，不是校准后的剩余容量。深待机、A唤醒及1小时关机尚待公开版实物确认，不能以屏幕熄灭单独认定已经深睡眠。
