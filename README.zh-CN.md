# PinchLaunchpad

[English](README.md)

用原生代码还原 macOS 旧版启动台，打开和关闭都用原来的四指、五指触控板手势。

macOS 26 用“App”页面取代了启动台。PinchLaunchpad 把全屏网格带回来，同时还原了旧版手势的分层逻辑：抓拢打开，第一次张开回到原来的窗口，再张开一次才显示桌面。

## 功能

- 全屏应用网格，背景为模糊后的桌面壁纸，支持分页、文件夹和搜索
- 拇指加三指或四指抓拢打开，动画跟随手指
- 张开关闭。系统的“显示桌面”手势保持开启，只在下一次张开时触发
- 拖动排序，把一个应用拖到另一个上面生成文件夹，文件夹可重命名
- 长按进入抖动模式，可把应用移到废纸篓
- 直接打字搜索，方向键移动，回车启动，Esc 关闭
- 旧启动台的数据库还在时，自动导入原来的页面和文件夹布局
- 开机自动启动，空闲时 CPU 占用接近 0
- 界面支持简体中文和英文
- 用 Swift 和 AppKit 编写，没有第三方依赖。不需要关闭 SIP，不修改系统文件

## 环境要求

- Apple 芯片的 Mac，带内建触控板或妙控板
- 只在 macOS 27.3 beta 上开发和测试过，其他版本（包括 macOS 26）未验证
- 编译需要 Xcode 命令行工具（`xcode-select --install`）

## 安装

目前没有编译好的安装包，需要从源码编译：

```bash
git clone https://github.com/michaelnightly/PinchLaunchpad.git
cd PinchLaunchpad
./scripts/build.sh --install
open /Applications/PinchLaunchpad.app
```

应用没有程序坞图标，也没有菜单栏图标。运行期间再次打开它会切换网格的显示，所以也可以把它放进程序坞点击使用。

## 系统设置

在 系统设置 > 触控板 > 更多手势 里：

- **关闭**系统自带的打开“App”的手势（拇指加三指抓拢），否则两边会同时打开。
- “显示桌面”保持**开启**，PinchLaunchpad 就是按它开着的情况设计的。

## 可选授权：让关闭更干净

网格显示期间，macOS 仍然能识别到你的张开手势，并开始把下面的窗口推开。不授权时，PinchLaunchpad 会检测到这一点，先把窗口推回原位再露出桌面，所以用张开手势关闭时有约 0.3 秒的停顿。

要去掉这个停顿，可以让应用在网格显示期间拦下系统手势。在 macOS 27.3 上，这需要在 系统设置 > 隐私与安全 > 系统与App保护覆盖 里添加 PinchLaunchpad。授权前请了解：

- macOS 会显示一长串警告，因为这项权限在技术上允许应用查看和控制所有输入。PinchLaunchpad 只用它做一件事：网格显示期间丢弃系统的抓拢、张开手势事件。代码在 `Sources/PinchLaunchpad/GestureTap.swift`。
- 默认的临时签名下，授权绑定的是当前这一份程序文件，每次重新编译都要重新授权。编译时把 `SIGN_IDENTITY` 设成自己的证书可以避免。
- 不授权也能正常使用，只是有上面说的短暂停顿。

## 实现方式

- 通过私有框架 `MultitouchSupport` 读取触控板原始触点，不需要任何权限。
- 需要撤销或触发“显示桌面”时，调用私有接口 `CoreDockSendNotification`。
- 可选的拦截功能是对程序坞手势事件的 `CGEventTap`。

以上都是私有接口，任何一次系统更新都可能让它们失效，也因此无法上架 Mac App Store。

## 命令行

可以给正在运行的实例发命令，方便用其他工具绑定快捷键：

```bash
/Applications/PinchLaunchpad.app/Contents/MacOS/PinchLaunchpad --cmd toggle
```

另外还有 `show` 和 `hide`。

## 文件位置

- 布局：`~/Library/Application Support/PinchLaunchpad/layout.json`
- 手势日志：`~/Library/Logs/PinchLaunchpad-gesture.log`

## 已知限制

- 只在一台机器上验证过（14 英寸 MacBook Pro，单显示器）
- 编译脚本不支持 Intel 芯片的 Mac
- 暂时没有设置窗口

## 许可证

GPL-3.0，见 [LICENSE](LICENSE)。

PinchLaunchpad 是独立项目，与 Apple 没有关联，也未获其认可。Launchpad 和 macOS 是 Apple Inc. 的商标。
