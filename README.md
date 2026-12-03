# MyTeleprompter (iOS 语音跟随提词器)

本项目为 iOS 16+ 原生 SwiftUI 提词器，支持前置相机录像、本地离线语音跟随滚动、录像中实时改稿，以及 TXT / PDF / Word (.docx) 文档导入。

## 自动化打包与安装步骤（可交给 WorkBuddy 执行）

1. **推送到 GitHub**：在 GitHub 新建一个仓库（默认分支为 `main`），将本目录内所有文件（注意包含隐藏目录 `.github/workflows/build.yml`）推送到 `main` 分支。
2. **云端编译 `.ipa`**：推送后会自动触发 GitHub Actions 中的 `Build iOS IPA` 工作流（使用 `macos-latest` + `XcodeGen` 无签名编译，耗时约 3-5 分钟）。
3. **下载安装包**：在仓库的 **Actions** -> 点击运行成功的记录 -> 在底部 **Artifacts** 下载 `MyTeleprompter-IPA` 并解压得到 `MyTeleprompter.ipa`。
4. **Windows 安装到 iPhone 12 Pro**：
   - 安装官网独立版 iTunes 与 Sideloadly。
   - 数据线连接 iPhone 12 Pro，将 `MyTeleprompter.ipa` 拖入 Sideloadly，填入 Apple ID 点击 Start。
   - 首次打开前，在手机 **设置 -> 隐私与安全性** 开启“开发者模式”，并在 **设置 -> 通用 -> VPN与设备管理** 中信任你的 Apple ID。
