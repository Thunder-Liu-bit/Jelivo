# Jelivo 发布指南

正式版以本仓库的 Git 标签和 [GitHub Releases](https://github.com/Thunder-Liu-bit/Jelivo/releases) 为准。首发是 Jelivo 1.0.0（构建 1），基于 [Kelivo 1.3.11](https://github.com/Chevey339/kelivo/releases/tag/v1.3.11)，上游提交为 `3ef8fec5673759c6572f479642d42dd3055ea688`。

## 版本规则

1. 每次发版都要递增 [pubspec.yaml](../../pubspec.yaml) 的语义版本与构建号。更新检查按三段版本号判断新旧，请勿在原版本号下替换二进制文件。
2. 在 [JelivoProject](../../lib/core/jelivo_project.dart) 记录合并的 Kelivo 版本。发布标题按「Jelivo X.Y.Z · Kelivo A.B.C」填写。新建 `docs/releases/vX.Y.Z.md` 作为 GitHub 正文，同时维护同名 JSON 中的中英文更新说明。三处都必须写出 `Kelivo A.B.C`。每个版本都要在 README 中更新基线、直链和迁移提示。
3. 在仓库根运行 `python tool/release/prepare.py`。它会校验版本号、构建号、上游对应关系和中英文说明。构建环境只在本机或受控发布环境内使用签名材料。保持 Android 签名、应用 ID 和 Windows 安装器 AppId 稳定。
4. 检查 [AGENTS.md](../../AGENTS.md) 中的格式、分析、测试、双端验证和[兼容规则](../../JELIVO_COMPATIBILITY.md)。不要把生产会话、备份、配对码、服务凭据、签名材料或本机路径写入仓库或发布包。

## 准备环境

使用 Flutter 3.47.6、Dart 3.13.x、Python 3.10 或以上。保持锁文件不变。Windows 和 Android 本地构建均可在 Windows 的 PowerShell 中运行。

```powershell
flutter pub get --enforce-lockfile
flutter pub get --directory tool/l10n --enforce-lockfile
flutter pub get --directory dependencies/markstream --enforce-lockfile
python tool/release/prepare.py
```

首次构建或切换到发布模式时让 `flutter build` 重新生成平台插件注册文件。Flutter 3.47.6 使用 `--no-pub` 时会跳过这一步，可能沿用调试用的插件列表。发布前核对锁文件没有变化。

## Android

使用 JDK 17、Android SDK、NDK、CMake 和 Rust 工具链，确保 Bash、tar 和 sha256sum 可用。Gradle 在缺少原生库时调用 [fetch_proot.sh](../fetch_proot.sh)，从仓库内固定的归档解包并逐项校验。Windows 主机可先在 Git Bash 中运行 `bash tool/fetch_proot.sh`。Dart 包名、Kotlin 命名空间和本地协议保留上游拼写，正式安装身份为 `io.github.thunderliubit.jelivo`。

```powershell
flutter build apk --release --split-per-abi
```

Gradle 可以读取忽略跟踪的 `android/key.properties` 完成签名，其中包含 `storeFile`、`storePassword`、`keyAlias`、`keyPassword`。也可以在无该文件时只生成未签名产物，再在独立签名环境使用 Android SDK 的 `zipalign -P 16 -f 4` 和 `apksigner sign`。始终先对齐后签名。使用发布证书，凭据通过受保护的方式输入，不要将密码直接放入命令行。

1. 对每个包运行 `apksigner verify --verbose --print-certs`、`zipalign -c -P 16 4` 和 `aapt2 dump badging`，检查签名指纹、应用 ID、版本及原生架构。Flutter 拆分 APK 可能按 ABI 增加 Android versionCode 偏移，必须核对每个架构的实际编号。
2. 把三份已签名的包放到同一交付目录。以 `Jelivo_android_X.Y.Z+N_arm64-v8a.apk` 命名，另两份使用 `armeabi-v7a`、`x86_64`。文件名中的 N 使用 pubspec 的构建号。
3. 至少在隔离模拟器上执行全新安装、同签名覆盖安装和启动。检查权限、备份恢复、附件、前台切换、配对和更新。其他未执行的真机组合须在验证记录中标注。

## Windows x64

安装 Visual Studio 的「使用 C++ 的桌面开发」工作负载与 Inno Setup 6。将 `ISCC.exe` 加入 PATH，或用 `-Compiler` 指定路径。安装器默认支持英语，Inno 的 Languages 目录包含官方 `ChineseSimplified.isl` 时也会提供简体中文。应用本身的界面语言独立于安装器。

```powershell
$out = Join-Path (Get-Location) 'build\distribution'
flutter build windows --release --dart-define=KELIVO_NO_IMPELLER=false
.\tool\release\package_windows.ps1 -Output $out
flutter build windows --release --dart-define=KELIVO_NO_IMPELLER=true
.\tool\release\package_windows.ps1 -Output $out -NoImpeller
```

[脚本](package_windows.ps1) 校验 Dart、CMake 与打包参数一致，只把运行所需的 `jelivo.exe`、DLL 和 data 目录放入包。渲染选项会影响应用更新选择。分别验证 ZIP 解压启动、安装、升级与卸载，确认不会改动旧版 Kelivo。发布前若没有 Authenticode 证书，须向用户说明 Windows 包未签名。

## GitHub Releases 和应用内更新

1. 将三份 APK、两份 ZIP 和两个安装器放在同一干净目录。文件最终签名、重命名后运行 `python tool/release/prepare.py build/distribution`。可用 `--date YYYY-MM-DD` 指定发布日期。核对生成的 `release.json` 和 `SHA256SUMS.txt`，此后不得再修改产物。
2. 推送对应完整源码。核对 `vX.Y.Z` 指向本次提交，发布草稿选择该标签，正文取自 `docs/releases/vX.Y.Z.md`。核对保留的 AGPL-3.0 许可证、上游版本和已知限制。上传上述七个包以及两个清单文件。核验每个 GitHub 资产的名称、大小与 SHA-256。
3. 仅正式版设为 Latest。预览版应设为 Pre-release，避免进入稳定通道。公开后从 [latest/download/release.json](https://github.com/Thunder-Liu-bit/Jelivo/releases/latest/download/release.json) 复查，再核对下载链接、版本比较、同版不重复提示、安装前校验和手动回退入口。每个正式版都必须包含名为 `release.json` 的资产。
4. 更新器使用 GitHub HTTPS，跟随 HTTPS 重定向，不依赖独立网站、登录令牌或上游应用商店。文件摘要用于核验下载完整性。发布账号、GitHub 仓库和正式签名材料仍须妥善保护。
