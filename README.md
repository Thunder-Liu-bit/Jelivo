<div align="center">

<img src="assets/app_icon.png" width="112" alt="Jelivo" />

# Jelivo

**局域网同步聊天与设置 · 按助手整理文件夹 · 从摘要继续分支**

[![Jelivo](https://img.shields.io/github/v/release/Thunder-Liu-bit/Jelivo?label=Jelivo&color=4755d8)](https://github.com/Thunder-Liu-bit/Jelivo/releases/latest)
[![Kelivo 1.3.11](https://img.shields.io/badge/Kelivo-1.3.11-178576)](https://github.com/Chevey339/kelivo/releases/tag/v1.3.11)
[![Android & Windows](https://img.shields.io/badge/Android_%C2%B7_Windows-1c3156)](https://github.com/Thunder-Liu-bit/Jelivo/releases)
[![AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-6c48b7)](LICENSE)
[![Built with Flutter](https://img.shields.io/badge/built%20with-Flutter-02569B?logo=flutter&logoColor=white)](https://flutter.dev/)

简体中文 · [English](README_EN.md) · [下载](https://github.com/Thunder-Liu-bit/Jelivo/releases/latest) · [迁移指南](JELIVO_COMPATIBILITY.md) · [反馈问题](https://github.com/Thunder-Liu-bit/Jelivo/issues)

</div>

Jelivo 是基于 [Chevey339/Kelivo](https://github.com/Chevey339/kelivo) 的独立开源 AI 客户端。我们把名字的首字母换成了 J，也希望用尽量小的改动持续跟进 Kelivo 的功能与修复。**Jelivo 1.0.0 基于 Kelivo 1.3.11**，两个项目独立发布。Jelivo 当前版本由 **GPT 6.3 Astra** 辅助开发。

在电脑上聊到一半，拿起手机接着问。回到电脑后，新的问答、编辑版本、压缩摘要和模型设置能通过局域网传回来。对话多了，可以按文件夹整理，归档暂时不用的记录，再按消息正文搜回来。聊天记录保存在本机，设备间同步无需注册 Jelivo 账号或自建中转服务器。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/branding/screens/hero-zh-dark.png">
  <img src="docs/branding/screens/hero-zh-light.png" width="100%" alt="Windows 和 Android 上的 Jelivo 同时打开「秋天的城市散步路线」，两端都选中了第 3 个消息版本">
</picture>

<sub>同一段演示对话在 Windows 和 Android 上的效果。桌面截图取自当前源码，1.0.0 的标题栏仍显示旧图标。</sub>

## 下载与迁移

**与Kelivo、Cuplivo数据互通**。通过兼容的备份文件迁移聊天、附件和设置。从 Cuplivo 迁入时，请在「数据备份 → 备份目标」选择 Kelivo 后导出。各分支的专属数据能否恢复取决于目标版本。

从 [GitHub Releases 下载最新版](https://github.com/Thunder-Liu-bit/Jelivo/releases/latest)。**多数安卓手机选 arm64-v8a，Windows 电脑选默认的 setup.exe。**

| 设备 | 下载文件 | 如何使用 |
| --- | --- | --- |
| Android 64 位 ARM | [arm64-v8a.apk](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_android_1.0.0%2B1_arm64-v8a.apk) | 适合大多数手机和平板 |
| Android 32 位 ARM | [armeabi-v7a.apk](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_android_1.0.0%2B1_armeabi-v7a.apk) | 适合仅支持 32 位的 ARM 系统 |
| Android x86-64 | [x86_64.apk](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_android_1.0.0%2B1_x86_64.apk) | 适合对应架构的安卓设备和模拟器 |
| Windows x64 | [安装版](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_windows_1.0.0%2B1_setup.exe) · [免安装 ZIP](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_windows_1.0.0%2B1.zip) | ZIP 要完整解压，运行 `jelivo.exe` |
| Windows x64 兼容渲染 | [NoImpeller 安装版](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_windows_1.0.0%2B1-NoImpeller_setup.exe) · [ZIP](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_windows_1.0.0%2B1-NoImpeller.zip) | 默认版黑屏、闪烁或渲染异常时选用 |

表内直链对应 **1.0.0**。三份 APK 最低系统版本均为 Android 7.0（API 24），请按处理器架构选择。Windows 版尚无 Authenticode 签名，系统可能提示未知发布者。可对照 [SHA-256 清单](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/SHA256SUMS.txt) 核验文件。应用在「设置 → 关于」从本仓库的最新正式 Release 检查更新，保留当前架构、安装方式和渲染版本。

> **已在用 Kelivo、Cuplivo 或早期测试版？** 保留旧应用，另存未发草稿，在「设置 → 数据备份」中勾选聊天、附件和设置，打开「加密备份」，点「立即备份」并保管好密码。在新安装的 Jelivo 中选「备份文件导入」，恢复并重启，核对会话、摘要、助手和文件后重新配对。这些应用可以并存，请分开使用数据目录。详见[迁移与同步规则](JELIVO_COMPATIBILITY.md)。

## 🧭 第一次使用

1. 打开「设置 → 供应商」。全新安装时所有供应商默认关闭。先选一个服务，填写密钥，获取或添加模型，再启用供应商并选择模型。
2. 在助手下创建文件夹。可以直接在文件夹内新建对话，也可以把已有对话移进去。暂时不用的对话归档后会从普通列表隐藏。
3. 两台设备连到同一可信局域网，打开「设置 → 数据备份」。在「备份与恢复」页，手动传输点「局域网同步」，持续连接点「前台自动同步」。两端选择相同模式。
4. 在电脑上点「创建配对码」，在安卓端点「扫码导入」，再点「加入并同步」。也可以在任一端手动输入配对码。配对码两分钟内有效。增量或自动同步如需传附件，配对前两端都要勾选。传输期间请勿切换到其他应用。

## ✨ Jelivo 增加了什么

### 双端加密同步

| 使用场景 | 做法 |
| --- | --- |
| 希望交换完整备份 | 在「局域网同步」中关闭增量开关，两端按各自选定范围交换加密备份并合并，完成后按提示重启。 |
| 偶尔让两端对齐 | 在两端的「局域网同步」中打开「增量同步聊天和设置（预览）」，核对消息版本、摘要、文件夹和可迁移设置。 |
| 经常在手机和电脑之间切换 | 开启前台自动同步。一次连接一对设备，保持两端在前台，恢复前台后会尝试重连。 |
| 想知道某个聊天为什么没过来 | 打开「同步明细」，查看发送、接收、已合并和暂缓的项目。双方都修改过时，核对共同历史，合并独立新增的消息和版本。 |

**设置也会同步。** 增量和前台自动同步都会传输供应商、模型列表、参数、助手等可迁移设置。首次连接会合并模型列表，已有设置不同则先各自保留，此后单端修改可继续同步。只新增摘要或调整模型参数，也能触发前台自动同步。

**两边都发过消息也能继续。** 会话按记录标识和可核对的历史匹配。两端都离线编辑过时，可合并的新增消息和不同修订都会留下，各自选择的显示版本不变。已有会话的助手归属保持本地独立。无法判定改名来源时，两端保留各自标题。删除会话不会同步删除另一端的副本。

> 配置可能包含 API 密钥、OAuth 凭证、自定义请求头和请求体。请只配对自己的可信设备，保管好配对码。增量同步不复制本机工具授权、工作区目录、备份密码或配对凭证。含附件的会话需要双端同意。同步无法代替完整备份。

<p align="center">
  <a href="docs/branding/screens/sync-report.png"><img src="docs/branding/screens/sync-report.png" width="31%" alt="同步明细中有 7 个会话发生变化，3 项有差异的设置各自保留"></a>
  <a href="docs/branding/screens/version-history.png"><img src="docs/branding/screens/version-history.png" width="31%" alt="查看同一条消息的 3 个版本，最后一次编辑的内容正在使用"></a>
  <a href="docs/branding/screens/models.png"><img src="docs/branding/screens/models.png" width="31%" alt="重连后模型选择器中列出 4 个演示模型"></a>
</p>

<sub>本次测试同步了 7 个会话和 3 个文件夹。展开「同步明细」中的会话，可以查看同一条消息的 3 个版本。重连后，手机上的模型列表更新为 4 个。</sub>

### 整理和查找长对话

- **文件夹与归档**　在 Kelivo 已有的归档功能上，每个助手增加了独立的单层文件夹，可纵向折叠。复制、分支和压缩续聊会继承同助手下的有效文件夹。文件夹和归属参与增量同步，折叠与归档保留在本机。任一端归档会暂停该会话的增量同步。删除文件夹不会删除聊天。在「设置 → 已归档对话」可以恢复会话。若开启该页的「自动删除」，超过保留期限的归档会话会在本机永久删除。
- **消息搜索增强**　沿用 Kelivo 的全局和助手内全文搜索，增加文件夹筛选，以及已归档、未归档和全部状态。可以只查某个助手的一个文件夹，再跳转到命中消息。
- **从摘要建立分支**　在目标消息选择从最近适用的摘要开始，保留到该消息为止的内容和版本。也能从头分支，原会话继续保留。
- **定位链接**　复制会话或消息的定位链接，粘贴到应用的搜索框。另一台设备已有同一记录时也能跳转。链接本身没有聊天正文，无法把私聊发布到网上。

<p align="center">
  <a href="docs/branding/screens/folders.png"><img src="docs/branding/screens/folders.png" width="31%" alt="灵感笔记助手下有 3 个文件夹，其中「写作草稿」已折叠"></a>
  <a href="docs/branding/screens/summary-branch.png"><img src="docs/branding/screens/summary-branch.png" width="31%" alt="选择分支范围，预览最近的摘要，保留到所选消息为止的全部版本"></a>
  <a href="docs/branding/screens/search.png"><img src="docs/branding/screens/search.png" width="31%" alt="在灵感笔记助手的未归档会话中搜索“散步”，命中 2 个标题和 4 条消息"></a>
</p>

<sub>从「旅行计划」里的对话建立分支，沿用摘要中“三公里以内”的偏好。以后只记得“散步”两个字，也能从消息正文里找回路线。点击图片可放大。</sub>

### 界面语言与消息翻译

- 「设置 → 偏好设置 → 应用语言」支持跟随系统，也可手动选择**简体中文、繁體中文、English、Русский、한국어、Türkçe**。Android 与 Windows 使用同一份[语言列表](lib/l10n/app_language.dart)。
- 这六种界面语言沿用 Kelivo 1.3.11。Jelivo 给每种语言都补上了局域网同步、文件夹、摘要分支、消息定位等新功能的文案。
- [消息翻译](lib/core/models/translation_language.dart)另有 13 个预设目标，包括上述六项以及日语、法语、德语、意大利语、西班牙语、孟加拉语和阿拉伯语。可自定义目标语言、调整显示顺序。翻译效果取决于所选模型。

### 延续 Kelivo 的能力

多供应商与多模型对话、助手与记忆、提示词和世界书、深度思考、Markdown 与公式、语音、联网搜索、内置浏览器、MCP 工具、工作区、定时任务、本机快照、WebDAV 与 S3 备份。模型和第三方服务会按你的配置接收请求。Windows 工作区命令以当前用户权限执行，请核对工具授权。

## 💖 赞助与支持

### 感谢钠API 赞助 Jelivo

<table>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://naapi.cc"><img src="assets/icons/naapi.png" alt="钠API" width="150"></a><br />
  <b><a href="https://naapi.cc">钠API</a></b>
</td>
<td valign="middle">
  <p><a href="https://naapi.cc">钠API · naapi.cc</a> 提供兼容 OpenAI 的模型网关。用一把密钥即可接入 OpenAI、Anthropic、Google 等厂商的模型，按量计费，支持多线路自动切换。</p>
  <p><a href="https://a17.top">钠API 新站 · a17.top</a> 支持 OpenAI Chat 与 Responses、Anthropic Messages 和 Gemini 协议，提供<a href="https://a17.top/docs">开发文档</a>及模型广场。<strong>新站与老站额度不通用</strong>，请在对应站点创建密钥。</p>
  <p><a href="https://naapi.cc/contact/qqgroup.png"><img src="https://img.shields.io/badge/QQ%20Group-1046028388-0366CC?style=for-the-badge&amp;logo=qq&amp;logoColor=white" alt="钠API QQ 群 1046028388 · 点击查看入群二维码"></a></p>
  <p>两项紧跟在官方 API 之后，排在第三方服务的前两位。赞助不会自动开启服务。可用模型和价格以各站公布的信息为准。</p>
</td>
</tr>
</table>

### 感谢支持上游 Kelivo 的供应商

以下为 Kelivo 1.3.11 原版鸣谢，原文中的“本项目”指 **Kelivo**。

<table>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://sta1n.ai/"><img src="docs/sponsors/sta1n.png" alt="STA1N API" width="150"></a><br />
  <b><a href="https://sta1n.ai/">STA1N API🍪</a></b>
</td>
<td valign="middle">感谢<a href="https://sta1n.ai/">STA1N API🍪</a>对 Kelivo 的赞助与支持！专注角色扮演（RP）的 API 服务，为角色聊天提供更多选择。</td>
</tr>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://api.10dianai.com"><img src="docs/sponsors/10dian.png" alt="10dian-API" width="150"></a><br />
  <b><a href="https://api.10dianai.com">10dian-API</a></b>
</td>
<td valign="middle">感谢<a href="https://api.10dianai.com">10dian-API</a>对本项目的赞助！10dian-API 为广大开发者和玩家提供安全·快速·稳定的 API 服务，资费透明·价格低廉·体验至上，承诺 100% 不掺水。用一把钥匙，召唤全世界的 AI～</td>
</tr>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://go.toter.me/?from=kelivo"><img src="docs/sponsors/sean-ai.png" alt="Sean AI" width="150"></a><br />
  <b><a href="https://go.toter.me/?from=kelivo">Sean AI</a></b>
</td>
<td valign="middle">感谢 <a href="https://go.toter.me/?from=kelivo">Sean AI</a> 对 Kelivo 的赞助！无需注册或填写密钥，打开 Kelivo 即可免费试聊 20 次。提供入梦、DeepSeek、Gemini、Claude 等热门模型，陪伴创作、日常畅聊都拿手。注册、每日签到可领免费额度，<a href="https://go.toter.me/buy?from=kelivo">官网包月</a>不限次数畅聊。</td>
</tr>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://layso.ai">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/sponsors/layso-ai-dark.png">
      <img src="docs/sponsors/layso-ai.png" alt="LAYSO AI" width="150">
    </picture>
  </a><br />
  <b><a href="https://layso.ai">LAYSO AI</a></b>
</td>
<td valign="middle">感谢 <a href="https://layso.ai">LAYSO AI</a> 对 Kelivo 的赞助！一个 API Key 畅享 Claude、GPT、Gemini、DeepSeek、Grok、Codex 等主流 AI 模型，完全兼容 OpenAI 接口。精选模型低至官方价格 1 折以下，按量计费，无需订阅，智能路由，轻松接入 Kelivo 等主流 AI 客户端。<a href="https://layso.ai">点击注册</a>即送 1🍪，邀请好友注册，双方各得 1🍪，好友每次充值均可享受推广返佣，让 AI 使用更省钱，邀请好友持续赚收益！</td>
</tr>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://console.x6.ai/register?code=gEu7fmAi"><img src="docs/sponsors/x6-ai.png" alt="x6.ai" width="150"></a><br />
  <b><a href="https://console.x6.ai/register?code=gEu7fmAi">x6.ai</a></b>
</td>
<td valign="middle">感谢 <a href="https://console.x6.ai/register?code=gEu7fmAi">x6.ai</a> 对 Kelivo 的赞助！一个 Key 畅用 Claude、GPT、Gemini、DeepSeek、Grok 等主流模型，完全兼容 OpenAI 接口。订阅套餐超划算，低至每月 5 美元，折合人民币每天 1 块钱。提供 Windows、Mac、安卓、iPhone、鸿蒙全平台客户端，免配置、开箱即用，新手也能轻松上手。<a href="https://console.x6.ai/register?code=gEu7fmAi">点击注册</a>，首充立减 20%。</td>
</tr>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://sui-xiang.com"><img src="docs/sponsors/suixiang.jpg" alt="随想AI中转" width="150"></a><br />
  <b><a href="https://sui-xiang.com">随想AI中转</a></b>
</td>
<td valign="middle">感谢<a href="https://sui-xiang.com">随想AI中转</a>对本项目的赞助！随想AI中转 是一家可靠高效的 API 中继服务提供商，提供 Claude、Codex、Gemini 等的中继服务。注重隐私的中转站·无数据倒卖·无模型掺水，隐私，透明，极速售后。新账户注册每日签到就送 0.5 元测试额度，充值额度 1:1，无需订阅，按量付费。多线路冗余、跨区域容灾、自动故障切换，长链路 SSE 不中断。99.9% 可用性，关键调用从不掉队。</td>
</tr>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://api.mutoken.top"><img src="docs/sponsors/mumu-api.png" alt="Mumu API" width="150"></a><br />
  <b><a href="https://api.mutoken.top">Mumu API</a></b>
</td>
<td valign="middle">感谢 <a href="https://api.mutoken.top">Mumu API</a> 对 Kelivo 的赞助！Mumu API ——稳定直连、不掺水、不存对话的 1:1 透明汇率中转站，覆盖 GPT、Claude、Gemini 等主流模型。<br />输入 <code>kelivo</code> 即可领取专属限时额度！</td>
</tr>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://api.muteki.site/register?aff=kelivo&promo=kelivo"><img src="docs/sponsors/marucode.jpg" alt="MaruCode" width="150"></a>
</td>
<td valign="middle"><b><a href="https://api.muteki.site/register?aff=kelivo&promo=kelivo">MaruCode</a></b> 是一家偶尔做做慈善的小破站 API，自营号池，已运营半年有余。本站不搞充值营销套路，主要提供 Codex（GPT 6.2 Astra Sol 等）、Claude Code（Claude Fable 5.2、Opus 5.5 等）、GPT Image 2.6 等主流模型，独家支持 WebSocket 协议，Cache Hit 90%+，明码标价（Codex 0.3x，CC 1.7x）。站内 3K 人，欢迎学校、企业、工作室和个人对接。<a href="https://images-2.muteki.site">生图工作台🖼️</a></td>
</tr>
</table>

### 微信支持 Jelivo

<table>
<tr>
<td width="240" align="center" valign="middle">
  <img src="assets/jelivo-wechat.png" width="216" alt="Jelivo 开发者的微信赞赏码" />
</td>
<td valign="middle">如果 Jelivo 帮你整理了对话或节省了来回搬运的时间，欢迎通过微信赞赏支持开发。也可以在应用「关于 → 支持 Jelivo」中查看同一张赞赏码。</td>
</tr>
</table>

## 💬 反馈与上游资源

**Jelivo 暂无独立官网、QQ群或 Discord 频道。** 版本下载、问题反馈和功能建议请使用 [Jelivo GitHub](https://github.com/Thunder-Liu-bit/Jelivo) 与 [Issues](https://github.com/Thunder-Liu-bit/Jelivo/issues/new/choose)。报告同步问题时请写明两端版本、系统和同步模式，并遮盖密钥、配对码及私人聊天。

以下链接均由 **Kelivo 官方**维护，适合查阅上游通用功能。Jelivo 的分支问题请在本仓库反馈。

[Kelivo 官网](https://kelivo.psycheas.top/) · [Kelivo 官方 QQ 一群](https://qm.qq.com/q/OQaXetKssC) · [Kelivo 官方 QQ 二群](https://qm.qq.com/q/7t6VEqSXhm) · [Kelivo 官方 QQ 三群](https://qm.qq.com/q/ebEJBgvDMs) · [Kelivo 官方 Discord](https://discord.gg/Tb8DyvvV5T)

## 🔧 从源码构建

使用 Flutter 3.47.6、Dart 3.13.x 和 Rust 工具链。Android 需要 JDK 17、Android SDK、NDK、CMake、Bash 和 tar。Windows 需要 Visual Studio 的「使用 C++ 的桌面开发」工作负载。构建细节见[发布指南](tool/release/README.md)。

```bash
git clone https://github.com/Thunder-Liu-bit/Jelivo.git
cd Jelivo
flutter pub get --enforce-lockfile
flutter pub get --directory tool/l10n --enforce-lockfile
flutter pub get --directory dependencies/markstream --enforce-lockfile
flutter run
```

Dart 内部包名保留为 `Kelivo`，便于合并上游更新。提交前请阅读 [AGENTS.md](AGENTS.md)。目前发布与验证范围为 Android 和 Windows x64。

## 🤝 参与贡献

欢迎提交 Issue 和 Pull Request。提交代码前，请用 `dart format` 格式化改动过的 Dart 文件，再运行以下检查。完整流程见 [PR 检查配置](.github/workflows/pr-check.yml)。

```bash
dart analyze --fatal-infos lib test integration_test tool
flutter test
```

- **问题反馈与功能建议**　请使用 [Jelivo Issue 模板](https://github.com/Thunder-Liu-bit/Jelivo/issues/new/choose)。
- **界面改动**　请遵循手机端和桌面端的布局规范，详见 [AGENTS.md](AGENTS.md#ui-and-localization)。
- **本地化**　请同步更新英文和中文源文案，并按[本地化流程](tool/l10n/README.md)更新及提交生成文件。
- **交流讨论**　欢迎加入Kelivo的[Discord群](https://discord.gg/Tb8DyvvV5T)或[QQ群](https://qm.qq.com/q/OQaXetKssC)。

## 📄 来源与许可证

- [Kelivo](https://github.com/Chevey339/kelivo) 是 Jelivo 的直接上游。感谢 Chevey339 和所有贡献者。每个 Jelivo 正式版都在发布说明中标明对应的 Kelivo 版本。
- [RikkaHub](https://github.com/rikkahub/rikkahub) 启发了 Kelivo 的界面设计，也为我们的文件夹和搜索体验提供了参考。[Cuplivo](https://github.com/cuplivo/cuplivo) 为局域网同步和社区分支维护方式提供了参考。
- 感谢 [PRoot](https://github.com/termux/proot)、[Termux](https://termux.dev)、[Minis](https://github.com/OpenMinis/OpenMinis)、[iSH](https://github.com/ish-app/ish)、[sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 及[其他依赖](pubspec.yaml)。沙盒第三方声明见 [Android](android/app/src/main/jniLibs/NOTICE) 与 [iOS](ios/sandbox/NOTICE)。

Jelivo 沿用上游 [GNU Affero General Public License v3.0](LICENSE)。保留上游版权及许可证声明，分支改动见[版本记录](docs/releases/v1.0.0.md)。第三方商标与服务归各自权利人所有。
