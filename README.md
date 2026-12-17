# 衡 Heng · Apple Watch 健康应用

「衡」是围绕"压力—恢复平衡"的 Apple Watch Ultra + iPhone 健康管理应用：实时压力、睡眠分、恢复分、衡分三层评分、夜间腕温、心血管预警（ACWR / HRR）、代谢监测，以及每天早晨由大模型生成的个性化 AI 晨报。

> ⚠️ **非医疗声明**：本应用提供的压力评分、心血管负荷预警、代谢估算与 AI 晨报均为健康参考信息，不构成医疗诊断或治疗建议；测量血压、判断发热等需求请使用专业医疗设备并及时就医。

## 云端编译（GitHub Actions · 免费 macOS）

推送到本仓库即自动触发：

1. **macos-15** 云机器（Xcode 16 + watchOS 11 / iOS 18 SDK）
2. `xcodegen generate` 由 `project.yml` 生成 Xcode 工程
3. `xcodebuild` 编译 **HengWatch**（watchOS 模拟器目标）与 **HengPhone**（iOS 模拟器目标）
4. 产物上传至 Actions Artifacts：两个 `.zip`（HengWatch.app / HengPhone.app）+ 编译日志

在仓库 **Actions** 标签页查看进度与下载产物（`.app` 可在任意 Mac 的模拟器直接运行；真机安装需自签或开发者证书）。

## 目录结构

| 目录 | 内容 | Target |
|---|---|---|
| `Shared/` | 主题包与外观管理、数据模型、HealthKit 中枢（22 项只读）、评分引擎（睡眠分/恢复分/衡分/ACWR/HRR/代谢）、压力算法、AI 晨报（脱敏+质量分层+降级）、WatchConnectivity 同步 | 双端（`ReportScheduler.swift` 仅 iOS） |
| `Watch/` | watchOS App 入口 + W1–W8 全部界面 | HengWatch |
| `Phone/` | iOS App 入口 + P1–P10 全部界面 | HengPhone |
| `project.yml` | XcodeGen 工程定义（target / Info / entitlements） | CI 现场生成 `.xcodeproj` |

## 本地开发（有 Mac 时）

```bash
brew install xcodegen
xcodegen generate
open Heng.xcodeproj
# 选择 HengPhone 或 HengWatch，⌘R 运行（模拟器免签名）
```

配置项：

- **大模型 Key**：App 内 设置 → AI 模型 粘贴 DeepSeek / 通义 API Key（仅存本机钥匙串）；不配置自动走本地降级模板
- **真机运行**：Signing & Capabilities 中选择自己的 Apple ID 签名，HealthKit 权限在真机授权

## 配套文档

- 《衡健康-产品需求文档（PRD）V1.4》：功能需求 F1–F10、第四章核心算法设计（公式级）、合规要点、里程碑
- 《衡健康-交互原型.html》：Watch 8 屏 + iPhone 10 屏可点击交互原型（主题包 / 外观模式 / AI 晨报流程演示）

> AI生成
