# 安装与开始使用

[English](getting-started.md) · [文档目录](README.md)

## 准备条件与范围

- MC203SE 的 `A8A5:2255` USB 接收器，鼠标底部切到 **2.4G**。
  蓝牙正常不代表接收器正常；目前不适配有线 USB。
- macOS 和 Xcode Command Line Tools；缺少时运行 `xcode-select --install`。
  本地构建不需要完整 Xcode 或付费 Apple Developer 账号。
  构建目标为 macOS 13+，实机验证目前限于 Apple 芯片、macOS 26.6.2，其他组合尚未验证。
- 管理员安装权限、已登录的用户会话，以及驱动和 MC203SE 辅助功能授权。

目前没有设置界面或已发布的二进制安装包，需要从源码安装。保留源码目录，以便升级和卸载。
程序不刷固件，也不修改鼠标中保存的设置。避免让其他鼠标软件同时修改 MC203SE 的虚拟输出。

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
python3 scripts/setup-signing.py
make check
sh scripts/install.sh --check
sudo sh scripts/install.sh --install
sh scripts/session.sh enable
'/Library/Application Support/MC203SE/MC203SE.app/Contents/MacOS/mc203se' permissions
```

签名脚本会在登录钥匙串创建或复用 **MC203SE Local Development** 证书。
系统可能要求批准代码签名信任及私钥访问。后续升级继续使用同一个身份，避免辅助功能授权失效；
不需要每次构建都创建证书。私钥保留在钥匙串中，此身份与官方驱动的签名分别管理。

在「系统设置 → 隐私与安全性 → 辅助功能」启用 **MC203SE**。
如果列表中没有，点 **＋** 添加 `/Library/Application Support/MC203SE/MC203SE.app`。
需要给 MC203SE 本身授权，只给终端授权无效。

接收器服务全机共享，用户服务则按用户分别运行。每个需要增强功能的 macOS 用户都要在自己的登录会话中
运行 `sh scripts/session.sh enable` 并授予辅助功能权限。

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

再查看增强功能和配置状态：

```sh
mc203se='/Library/Application Support/MC203SE/MC203SE.app/Contents/MacOS/mc203se'
"$mc203se" status --json
```

确认 `receiver.receiver` 为 `forwarding`、`accessibility` 为 `true`、
`receiver.enhancements` 为 `active`，且 `error` 为空。
只有 `ok: true` 并不代表鼠标已经可用。先试左键和滚轮，再修改配置。

## 选择配置

全新安装使用[默认配置](../config/default.yaml)：左、右、中键保留原生行为，后侧键后退、前侧键前进，
并开启平滑滚动。后侧键靠近手掌，前侧键靠近滚轮。

从默认配置建立工作副本：

```sh
cp config/default.yaml "$HOME/mc203se.yaml"
```

**如果希望使用后侧键操作桌面手势，改用这个配置：**

```sh
cp config/examples/system-pointer.yaml "$HOME/mc203se.yaml"
```

此配置中，短按后侧键打开调度中心；按住后侧键并移动，连续操作调度中心／切换桌面。
中键保持原生，前侧键仍是前进。手势跟随系统指针位移，输入增益为 `0.95`。
按住 TAIDU 手势键期间，另一只鼠标或触控板也能推动手势；按键映射和滚轮仍只处理 TAIDU。

验证并应用选中的工作副本：

```sh
"$mc203se" config validate "$HOME/mc203se.yaml" --json
"$mc203se" config apply "$HOME/mc203se.yaml" --json
"$mc203se" status --json
```

松开按键，等手势和滚动结束，配置才会切换。`pending_revision` 为空表示没有等待应用的配置。
无效配置不会替换正在使用的配置。接受的配置保存在
`~/Library/Application Support/MC203SE/config.yaml`，下次登录继续使用。

以后修改前，先把这份已接受的配置复制到工作文件，再编辑、验证和应用。
只保存文件不会自动重载。不要直接编辑保存的启动配置，避免无效草稿影响下次启动。

完整字段、按键互换、单击／长按／方向手势和滚动速度见[配置参考（英文）](input-configuration.md)。

## 常见问题

| 现象 | 先检查 |
| --- | --- |
| 左右键失效 | 确认底部是 2.4G，松开所有键并移动；保存状态，若 forwarding 但按键无效，不要反复拔插 |
| 基本点击可用，手势失效 | 先看 `status --json` 的 `error`、`input_diagnostic` 和权限值，保存信息后再处理 |
| 辅助功能已开，状态仍为 false | 确认授权对象是安装目录中的 MC203SE；不要反复重建证书或清空授权 |
| 中键或原生侧键没有可见效果 | 这些按键由应用解释；原生侧键与“前进／后退”动作不同 |
| 滚动方向或速度不合适 | 修改 `scroll.reverse` 或 `pixels_per_step`；40 是平滑滚动的常规基础值 |
| 特定应用滚动与别处不同 | 检查 `applications` 例外；配置按指针下的应用选择 |

更多处理步骤和如何提供诊断信息见[排障指南（英文）](troubleshooting.md)。

## 升级

在原源码目录切换到需要的源码版本，保留原签名身份，运行：

```sh
git submodule update --init --recursive
make check
sh scripts/session.sh disable
sh scripts/install.sh --check
sudo sh scripts/install.sh --install
sh scripts/session.sh enable
```

务必按“停用用户服务 → 安装 → 重新启用”的顺序：`disable` 会删除该用户的服务配置，只有 `enable`
能恢复。其他已登录且启用了用户服务的用户，也要在各自会话中先停用，升级后再启用。

安装检查也要求用户服务已停止。检查失败时先处理错误；可以运行
`sh scripts/session.sh enable` 恢复原用户服务，再继续排查。安装失败时会恢复原来的应用和接收器服务程序，
并重新启动接收器服务。之后如果 `scripts/status.sh` 仍显示 `org.mc203se.adapter: not loaded`，运行
`sudo launchctl bootstrap system /Library/LaunchDaemons/org.mc203se.adapter.plist` 启动它。
因断电等原因中断的安装，再次运行安装命令即可完成。
安装成功后按[接入并确认](#接入并确认)检查状态；已连接的接收器会自动尝试接管。
正常升级不需要重置辅助功能；只有证书丢失或主动更换身份，才进行[签名迁移（英文）](troubleshooting.md#signing-or-upgrade-errors)。

## 卸载

在源码目录运行：

```sh
sh scripts/session.sh disable
sudo sh scripts/uninstall.sh
```

其他已登录用户需先停用各自的用户服务；未登录用户的服务配置由卸载脚本删除。
然后重插接收器，交还 macOS 原生处理；原来的按键问题可能再次出现。
卸载保留已保存的 YAML 和共享的官方 Karabiner 驱动，其他软件还在使用该驱动时应保留它。
