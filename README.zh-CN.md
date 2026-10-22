# TAIDU MC203SE macOS driver

[English](README.md)

面向钛度 MC203SE **2.4 GHz USB 接收器（`A8A5:2255`）**的 macOS 驱动适配器，
提供 YAML 按键配置、桌面动作与滚动控制，通过官方签名的 Karabiner VirtualHIDDevice
驱动转发鼠标输入。本项目独立且处于实验阶段，与钛度、Karabiner、Mac Mouse Fix 无隶属关系。

尚未发布的当前实现以 **Mac Mouse Fix 2.2.5** 的输入功能为目标，并增加显式原生直通和原生按键互换。
输入转发、原生按键互换、桌面／媒体动作和增强滚动已有实机验收；系统位移模式下，
增益 0.95 的连续手势也已通过。配置、识别和故障路径有自动测试，操作组合、长期运行
及设备生命周期仍需实机检查。详见[验证记录](docs/validation.md)与
[输入功能参考](docs/input-configuration.md)。

## 支持范围

仅支持匹配的 2.4 GHz 接收器。未声称支持有线 USB、蓝牙、其他接收器布局或其他鼠标。
DPI 保持硬件行为；DPI 键重映射尚未验证，配置校验会拒绝该设置。
程序不写入固件或鼠标的持久配置。

| 配置名称 | 物理位置 | 默认行为 |
| --- | --- | --- |
| `left`、`right` | 主左右键 | 原生按下/释放与拖动 |
| `middle` | 滚轮按下 | 原生按下/释放与拖动 |
| `rear_side` | 靠近手掌的侧键 | 后退动作 |
| `front_side` | 靠近滚轮的侧键 | 前进动作 |
| `dpi` | DPI 切换键 | 既有硬件行为 |

配置支持单击/双击/三击、各点击级别后的长按、键盘修饰键和按顺序按住的鼠标修饰键；
调度中心、应用程序窗口、显示桌面、启动台、查询、前后导航、缩放、切换空间、生成鼠标点击、
键盘快捷键及八种 Apple 媒体/系统键；连续的调度中心与空间拖动；平滑/反向滚动、直接设置 `pixels_per_step`（20–80）、
Shift 横向滚动、Command 双指缩放，以及依据指针下应用选择的滚动覆盖设置。
这些是已实现、仍需上述验收的功能类别；3.x 专属功能不在目标内。

## 环境要求

- Xcode **Command Line Tools**。本地构建无需完整 Xcode 应用或付费开发者身份。
- 官方 [Karabiner VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice)
  **安装包 8.6.0 / 驱动 1.8.0**，已安装并在系统设置中批准。
  安装脚本检查官方签名身份和准确版本。
- 安装接收器服务需要管理员权限；桌面动作和增强滚动需要已登录的用户会话，
  并由用户手动授予辅助功能权限。

开发与既有实机检查使用 Apple silicon、macOS 26.6.2。其他系统版本与硬件尚未实机验证。
可安装的本机构建使用保存在用户钥匙串中的固定证书；另行安装的 Karabiner DriverKit 扩展和守护进程已具有官方签名。
无需修改 SIP 或降低系统安全性。项目不提供设置 GUI。

## 构建与安装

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

`make check` 构建 `build/mc203se`、`build/MC203SE.app`、root 接收器与探针，
运行离线测试、静态分析和打包检查。以普通用户运行；该命令不捕获 USB 或注入输入。
安装脚本把接收器和会话应用放到 `/Library/Application Support/MC203SE`。
以当前登录用户运行 `session.sh enable`，启用会话助手并设置登录启动。
按权限提示，在**系统设置 → 隐私与安全性 → 辅助功能**中启用 **MC203SE**。

签名设置只需执行一次，无需 sudo。脚本在登录钥匙串中创建或复用
**MC203SE Local Development**，仅信任该证书用于代码签名，
将公开指纹保存到被 Git 忽略的 `.local-signing.mk`。
macOS 可能要求批准证书信任，以及允许 `codesign` 使用私钥。
后续重建保留同一身份；已有配置对应的身份丢失时，脚本会拒绝静默生成替代证书。
私钥和导出的身份不能加入 Git。自签名身份用于本地源码构建，不用于公开分发。
离线 CI 可不执行设置、使用临时签名构建，但安装器会拒绝这类包。

