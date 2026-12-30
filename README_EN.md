<div align="center">

<img src="assets/app_icon.png" width="112" alt="Jelivo" />

# Jelivo

**LAN sync for chats and settings · Folders per assistant · Branch from a summary**

[![Jelivo](https://img.shields.io/github/v/release/Thunder-Liu-bit/Jelivo?label=Jelivo&color=4755d8)](https://github.com/Thunder-Liu-bit/Jelivo/releases/latest)
[![Kelivo 1.3.11](https://img.shields.io/badge/Kelivo-1.3.11-178576)](https://github.com/Chevey339/kelivo/releases/tag/v1.3.11)
[![Android & Windows](https://img.shields.io/badge/Android_%C2%B7_Windows-1c3156)](https://github.com/Thunder-Liu-bit/Jelivo/releases)
[![AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-6c48b7)](LICENSE)
[![Built with Flutter](https://img.shields.io/badge/built%20with-Flutter-02569B?logo=flutter&logoColor=white)](https://flutter.dev/)

[简体中文](README.md) · English · [Download](https://github.com/Thunder-Liu-bit/Jelivo/releases/latest) · [Release notes](https://github.com/Thunder-Liu-bit/Jelivo/releases) · [Feedback](https://github.com/Thunder-Liu-bit/Jelivo/issues)

</div>

Jelivo is an independently maintained, open-source fork of [Chevey339/Kelivo](https://github.com/Chevey339/kelivo). We changed one letter in the name and intend to stay close to upstream features and fixes. **Jelivo 1.0.0 is based on Kelivo 1.3.11.** Each project ships its own releases. The current version of Jelivo was developed with assistance from **GPT 6.3 Astra**.

Work through a long chat on your PC, then pick it up on your phone. New replies, edits, summaries and model settings can travel back over your local network. Organize chats in folders, archive them and find them later by searching their messages. History stays on your devices. Pairing requires no Jelivo account or relay server.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/branding/screens/hero-en-dark.png">
  <img src="docs/branding/screens/hero-en-light.png" width="100%" alt="Jelivo on Windows and Android showing the third revision of the same autumn walk request">
</picture>

<sub>The same sample chat on Windows and Android. The desktop preview uses the current source. Version 1.0.0 still shows the previous title bar icon.</sub>

## Download and migrate

**Data portability with Kelivo and Cuplivo.** Move chats, attachments and settings using compatible backup files. When exporting from Cuplivo for Jelivo, select Kelivo under **Data backup → Backup target**. Support for fork-specific data depends on the target version.

[Latest GitHub release](https://github.com/Thunder-Liu-bit/Jelivo/releases/latest) · Most Android phones use **arm64-v8a**. On Windows, start with the **default installer**.

| Device | Jelivo 1.0.0 | Notes |
| --- | --- | --- |
| Android ARM64 | [arm64-v8a.apk](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_android_1.0.0%2B1_arm64-v8a.apk) | Most phones and tablets |
| Android ARM 32-bit | [armeabi-v7a.apk](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_android_1.0.0%2B1_armeabi-v7a.apk) | Older systems limited to 32-bit ARM |
| Android x86-64 | [x86_64.apk](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_android_1.0.0%2B1_x86_64.apk) | Matching devices and emulators |
| Windows x64 | [Setup](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_windows_1.0.0%2B1_setup.exe) · [ZIP](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_windows_1.0.0%2B1.zip) | Extract the entire ZIP before running `jelivo.exe` |
| Windows x64 graphics fallback | [NoImpeller setup](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_windows_1.0.0%2B1-NoImpeller_setup.exe) · [ZIP](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/Jelivo_windows_1.0.0%2B1-NoImpeller.zip) | Try this version if the default renderer flickers or shows a black window |

All three APKs require Android 7.0 (API 24) or later. Select the one matching your processor. Windows binaries have no Authenticode signature, so Windows may show an unknown publisher warning. Verify manual downloads against [SHA256SUMS.txt](https://github.com/Thunder-Liu-bit/Jelivo/releases/download/v1.0.0/SHA256SUMS.txt). **Settings → About** checks the latest stable GitHub release and selects a package matching your architecture, installation type and renderer.

> **Coming from Kelivo, Cuplivo or an early preview?** Keep the old app and save unsent drafts separately. Under **Settings → Backup**, include chats, attachments and settings, enable **Encrypt backups** and choose **Backup Now**. Save the password. Use **Import Backup File** in an empty Jelivo installation, restart and verify your data before pairing again. You can keep these apps installed side by side. Use separate data directories. Review any restored cloud backup paths.

## 🧭 Get started

1. Open **Settings → Providers**. All providers start disabled. Choose a service, enter your key, fetch or add models, enable the provider and select a model.
2. Create a folder under an assistant and start a chat there, or move an existing chat into it. Archive older conversations to hide them from the regular list.
3. Connect two trusted devices to the same LAN. Open **Settings → Backup**. On the **Backup & Restore** page, choose **LAN sync** for a manual exchange or **Foreground auto-sync** for an ongoing connection. Select the same mode on both devices.
4. Choose **Create code** on the PC. On Android, tap **Scan QR**, then **Join and sync**. Either device can also enter a code manually. Codes expire in two minutes. For incremental and automatic sync, allow attachments on both sides before pairing if needed. Keep both apps open until the transfer finishes.

## ✨ What Jelivo adds

### Encrypted LAN sync

| When | How |
| --- | --- |
| Exchanging a full backup | In **LAN sync**, leave incremental sync off. Each device exports its selected backup scope and merges the incoming encrypted archive. Restart when prompted. |
| Catching up occasionally | Turn on **Incremental chat and settings sync (preview)** in **LAN sync** to reconcile chats, revisions, summaries, folders and portable settings. |
| Moving between PC and phone | Foreground sync connects one pair. Keep both apps in the foreground. They try to reconnect on resume. |
| Investigating a missing chat | Read the sync report for sent, received and deferred items. Changes on both devices can merge when they share a verified history. |

**Settings travel too.** Manual incremental and foreground sync include providers, models, parameters, assistants and other portable settings. The first exchange combines model lists and preserves conflicting choices. Later changes on one side can propagate. A summary or a model edit can trigger foreground sync without a new message.

**Both devices can contribute.** Jelivo uses stable identifiers and verified history to merge independent messages and revisions. Each device keeps its selected revision and existing assistant assignment. If neither title can be identified as the newer one, each copy keeps its title. Deleting a conversation locally leaves the other copy intact.

> Settings can include API keys, OAuth credentials, custom headers and request bodies. Pair only devices you control and protect your invitation. Local permissions, workspace paths, backup passwords and pairing credentials stay local. Chats with attachments require consent on both sides. Keep a separate full backup.

<p align="center">
  <a href="docs/branding/screens/sync-report-en.png"><img src="docs/branding/screens/sync-report-en.png" width="31%" alt="Sync report for seven updated chats and three folders"></a>
  <a href="docs/branding/screens/version-history-en.png"><img src="docs/branding/screens/version-history-en.png" width="31%" alt="Three revisions of the walking route request with the third selected"></a>
  <a href="docs/branding/screens/models-en.png"><img src="docs/branding/screens/models-en.png" width="31%" alt="Four demo models in the model picker after reconnecting"></a>
</p>

<sub>Seven chats and three folders synced in this demo. Expand a chat in the report to inspect all three revisions of the request. When the devices reconnected, the model list grew from three to four without a new message.</sub>

### Organize long conversations

- **Folders and archives.** Jelivo adds collapsible, single-level folders per assistant alongside Kelivo’s existing archive. New chats, copies and branches can inherit their folder. Folder membership travels between peers. Collapse and archive state stay local. Archiving on either device pauses incremental sync for the chat. Deleting a folder leaves its chats intact. **Settings → Archived chats** lets you restore them. If you enable **Auto-delete**, expired archives are permanently removed from that device.
- **Extended message search.** Kelivo already searches messages globally and by assistant. Jelivo adds folder and archive filters, including the option to show archived chats only.
- **Summary branches.** Start from the last applicable summary and include messages and revisions through the selected message. You can also branch from the beginning. The source chat is preserved.
- **Location links.** Copy a conversation or message link and paste it into in-app search. A device with the same history can open the location. The link contains identifiers only.

<p align="center">
  <a href="docs/branding/screens/folders-en.png"><img src="docs/branding/screens/folders-en.png" width="31%" alt="The Field notes assistant with Drafts collapsed and Reading and Trips expanded"></a>
  <a href="docs/branding/screens/summary-branch-en.png"><img src="docs/branding/screens/summary-branch-en.png" width="31%" alt="Branch history dialog with a preview of the latest summary and an option to start from the beginning"></a>
  <a href="docs/branding/screens/search-en.png"><img src="docs/branding/screens/search-en.png" width="31%" alt="Searching unarchived chats in Field notes for walk finds two titles and four messages"></a>
</p>

<sub>Branch from the latest summary in Trips to keep the three-kilometre limit in mind. Later, search for “walk” to find the route in unarchived messages. Select any screenshot to enlarge it.</sub>

### Interface and translation languages

- Under **Settings → Preferences → App Language**, follow the system or choose **简体中文, 繁體中文, English, Русский, 한국어 or Türkçe**. Android and Windows share the same [language list](lib/l10n/app_language.dart).
- These six interface options come from Kelivo 1.3.11. Jelivo provides new text in all six for LAN sync, folders, summary branches and message links.
- [Message translation](lib/core/models/translation_language.dart) offers 13 preset targets. These include the six options above plus Japanese, French, German, Italian, Spanish, Bengali and Arabic. You can add custom targets and reorder the list. Results depend on your selected model.

### Inherited from Kelivo

Multi-provider chat, assistants, memory, prompts, world books, reasoning, Markdown and math, speech, web search, an in-app browser, MCP tools, workspaces, scheduled tasks, local snapshots, WebDAV and S3 backups. Requests are sent to the models and third-party services you configure. Windows workspace commands run as your user, so review tool permissions carefully.

## 💖 Sponsors and support

### Thank you to 钠API for sponsoring Jelivo

<table>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://naapi.cc"><img src="assets/icons/naapi.png" alt="钠API" width="150"></a><br />
  <b><a href="https://naapi.cc">钠API</a></b>
</td>
<td valign="middle">
  <p><a href="https://naapi.cc">钠API · naapi.cc</a> offers an OpenAI-compatible gateway to models from OpenAI, Anthropic, Google and others with a single key, usage-based billing and automatic route failover.</p>
  <p><a href="https://a17.top">The new 钠API site · a17.top</a> supports OpenAI Chat and Responses, Anthropic Messages and Gemini. It has a model catalog and <a href="https://a17.top/docs">developer documentation</a>. <strong>Credits are separate between the sites.</strong> Create a key on the site you plan to use.</p>
  <p><a href="https://naapi.cc/contact/qqgroup.png"><img src="https://img.shields.io/badge/QQ%20Group-1046028388-0366CC?style=for-the-badge&amp;logo=qq&amp;logoColor=white" alt="钠API QQ group 1046028388 · Open the official QR code"></a></p>
  <p>Both appear directly after official APIs, at the top of the third-party list. Both start disabled. Refer to each site for current pricing and availability.</p>
</td>
</tr>
</table>

### Thanks to the sponsors of upstream Kelivo

The following acknowledgments are reproduced from Kelivo 1.3.11. References to “this project” in this section mean **Kelivo**.

<table>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://sta1n.ai/"><img src="docs/sponsors/sta1n.png" alt="STA1N API" width="150"></a><br />
  <b><a href="https://sta1n.ai/">STA1N API🍪</a></b>
</td>
<td valign="middle">Thanks to <a href="https://sta1n.ai/">STA1N API🍪</a> for sponsoring Kelivo! An API service focused on roleplay (RP) and character chat.</td>
</tr>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://api.10dianai.com"><img src="docs/sponsors/10dian.png" alt="10dian-API" width="150"></a><br />
  <b><a href="https://api.10dianai.com">10dian-API</a></b>
</td>
<td valign="middle">Thanks to <a href="https://api.10dianai.com">10dian-API</a> for sponsoring Kelivo! 10dian-API provides secure, fast and stable API services for developers and AI enthusiasts, with transparent, affordable pricing and a focus on user experience. It promises 100% genuine models with no substitution. One key to unlock a world of AI!</td>
</tr>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://go.toter.me/?from=kelivo"><img src="docs/sponsors/sean-ai.png" alt="Sean AI" width="150"></a><br />
  <b><a href="https://go.toter.me/?from=kelivo">Sean AI</a></b>
</td>
<td valign="middle">Thanks to <a href="https://go.toter.me/?from=kelivo">Sean AI</a> for sponsoring Kelivo! Start chatting with 20 free requests in Kelivo without signing up or entering an API key. Sean AI offers Rumeng (入梦), DeepSeek, Gemini, Claude, and other popular models for companionship, creative writing, and everyday chat. Sign up and check in daily for free credits, or <a href="https://go.toter.me/buy?from=kelivo">get a monthly plan</a> for unlimited chats.</td>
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
<td valign="middle">Thanks to <a href="https://layso.ai">LAYSO AI</a> for sponsoring Kelivo! Use one API key for Claude, GPT, Gemini, DeepSeek, Grok, Codex, and more. LAYSO AI is fully compatible with the OpenAI API and uses smart routing to connect to Kelivo and other AI clients. Pay as you go without a subscription. Select models cost less than 10% of the official price. <a href="https://layso.ai">Sign up</a> to get 1🍪. When a friend signs up through your invite, you each get 1🍪, and you earn a commission every time they top up.</td>
</tr>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://console.x6.ai/register?code=gEu7fmAi"><img src="docs/sponsors/x6-ai.png" alt="x6.ai" width="150"></a><br />
  <b><a href="https://console.x6.ai/register?code=gEu7fmAi">x6.ai</a></b>
</td>
<td valign="middle">Thanks to <a href="https://console.x6.ai/register?code=gEu7fmAi">x6.ai</a> for sponsoring Kelivo! One API key for Claude, GPT, Gemini, DeepSeek, Grok and more, fully OpenAI-compatible. Plans start at just $5 a month, about 1 RMB a day. Clients for Windows, Mac, Android, iPhone, and HarmonyOS — zero setup, works out of the box, beginner-friendly. <a href="https://console.x6.ai/register?code=gEu7fmAi">Sign up</a> and get 20% off your first top-up.</td>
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
<td valign="middle">Thanks to <a href="https://api.mutoken.top">Mumu API</a> for sponsoring Kelivo! Mumu API offers direct, stable access to genuine GPT, Claude, Gemini, and other leading models, with transparent 1:1 credit conversion and no conversation storage.<br />Enter <code>kelivo</code> to claim exclusive limited-time credits!</td>
</tr>
<tr>
<td width="180" align="center" valign="middle">
  <a href="https://api.muteki.site/register?aff=kelivo&promo=kelivo"><img src="docs/sponsors/marucode.jpg" alt="MaruCode" width="150"></a>
</td>
<td valign="middle"><b><a href="https://api.muteki.site/register?aff=kelivo&promo=kelivo">MaruCode</a></b> 是一家偶尔做做慈善的小破站 API，自营号池，已运营半年有余。本站不搞充值营销套路，主要提供 Codex（GPT 6.2 Astra Sol 等）、Claude Code（Claude Fable 5.2、Opus 5.5 等）、GPT Image 2.6 等主流模型，独家支持 WebSocket 协议，Cache Hit 90%+，明码标价（Codex 0.3x，CC 1.7x）。站内 3K 人，欢迎学校、企业、工作室和个人对接。<a href="https://images-2.muteki.site">生图工作台🖼️</a></td>
</tr>
</table>

### Support Jelivo via WeChat

<table>
<tr>
<td width="240" align="center" valign="middle">
  <img src="assets/jelivo-wechat.png" width="216" alt="WeChat donation code for the Jelivo developer" />
</td>
<td valign="middle">Scan the developer’s WeChat donation code or find it in <strong>About → Support Jelivo</strong>. Thank you for supporting development.</td>
</tr>
</table>

## 💬 Feedback and upstream resources

**Jelivo has no separate website, QQ group or Discord server.** Use [Jelivo on GitHub](https://github.com/Thunder-Liu-bit/Jelivo) and [Jelivo Issues](https://github.com/Thunder-Liu-bit/Jelivo/issues/new/choose). For sync problems, include both versions, operating systems and sync mode. Redact keys, pairing codes and private chats.

The links below belong to **upstream Kelivo**. Please keep Jelivo-specific feedback in this repository.

[Kelivo official website](https://kelivo.psycheas.top/) · [Kelivo official QQ 1](https://qm.qq.com/q/OQaXetKssC) · [Kelivo official QQ 2](https://qm.qq.com/q/7t6VEqSXhm) · [Kelivo official QQ 3](https://qm.qq.com/q/ebEJBgvDMs) · [Kelivo official Discord](https://discord.gg/Tb8DyvvV5T)

## 🔧 Building from Source

Use Flutter 3.47.6, Dart 3.13.x and the Rust toolchain. Android builds need JDK 17, the Android SDK, NDK, CMake, Bash and tar. Windows builds need Visual Studio with the **Desktop development with C++** workload. See the [release guide](tool/release/README.md).

```bash
git clone https://github.com/Thunder-Liu-bit/Jelivo.git
cd Jelivo
flutter pub get --enforce-lockfile
flutter pub get --directory tool/l10n --enforce-lockfile
flutter pub get --directory dependencies/markstream --enforce-lockfile
flutter run
```

The Dart package name remains `Kelivo` to simplify upstream merges. Read [AGENTS.md](AGENTS.md) before contributing. This release targets Android and Windows x64.

## 🤝 Contributing

Issues and pull requests are welcome. Run `dart format` on changed Dart files, then run these checks. See the [PR workflow](.github/workflows/pr-check.yml) for the full CI suite.

```bash
dart analyze --fatal-infos lib test integration_test tool
flutter test
```

- **Bug reports and feature requests** can use the [Jelivo issue templates](https://github.com/Thunder-Liu-bit/Jelivo/issues/new/choose).
- **UI changes** should follow the mobile and desktop layout guidance in [AGENTS.md](AGENTS.md#ui-and-localization).
- **Localization** changes start with both the English and Chinese source strings. Follow the [localization workflow](tool/l10n/README.md) and commit the generated files with the source strings.
- **Discussion** is welcome in Kelivo’s [Discord server](https://discord.gg/Tb8DyvvV5T) or [QQ group](https://qm.qq.com/q/OQaXetKssC).

## 📄 Credits and license

- [Kelivo](https://github.com/Chevey339/kelivo) is our direct upstream. Thank you to Chevey339 and all contributors. Each release identifies its matching upstream version.
- [RikkaHub](https://github.com/rikkahub/rikkahub) inspired Kelivo’s UI and informed Jelivo’s folders and search. [Cuplivo](https://github.com/cuplivo/cuplivo) provided ideas for LAN sync and maintaining a community fork.
- Thanks to [PRoot](https://github.com/termux/proot), [Termux](https://termux.dev), [Minis](https://github.com/OpenMinis/OpenMinis), [iSH](https://github.com/ish-app/ish), [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) and [other dependencies](pubspec.yaml). See the [Android](android/app/src/main/jniLibs/NOTICE) and [iOS](ios/sandbox/NOTICE) sandbox notices.

Jelivo retains the upstream [GNU Affero General Public License v3.0](LICENSE) and copyright notices. [Release notes](docs/releases/v1.0.0.md) describe the fork’s changes. Third-party trademarks and services belong to their respective owners.
