<p align="center">
  <img src="Assets/BiLiDropWatchIcon.svg" width="128" height="128" alt="BiLiDropWatch Icon" />
</p>

<h1 align="center">BiLiDropWatch</h1>

<p align="center">
  面向 <strong>Apple Silicon Mac</strong> 的原生哔哩哔哩直播掉宝工具
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-blue.svg" alt="License: GPL-3.0" /></a>
  <img src="https://img.shields.io/badge/Platform-macOS%2014.0%2B%20(Apple%20Silicon)-black.svg" alt="macOS 14.0+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-6.0-orange.svg" alt="Swift 6.0" />
</p>

---

不用一直开着浏览器挂直播。扫码登录、选好房间、点一下「开始挂宝」，关掉窗口放着就行——时间够了自己领奖，领完自己停。

## 界面截图

![挂宝主界面](Assets/Screenshots/dashboard.png)

## 功能

- **菜单栏后台挂机**：挂宝期间会自动防止电脑休眠；关闭主窗口不会中断，随时可以在顶部菜单栏看进度、领奖或停止。
- **自动领奖，领完就停**：支持开启全部达标后自动依次领取奖励，也可以在领完当前场次全部奖励后自动断开节省电量。
- **单账号或多账号挂宝**：应用内可扫码登录 B 站，也可导入 Cookie，登录凭据保存在 macOS 钥匙串里。一个账号可以直接开始，多个账号可在「账号」页勾选后一起挂宝。
- **自定义加速路数**：每个参与账号使用设定的 **1–1000 路**并发。比如 2 个账号各挂 50 路，总计 100 路。支持开播前等待、断网重连和登录过期提醒，奖励可按场次查看。
- **原生 Mac 体验**：Swift / SwiftUI 原生开发，支持浅色与深色模式，在 macOS 26+ 自动适配 Liquid Glass 工具栏，并内置 GitHub 新版本检查。

## 系统要求

- 搭载 Apple Silicon（M 系列芯片）的 Mac（仅支持 `arm64`）
- macOS 14.0 Sonoma 或更高版本

## 安装

### 下载安装包

1. 前往 [Releases](https://github.com/MiohalationM/BiLiDropWatch/releases) 下载 `.dmg`，打开后将 `BiLiDropWatch.app` 拖进「应用程序」文件夹。
2. 打开 BiLiDropWatch。如果 macOS 提示无法验证开发者，确认安装包来自上面的发布页，再前往「系统设置」→「隐私与安全性」，为 BiLiDropWatch 选择「仍要打开」。[Apple 安装说明](https://support.apple.com/en-us/102445)

### 自己编译

需要安装 **Xcode** 与 **XcodeGen**（`brew install xcodegen`）：

```sh
# 无苹果开发者证书时直接本地编译（ad-hoc 签名）
./scripts/build-local.sh --adhoc

# 若你本机有 Apple Development 证书（可跨更新保留钥匙串登录态）
./scripts/build-local.sh

# 打开编译好的应用
open DerivedData/Build/Products/Release/BiLiDropWatch.app
```

运行测试：

```sh
swift test --package-path Core
```

## 说明

- 本软件为个人编写的开源小工具，与哔哩哔哩（Bilibili）及暴雪娱乐（Blizzard Entertainment）没有任何关联。
- 请合理设置路数并遵守平台规则，使用本软件产生的一切后果由使用者自行承担。

## 开源协议

Copyright © 2026 **Miohalation**  
基于 [GNU General Public License v3.0 (GPL-3.0)](LICENSE) 开源。
