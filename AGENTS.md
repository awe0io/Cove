# Cove

Cloudreve V4 的第三方原生 iOS 客户端。Claude Code、Codex、Antigravity 都读这份。

## 产品定位（用户 2026-12-22 定）

- 第一版重点是**文件管理**：浏览、预览、上传下载、分享做到最好。系统分享扩展也在第一期。照片墙、相册备份、离线文件在第二期，系统“文件”App 集成在第三期。
- 纯 SwiftUI，最低 iOS 26，系统液态玻璃直接用，不做低版本退回。
- **服务器最低支持 4.6.0**，不做 V3。新版才有的能力按“探测到才用”处理，不能让旧版用不了基本功能。
- 先走 TestFlight，以后上架 App Store。仓库公开。
- 名字叫 Cove，bundle ID `io.awe0.cove`。App 名和图标不用 Cloudreve 的名字和标志，只在说明里写“适用于 Cloudreve”。

## 先看

- `docs/ARCHITECTURE.md`：接口事实、模块、传输、安全、分期。动架构前先看。
- `docs/DESIGN.md`：界面方案。优先于全局的 `~/.claude/skills/ui-design/SKILL.md`，两者冲突先指出来。

## 规矩

- **不抄 GPL / AGPL 或没写许可的代码**（Cloudreve 后端是 GPL-3.0，HDrive、CloudreveMacOSClient 没写许可）：只读来核对协议。能移植的是 Apache-2.0 的 NimbusSync，用了就写进 `THIRD_PARTY_NOTICES.md`。
- **拿不准的接口去读上游源码、在本机测试实例上核实，不猜。**
- **不碰这台机器上的正式服**（端口 5212）。测试用 `scripts/dev-server.sh` 起自己的实例。Cloudreve 新实例默认把站点地址写成 `localhost:5212`，下载链接会指到正式服上，脚本会改掉它。
- 仓库公开：代码、提交、截图、日志里不放服务器账号、令牌、个人邮箱。
- 可以直接搬 Beam 的代码（用户自己的项目，同一个版权人）。
- `CoveKit` 只用 Foundation，单元测试要能在 Linux runner 上跑。
- 这台 Linux 跑不了 Xcode 和 Swift，编译测试全在 GitHub Actions 上。
- 改动文件（新建、改名、移动、删除、恢复）都走 `App/Models/FileActions.swift`：先改界面、排队发给服务器、没成的退回并提示。页面里不直接调 `CloudreveClient` 的写接口。

## 目录和构建

- `project.yml`：XcodeGen 工程，`.xcodeproj` 不进仓库。`CoveKit/`：接口层和单元测试。`App/`：界面。
- `.github/workflows/apple.yml`：Plan 决定干什么，PR 上先在 Linux 跑 `CoveKit` 测试，过了再在 mac（`xcode-27`）上编译 App。mac 没分到机器由 `rerun-stranded.yml` 自动重跑，不手动重跑。
- 合并用 squash。App 改动合进 main 后马上 `gh workflow run apple.yml --ref main`：打免签 IPA、发 GitHub Release、传 TestFlight；先看 main 上有没有已经包含这个提交的一轮。版本号自动加一，build 号是 run_number。
- 要给用户先试的 PR 在分支上 `gh workflow run apple.yml --ref <分支> -f testflight=true`，把 build 号和“要试”清单发给用户。不打预览包。
- 签名钥匙在仓库 Secrets（`ASC_*`、`APPLE_TEAM_ID`），本机副本在 `~/.config/appstoreconnect/`。`scripts/asc-dev-certs.py` 从 Beam 搬来，清理云端签名时自动建的开发证书。