普通升级必须满足已安装程序的完整证书约束，签名失败不会退回临时签名。
有意迁移身份（包括首次从旧临时签名升级）时，需在 `--check`、`--install`
后显式添加 `--allow-signing-change`。迁移后，在辅助功能中移除旧 MC203SE，
重新添加 `/Library/Application Support/MC203SE/MC203SE.app` 并开启一次，
确认 `status --json` 显示 `accessibility: true`。
之后使用同一证书的普通升级保持同一身份；重复切换旧条目的开关不能修复签名不匹配。
安装器不会自动重置或改写 TCC 权限。

升级前，请先以登录用户运行 `sh scripts/session.sh disable`，再重新运行安装脚本；
安装后重新启用会话助手。

检查两部分服务：

```sh
sh scripts/status.sh
sh scripts/session.sh status
'/Library/Application Support/MC203SE/MC203SE.app/Contents/MacOS/mc203se' status --json
```

**等待 root 服务就绪后重新插入接收器。** 出现 `STATE needs-replug` 或
`STATE waiting-for-receiver` 后，保持鼠标处于 2.4 GHz 模式，重新插入接收器。
`STATE acquired` 表示捕获成功；释放所有按键后移动鼠标，打开转发门控。
`STATE forwarding` 表示已开始转发。服务启动、睡眠唤醒或捕获丢失后可能需要再次插拔；
程序不会自动恢复已经初始化的接收器。详见 [USB 设计与证据](docs/design.md)。

## 配置

[默认配置](config/default.yaml) 保留原生中键，前侧键为前进、后侧键为后退。
沿用 MMF 2.2.5 的滚动默认值：启用平滑滚动、反转 macOS 滚轮方向，
`pixels_per_step: 40`，启用 Shift 横向滚动和 Command 缩放。
Adobe Photoshop、Photoshop Elements、Reader 默认关闭这三项滚动功能；Preview 只关闭平滑滚动。
提供 `applications` 列表会替换默认覆盖；`applications: []` 清空覆盖。
CLI 校验并应用配置文件，无需重启 USB 捕获：

```sh
mc203se='/Library/Application Support/MC203SE/MC203SE.app/Contents/MacOS/mc203se'
"$mc203se" config validate config/default.yaml --json
"$mc203se" capabilities --json
"$mc203se" config apply config/default.yaml --json
"$mc203se" status --json
```

`validate` 检查配置结构，不检查实时权限或应用行为。
`capabilities` 和 `permissions` 查询正在运行的会话助手，权限结果对应实际执行动作的进程。
`apply` 检查运行时要求，
等待按键、手势与滚动空闲后切换。通过 `status` 查看生效与待应用的版本标识。
无效更新保留当前配置。会话助手将接受的配置保存至
`~/Library/Application Support/MC203SE/config.yaml`。

原生前侧键与中键互换可使用[完整示例](config/examples/native-button-swap.yaml)：

```yaml
version: 1
buttons:
  front_side: {mode: button, target: middle}
  middle: {mode: button, target: front_side}
```

`mode: button` 把实际按下/释放转发为目标原生鼠标键，保留长按和拖动，不增加识别等待。
目标只解析一次，因此支持互换；多个物理键指向同一目标时，全部释放后才释放目标。
`mode: passthrough` 转发该物理键自身的原生输入。
原生侧键输出是鼠标按钮 4/5，应用响应可能与前进/后退动作不同。
原生模式不能同时配置消耗输入的动作绑定，也不能用作按住的鼠标修饰键。

`mode: remap` 根据 `gestures.motion_source` 选定的有序输入流识别动作。
`middle_click` 与 `original_click` 在识别完成后生成点击，
不能保留实际长按。与 MMF 2.2.5 一致，仅作为潜在鼠标修饰键使用的按键，没有显式点击绑定时
不会产生独立动作。提供 `bindings` 会替换全部内置绑定；省略时保留默认绑定，
但显式原生模式会移除对应默认动作。其他示例：
[原生中键与应用覆盖](config/examples/native-middle.yaml)、
[点击/长按/拖动与修饰键](config/examples/gestures.yaml)、
[全部动作类别](config/examples/full-coverage.yaml)。

