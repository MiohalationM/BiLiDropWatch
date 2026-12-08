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
  <a href="#安装">安装</a>
  &nbsp;&middot;&nbsp;
  <a href="#从源码编译">从源码编译</a>
  &nbsp;&middot;&nbsp;
  <a href="https://github.com/MiohalationM/BiLiDropWatch/issues">问题反馈</a>
</p>

<br />

<p align="center">
  <img src="Assets/Screenshots/dashboard.png" width="880" alt="BiLiDropWatch 挂宝主界面" />
</p>

<br />

## 功能

<table>
  <tr>
    <td width="50%" valign="top">
      <strong>菜单栏后台挂机 &amp; 退出保护</strong><br />
      关闭主窗口不中断，挂宝期间自动防休眠且退出应用时二次确认；支持 <code>⌘1</code> 挂宝 / <code>⌘2</code> 账号 / <code>⌘3</code> 日志 / <code>⌘R</code> 刷新，随时在菜单栏查看进度、待机状态或快捷登录与领奖。
    </td>
    <td width="50%" valign="top">
      <strong>自动领奖 &amp; 开播自动开始</strong><br />
      按活动场次（如 <code>DAY1-2</code>、<code>DAY3</code>）展示各档奖励，达标自动领奖、领完自动停；开启「开播自动开始」后，房间未开播或进入下一场次时自动检测开播并启动挂宝，断网/休眠唤醒自动恢复。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>单账号 &amp; 多账号热管理</strong><br />
      应用内扫码登录或导入 Cookie，凭据安全存入本机 macOS 钥匙串。多账号可并行挂宝且独立领奖，挂宝期间仍可动态加入或移除参与账号，单号过期不阻塞其余账号。
    </td>
    <td width="50%" valign="top">
      <strong>1–1000 路加速 &amp; 分级系统通知</strong><br />
      每个参与账号按设定路数独立运行（例如 2 个账号各挂 50 路，总计 100 路）；工具栏通知面板支持按开播、领奖、账号异常等类别单独开关提醒，系统关闭通知权限时提供跳转引导。
    </td>
  </tr>
</table>

## 安装

需要 **Apple Silicon（M 系列芯片）Mac**，系统 **macOS 14.0** 或更高版本。

前往 [Releases](https://github.com/MiohalationM/BiLiDropWatch/releases/latest) 下载最新的 `.dmg` 安装包，打开后将 `BiLiDropWatch.app` 拖进「应用程序」即可。

> [!NOTE]
> 开源公开构建启用了 **Hardened Runtime** 并采用 ad-hoc 签名（不含个人开发者证书信息，未经过付费 Apple 公证）。首次打开若 macOS 提示“无法验证开发者”，请确认安装包来自本仓库 [Releases](https://github.com/MiohalationM/BiLiDropWatch/releases)，再前往 **系统设置 → 隐私与安全性** 为 BiLiDropWatch 选择 **仍要打开**（详见 [Apple 官方说明](https://support.apple.com/en-us/102445)）。
>
> 升级公开 ad-hoc 版本后，如 macOS 钥匙串因二进制签名变化拒绝静默读取旧凭据，应用会自动提示并在 App 内重新扫码覆盖，无需先删除账号。

## 从源码编译

需要本机已安装 **Xcode** 与 **XcodeGen**（`brew install xcodegen`）：

```sh
# 无苹果开发者证书时直接本地编译（ad-hoc + Hardened Runtime 签名）
./scripts/build-local.sh --adhoc

# 有本机 Apple Development 证书时（重编后可保留钥匙串登录态）
./scripts/build-local.sh

# 打开编译好的应用
open DerivedData/Build/Products/Release/BiLiDropWatch.app
```

运行测试：

```sh
# 运行 DropsCore 单元测试
swift test --package-path Core

# 生成工程并运行 App 逻辑单元测试（SessionCookie / Subframe Policy / UpdateChecker）
xcodegen generate
xcodebuild test -project BiLiDropWatch.xcodeproj -scheme BiLiDropWatchTests -destination 'platform=macOS'
```

<details>
<summary>打包公开分发用的 DMG</summary>

```sh
# 自动校验版本一致性并运行 DropsCore 测试，生成 ad-hoc + Hardened Runtime 签名的 .dmg 与 SHA256SUMS.txt 到 dist/
./scripts/package-release.sh

# 如需跳过打包前测试，可附加 --skip-tests
./scripts/package-release.sh --skip-tests
```

</details>

## 说明与开源协议

- 本项目为个人编写的开源非官方工具，与哔哩哔哩（Bilibili）及暴雪娱乐（Blizzard Entertainment）没有任何关联。
- 请合理设置路数并遵守平台规则，使用本软件产生的一切后果由使用者自行承担。

Copyright © 2026 **Miohalation** · 基于 [GNU General Public License v3.0 (GPL-3.0)](LICENSE) 协议开源。
