# 香帅音乐 · iOS

iPhone 首版，最低 iOS 17。工程入口为 `XSMusic.xcodeproj`，使用 SwiftUI、AVFoundation 和 MediaPlayer，无第三方运行依赖。

## 已实现

- 通过「文件」导入本地音频，或手动添加有权播放的 HTTPS 音频直链。不内置歌曲，也不自动接入 Android 版的酷我、QQ、KA 音源。
- 搜索当前曲库、收藏或歌单。单点歌曲只播放该曲，「播放全部」才使用当前列表建立队列。
- 本地收藏、命名歌单、上一首／下一首、拖动进度，以及锁屏和后台播放。
- 长按歌曲导入 UTF-8/UTF-16 的 LRC；当前行高亮、自动滚动，点击歌词可跳转。
- 本地导入会复制文件到应用容器；删除曲库中的歌曲不会删除外部文件。未迁移 Android 版的在线目录、缓存、车机集成、多套皮肤或跨设备数据。

## 在没有 Mac 的情况下构建

本目录是独立的 GitHub 仓库根目录，不包含外层 Android 工程、APK 或签名文件。公开仓库使用标准 `macos-15` 运行器可免费构建。进入 **Actions → XSMusic iOS → Run workflow**：

| 参数 | 产物 | 前提 |
| --- | --- | --- |
| `simulator` | 模拟器 `.app` 的 ZIP，不是 IPA，不能装到 iPhone | 无需苹果签名材料 |
| `adhoc` | 签名的 `.ipa`（从 Actions Artifacts 下载） | Apple Developer Program、Apple Distribution 证书和包含目标 iPhone UDID 的 Ad Hoc 描述文件 |

Ad Hoc 构建前，在仓库 **Settings → Secrets and variables → Actions** 配置：

| 类型 | 名字 | 值 |
| --- | --- | --- |
| Variable | `IOS_BUNDLE_ID` | 苹果开发者后台注册的 App ID，未填时用 `com.roadtune.xsmusic` |
| Secret | `IOS_CERT_P12_BASE64` | 含 Apple Distribution 证书及私钥的 `.p12`，以 Base64 单行编码 |
| Secret | `IOS_CERT_PASSWORD` | `.p12` 导出密码 |
| Secret | `IOS_PROFILE_BASE64` | 同一 App ID、证书和目标设备的 Ad Hoc `.mobileprovision`，以 Base64 单行编码 |

PowerShell 可用 `[Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path '文件名').Path))` 生成 Secret 值。不要把证书、密码、描述文件或 Base64 值发到聊天或提交进代码库。Ad Hoc 包只适用于描述文件中登记的设备，不会上传到 TestFlight；如需 TestFlight，改走 App Store Connect 分发。

## 验证

工作流先编译并执行 `Tests/main.swift`，验证歌词解析、时间查找和曲库数据往返。iPhone 验收时用「文件」导入一首测试音频，检查拖动进度、LRC 跟随、锁屏播放与控制中心切歌，重启应用确认收藏和歌单仍在。再单独验证可访问的 HTTPS 音频直链。