[四方向手势](config/examples/directional-gestures.yaml) 可为向上、下、左、右拖动分别配置动作，
识别方向后在松开时执行一次。同一触发条件下，四方向动作与连续拖动不能混用，同方向不能重复绑定；
配置校验会指出冲突，拒绝应用并保留当前配置。

部分桌面动作使用 macOS 私有手势/CGS API。符号动作会**临时修改系统热键绑定**，
约 50 毫秒后或取消时恢复先前值。不支持的动作会报告错误，不会替换成其他功能。
具体系统版本上的行为仍需验收。请避免让其他鼠标工具同时转换同一个虚拟鼠标输出。

## 限制、诊断与卸载

接收器把原生按键与私有标记（HID 按钮 6/7/8）送入虚拟 HID。同时在位移拆分前，
通过已有的认证套接字把完整输入帧交给会话助手识别按键与手势。
默认 `receiver` 模式下，其他鼠标及全局 CG 移动事件不能提供手势距离。
`gestures.activation_counts` 默认为 50，`gestures.full_swipe_counts` 默认为 1200，
单位为原始计数，随 DPI 改变，不声称等同于 MMF 的系统指针单位；数值越小越灵敏。
普通光标和滚轮继续使用既有路径。

可选的[系统位移配置](config/examples/system-pointer.yaml)使用 MMF 的 CG 指针位移及屏幕归一化：
`pointer_scale: 0.95` 将连续手势输入降低 5%，`activation_pixels: 7` 表示超过 7 个指针单位才启动拖动。
示例保留原生中键，将后侧键短按设为调度中心、后侧键拖动设为连续调度中心／桌面手势。
**按住 TAIDU 重映射键时，另一只鼠标或触控板的移动也可能推动手势**；按键与滚轮仍限定来源。
每种模式都在同一有序流中识别按下、移动和释放，系统模式不会再次叠加接收器原始位移。

限定来源的 CGHID tap 隐藏私有标记、投送未被规则消耗的原生回退按键，并转换滚轮。
匿名系统按钮必须与目标 HID 记录按时间戳、按钮和按下／松开精确匹配；匿名回退拖动修正
还需事件声明未合并。其他设备、来源冲突或无法匹配的事件保持原样。不会从 X/Y 推断滚轮来源。
输入 IPC 单向、非阻塞，只传初始状态、按键变化及 receiver 模式下重映射键按住时的移动；
普通移动和滚轮状态不变时不会追加消息，也不等待助手确认。

`status --json` 分别报告所选输入流中的按键／移动／拖动，以及有来源的系统滚轮输入。
观察到过不代表保证后续完整投递。无效报告、设备生命周期故障或标记路由队列溢出会明确停止
增强处理，并尽可能释放自己已投送的回退按键。已完成检查及剩余实机验收见
[验证记录](docs/validation.md)。

接收器的有符号 16 位位移拆分为均衡的有符号 8 位报告，不丢弃总位移。
拆分可能影响加速度和时序；项目不承诺手感完全一致或零延迟。队列和超时有界，
但守护进程确认入队不等于应用收到输入，也不是端到端延迟上限。原生映射保留 HID 长按状态。
助手丢失时保留其释放路径，已被消耗的来源在物理释放前继续抑制；已经拦截的点击不一定能够重建。
tap 依赖辅助功能权限、唯一匹配的虚拟设备，以及私有来源 API。
tap 或来源故障会停止新的增强处理，不能保证正在传递的点击无损恢复。

本项目尚未发布，不保留旧配置或内部协议的兼容路径。接收器和会话应用应一起重新构建、安装。

诊断通过 macOS 统一日志记录生命周期状态与汇总计数，不包含网络遥测或原始按键日志。
请勿在公开 issue 中附上个人输入捕获、设备序列号或私密配置。
有限时长的 HID 按键观察方法见[验证记录](docs/validation.md)。

```sh
sh scripts/session.sh disable
sudo sh scripts/uninstall.sh
```

重新插入接收器可恢复原生 USB 绑定，原始按键故障可能重新出现。
卸载会保留共享的官方 Karabiner 安装包。

项目代码采用 [MIT 许可证](LICENSE)，依赖与改编源码保留[各自声明](THIRD_PARTY.md)。
MMF 2.2.5 的许可不涵盖后续版本。检查方法与安全复现要求见[贡献指南](CONTRIBUTING.md)。
