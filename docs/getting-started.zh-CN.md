# 安装与开始使用

[English](getting-started.md) · [文档目录](README.md)

## 准备条件与范围

- MC203SE 的 `A8A5:2255` USB 接收器，鼠标底部切到 **2.4G**。
  蓝牙正常不代表接收器正常；目前不适配有线 USB。
- macOS 和 Xcode Command Line Tools；缺少时运行 `xcode-select --install`。
  本地构建不需要完整 Xcode 或付费 Apple Developer 账号。
  构建目标为 macOS 13+，实机验证覆盖 Apple 芯片上的 macOS 26 和 27，其他组合尚未验证。
- 管理员安装权限，以及驱动扩展的授权。

目前没有设置界面或已发布的二进制安装包，需要从源码安装。保留源码目录，以便升级和卸载。
程序不刷固件，也不修改鼠标中保存的设置。

## 安装官方驱动

从 [Karabiner VirtualHIDDevice 8.6.0 官方发布页](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice/releases/tag/v8.6.0)
下载并安装软件包。本项目要求 **软件包 8.6.0 / 驱动 1.8.0**，其他版本不能通过安装检查。
不需要安装完整的 Karabiner-Elements。

按照[驱动安装说明](../deps/karabiner/README.md#usage)，运行：

```sh
/Applications/.Karabiner-VirtualHIDDevice-Manager.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager activate
```

按 macOS 提示批准扩展。近期系统的入口是「系统设置 → 通用 → 登录项与扩展 → 驱动程序扩展」，
其他系统以弹窗指引为准。开发者为 Fumihiko Takayama / org.pqrs。
无需关闭 SIP 或降低系统安全性。

## 构建与安装 MC203SE

在终端中以普通登录用户运行以下命令，只有安装那一步使用 `sudo`：

```sh
git clone --recurse-submodules https://github.com/samuelncui/taidu-mc203-driver.git
cd taidu-mc203-driver
make check
sh scripts/install.sh --check
sudo sh scripts/install.sh --install
```

接收器服务全机共享，不需要按用户设置，也不需要辅助功能权限。

如果 Karabiner-Elements 或其他软件已经在运行共享的 Karabiner 守护进程，MC203SE 直接使用它，
不再启动自己的守护进程。之后卸载了该软件时，重新执行[升级](#升级)步骤，由 MC203SE 自行启动守护进程。

## 接入并确认

鼠标保持 2.4G，在源码目录运行：

```sh
sh scripts/status.sh
```

接收器尚未连接时直接插入，已经连接则无需先拔出。松开所有鼠标键，轻轻移动一下。
服务也会尝试接管已经连接的接收器，并在唤醒或输出中断后恢复。
`STATE forwarding` 表示已经开始转发输入，还需确认实际点击和滚轮可用。
如果接收器已被 macOS 初始化，自动接管可能只恢复移动，按键仍然无效。
请先保留状态，再重插接收器一次并确认实际点击；若仍无效，报告结果，不要重复相同步骤。

## 按键、手势和滚动

本程序原样转发移动、滚轮和五个按键：左键、右键、滚轮按下，以及作为鼠标第 4、5 键的两个侧键。
DPI 切换键保留硬件功能。侧键是否触发前进／后退由各应用决定。

macOS 看到的输入来自 Karabiner 虚拟鼠标（厂商 ID `0x16C0`，产品 ID `0x27DA`），而不是 TAIDU 接收器。
需要手势、按键映射或平滑滚动时，使用能识别这只虚拟鼠标的鼠标软件。
Mac Mouse Fix 2.2.6 和 3.1.0 只接管 USB 和蓝牙鼠标，会忽略它；
自行构建的 Mac Mouse Fix 2 辅助程序需要改动一处，见[设计说明（英文）](../.agents/design.md#gestures-and-scrolling)。

## 常见问题

| 现象 | 先检查 |
| --- | --- |
| 左右键失效 | 确认底部是 2.4G，松开所有键并移动；保存状态，若 forwarding 但按键无效，重插接收器一次，不要反复拔插 |
| 中键或侧键没有可见效果 | 这些按键由应用解释；在普通网页链接上试中键，在浏览器里试侧键 |
| 手势或平滑滚动不起作用 | 这些功能由另外安装的鼠标软件提供；确认它识别了虚拟鼠标 |

更多处理步骤和如何提供诊断信息见[排障指南（英文）](troubleshooting.md)。

## 升级

在原源码目录切换到需要的源码版本，运行：

```sh
git submodule update --init --recursive
make check
sh scripts/install.sh --check
sudo sh scripts/install.sh --install
```

检查失败时先处理错误再安装。安装失败时会恢复原来的接收器服务程序并重新启动它。
之后如果 `scripts/status.sh` 仍显示 `org.mc203se.adapter: not loaded`，运行
`sudo launchctl bootstrap system /Library/LaunchDaemons/org.mc203se.adapter.plist` 启动它。
因断电等原因中断的安装，再次运行安装命令即可完成。
安装成功后按[接入并确认](#接入并确认)检查状态；已连接的接收器会自动尝试接管。

## 卸载

在源码目录运行：

```sh
sudo sh scripts/uninstall.sh
```

然后重插接收器，交还 macOS 原生处理；原来的按键问题可能再次出现。
卸载保留共享的官方 Karabiner 驱动，其他软件还在使用该驱动时应保留它。
