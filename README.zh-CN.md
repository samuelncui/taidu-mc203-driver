# TAIDU MC203SE macOS 驱动

[English](README.md)

让 **MC203SE 的 2.4G USB 接收器**在 macOS 上正常使用，并通过 YAML 配置按键、
平滑滚动和桌面手势。这是独立的实验性项目，使用带官方签名的 Karabiner
VirtualHIDDevice 驱动，不刷固件，也不修改鼠标中保存的按键设置。

- [安装与开始使用](docs/getting-started.zh-CN.md)
- [按键、手势和滚动配置参考（英文）](docs/input-configuration.md)
- [完整排障指南（英文）](docs/troubleshooting.md)

目前仅支持 `A8A5:2255` 的 2.4G 接收器；有线 USB 和蓝牙不在适配范围内，
DPI 切换键保留硬件功能。暂无设置界面或已发布的二进制安装包，需要从源码安装。
服务会在启动、睡眠唤醒和重新连接后自动尝试恢复。
已被 macOS 初始化的接收器能否恢复，以及长期使用的可靠性，仍在验证中。

开发相关内容见[贡献入口](CONTRIBUTING.md)。项目代码使用 [MIT 许可证](LICENSE)，
依赖保留[第三方声明](THIRD_PARTY.md)。本项目与钛度、Karabiner 和 Mac Mouse Fix 无隶属关系。
