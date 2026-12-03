<p align="center">
  <img src="Assets/BiLiDropWatchIcon.svg" width="128" height="128" alt="BiLiDropWatch Icon" />
</p>

<h1 align="center">BiLiDropWatch</h1>

<p align="center">
  面向 <strong>Apple Silicon Mac</strong> 的原生 Swift 6 / SwiftUI 哔哩哔哩直播掉宝助手
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-blue.svg" alt="License: GPL-3.0" /></a>
  <img src="https://img.shields.io/badge/Platform-macOS%2014.0%2B%20(Apple%20Silicon)-black.svg" alt="macOS 14.0+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-6.0-orange.svg" alt="Swift 6.0" />
</p>

---

## 核心特性

- **原生 macOS 界面与 Liquid Glass 适配**：针对 macOS 14+ 优化，在 macOS 26+ 自动启用原生 Liquid Glass 工具栏与滚动边缘柔化效果；采用原生 AppKit 滚动视图与三层 Bento 视觉层级，支持自适应浅色/深色模式与菜单栏常驻弹窗。
- **防休眠保活与后台挂宝**：挂宝期间自动申请系统防休眠与防 App Nap 令牌，关闭主窗口后仍可在菜单栏实时查看进度、领奖或停止。
- **多账号并行与钥匙串加密存储**：内置扫码登录提取 Cookie（支持手动导入 Cookie），使用 macOS Keychain 安全隔离存储；支持一键勾选多账号并行挂宝（按 UID 自动去重）与 `SESSDATA / bili_jct / DedeUserID` 权限预检。
- **可调并发与稳健心跳协议**：支持 **1–1000 路**自定义并发与错峰建连（兼容房间未开播等待、掉线重连、全部过期干净退出），并可设置**自动领奖**与**全部领完后自动停止**。
- **场次自适应与单卡/批量领奖**：按有效统计窗口自动聚焦当前场次并支持切换历史/后续日期标签，同时兼容「重新识别」与手动指定官方活动页 / 任务 ID 兜底。
- **内置版本检查**：可通过应用菜单 **BiLiDropWatch → 检查更新…** 或右上角帮助菜单直接查询 GitHub Releases 最新版本。

## 系统要求

- **硬件**：搭载 Apple Silicon（M 系列芯片）的 Mac（仅构建 `arm64`）
- **系统**：macOS 14.0 Sonoma 或更高版本（在 macOS 26+ 自动适配 Liquid Glass 外观）

## 安装与使用

### 方式一：下载 GitHub Releases 预编译包

1. 前往 [Releases](https://github.com/MiohalationM/BiLiDropWatch/releases) 下载最新版压缩包并将 `BiLiDropWatch.app` 拖入 `/Applications`。
2. 开源个人构建未经过付费 Apple Developer ID 公证，首次打开若系统提示“无法验证开发者”，请在终端执行一次后重新打开：
   ```sh
   xattr -dr com.apple.quarantine /Applications/BiLiDropWatch.app
   ```

### 方式二：从源码本地构建

需要安装 **Xcode** 与 **XcodeGen**（`brew install xcodegen`）：

```sh
# 1. 有本机 Apple Development 证书时（推荐，可跨版本保留钥匙串登录态）
./scripts/build-local.sh

# 2. 无开发者证书时使用 ad-hoc 签名构建
./scripts/build-local.sh --adhoc

# 启动编译产物
open DerivedData/Build/Products/Release/BiLiDropWatch.app
```

运行核心库单元测试：

```sh
swift test --package-path Core
```

## 开源声明与免责声明

- 本项目为开源非官方辅助工具，仅供技术学习与个人日常便利使用，与哔哩哔哩（Bilibili）及暴雪娱乐（Blizzard Entertainment）无任何关联。
- 请合理设置并发路数并遵守平台相关规则，使用本软件产生的一切后果由使用者自行承担。

## License

Copyright © 2026 **Miohalation**  
基于 [GNU General Public License v3.0 (GPL-3.0)](LICENSE) 协议开源。
