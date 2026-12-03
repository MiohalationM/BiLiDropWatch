<p align="center">
  <img src="Assets/BiLiDropWatchIcon.svg" width="112" height="112" alt="BiLiDropWatch Icon" />
</p>

<h1 align="center">BiLiDropWatch</h1>

<p align="center">
  专为 <strong>Apple Silicon Mac</strong> 打造的原生 B 站直播掉宝工具<br />
  <sub>扫码登录、选好房间、关掉窗口放着就行——达标自动领奖，领完自动停</sub>
</p>

<p align="center">
  <a href="https://github.com/MiohalationM/BiLiDropWatch/releases/latest">
    <img src="https://img.shields.io/github/v/release/MiohalationM/BiLiDropWatch?display_name=tag&label=Release&color=16a34a" alt="Latest Release" />
  </a>
  <a href="https://github.com/MiohalationM/BiLiDropWatch/actions/workflows/ci.yml">
    <img src="https://github.com/MiohalationM/BiLiDropWatch/actions/workflows/ci.yml/badge.svg" alt="CI" />
  </a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B%20(Apple%20Silicon)-111827" alt="macOS 14.0+ Apple Silicon" />
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-GPL--3.0-2563eb" alt="License: GPL-3.0" />
  </a>
</p>

<p align="center">
  <a href="https://github.com/MiohalationM/BiLiDropWatch/releases/latest"><strong>下载最新版 (.dmg)</strong></a>
  &nbsp;&middot;&nbsp;
  <a href="#使用方式">使用方式</a>
  &nbsp;&middot;&nbsp;
  <a href="#从源码编译">从源码编译</a>
  &nbsp;&middot;&nbsp;
  <a href="https://github.com/MiohalationM/BiLiDropWatch/issues">问题反馈</a>
</p>

<br />

<p align="center">
  <img src="Assets/Screenshots/dashboard.png" width="880" alt="BiLiDropWatch 挂宝主界面" />
  <br />
  <sub>主窗口预览 · macOS 26 原生 Liquid Glass 工具栏，自适应浅色与深色模式</sub>
</p>

<br />

## 主要特性

<table>
  <tr>
    <td width="50%" valign="top">
      <strong>菜单栏后台挂机</strong><br />
      关闭主窗口不中断，挂宝期间自动防止 Mac 休眠；随时可在顶部菜单栏查看进度、领奖或停止。
    </td>
    <td width="50%" valign="top">
      <strong>自动领奖，领完就停</strong><br />
      按活动场次（如 <code>DAY1-2</code>、<code>DAY3</code>）清晰展示各档奖励，达标自动依次领奖，全部领完自动断开省电。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>单账号 &amp; 多账号挂宝</strong><br />
      支持应用内扫码登录或导入 Cookie，凭据安全存入 macOS 钥匙串。单号点开即用，多号勾选即可并行且独立领奖。
    </td>
    <td width="50%" valign="top">
      <strong>自定义 1–1000 路加速</strong><br />
      每个参与账号独立按设定路数运行（例如 2 个账号各挂 50 路，总计 100 路）；支持开播前等待、断网重连与登录过期提醒。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>纯原生 Mac 体验</strong><br />
      基于 Swift 6 / SwiftUI 与 AppKit 开发，原生惯性滚动与浅/深色外观，在 macOS 26+ 自动启用 Liquid Glass 顶栏。
    </td>
    <td width="50%" valign="top">
      <strong>轻量内置更新检查</strong><br />
      直接在应用菜单或「关于」窗口即可核对 GitHub Releases 新版本，不驻留任何额外后台更新进程。
    </td>
  </tr>
</table>

## 使用方式

**系统要求**：搭载 **Apple Silicon（M 系列芯片）** 的 Mac（仅 `arm64`），系统为 **macOS 14.0 Sonoma 或更高版本**（macOS 26+ 体验最佳）。

1. **安装应用**：前往 [Releases](https://github.com/MiohalationM/BiLiDropWatch/releases/latest) 下载最新的 `.dmg` 安装包，打开后将 `BiLiDropWatch.app` 拖进「应用程序」文件夹。
2. **登录账号**：打开应用，切到「账号」页扫码登录 B 站（或粘贴导入 Cookie）；有多个账号时勾选需要参与挂宝的账号。
3. **开始挂宝**：确认直播间号与并发路数后点击「开始挂宝」，可以直接关闭主窗口，让它在菜单栏安静运行。

> [!NOTE]
> 开源个人构建未经过付费 Apple 公证。首次打开如果 macOS 提示“无法验证开发者”，请确认安装包来自本仓库 [Releases](https://github.com/MiohalationM/BiLiDropWatch/releases)，再前往 **系统设置 → 隐私与安全性** 为 BiLiDropWatch 选择 **仍要打开**（详见 [Apple 官方说明](https://support.apple.com/en-us/102445)）。

## 从源码编译

需要本机已安装 **Xcode** 与 **XcodeGen**（`brew install xcodegen`）：

```sh
# 1. 无苹果开发者证书时直接本地编译（ad-hoc 签名）
./scripts/build-local.sh --adhoc

# 2. 有本机 Apple Development 证书时（重编后可保留钥匙串登录态）
./scripts/build-local.sh

# 打开编译好的应用
open DerivedData/Build/Products/Release/BiLiDropWatch.app
```

运行核心库单元测试：

```sh
swift test --package-path Core
```

<details>
<summary>打包公开分发用的 DMG</summary>

```sh
# 生成 ad-hoc 签名（不含个人证书信息）的 .dmg 与 SHA256SUMS.txt 到 dist/
./scripts/package-release.sh
```

</details>

## 说明与开源协议

- 本项目为个人编写的开源非官方工具，与哔哩哔哩（Bilibili）及暴雪娱乐（Blizzard Entertainment）没有任何关联。
- 请合理设置路数并遵守平台规则，使用本软件产生的一切后果由使用者自行承担。

Copyright © 2026 **Miohalation** · 基于 [GNU General Public License v3.0 (GPL-3.0)](LICENSE) 协议开源。
