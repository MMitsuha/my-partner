# Partner 开发指南

本文件适用于整个仓库。iOS 和 macOS 共用 SwiftUI 界面和 Agent 逻辑，入口是 `Partner/PartnerApp.swift`。

## 工程与构建

- 在 `project.yml` 修改 target、签名、依赖和最低系统版本。每次调用 Python 构建脚本都会重新生成 `Partner.xcodeproj`。
- 仓库跟踪 SwiftPM 的 `Package.resolved`。更新依赖时一起检查锁文件。
- `python3 script/build.py` 构建 macOS 和 iOS 模拟器版本。`./script/build_and_run.sh` 构建并启动 Mac 版。
- 签名 Team 按 `XCODE_DEVELOPMENT_TEAM`、`DEVELOPMENT_TEAM`、`TEAM` 的顺序读取。

## 按改动定位代码

| 改动 | 入口与约定 |
| --- | --- |
| 聊天界面和 Markdown | `ConversationView.swift` 和 `ReplyMarkdown.swift`。流式内容和历史消息共用渲染器，持久化保留原始文本。 |
| 会话、记忆与提醒 | `Conversation.swift` 定义存储格式，`PartnerStore.swift` 管理状态、持久化和 EventKit 操作。读取旧数据时保留兼容性。 |
| 提供商和凭据 | `Connection.swift` 管理端点、协议和钥匙串迁移，`ProviderEditor.swift` 与 `ProviderModelField.swift` 管理编辑和模型发现。 |
| 请求与工具 | `ResponsesAgent.swift` 驱动请求循环，`AnthropicMessages.swift` 组装 Anthropic 内容块，`ProviderTurn.swift` 统一工具调用结果。每轮使用发送时选定的连接。 |
| 后台标题 | 标题任务按会话 ID 回写。切换会话或收到更新回复时，旧请求的结果不能覆盖新标题。 |

记忆和提醒的工具调用先生成待确认卡片，由用户确认后写入。测试提供商行为时使用模拟端点和测试用密钥。

## 运行测试

首次检出或更改工程配置后，先生成工程，再执行对应的测试。

```sh
python3 script/build.py --generate-only
xcodebuild -scheme PartnerCoreTests -destination 'platform=macOS' test
```

核心测试位于 `Tests/`，覆盖协议、工具回传、持久化和 Markdown。界面测试位于 `UITests/`，使用 `PartnerPhoneTests` scheme。在 Xcode 中选择已安装的 iPhone 模拟器后执行 Test。提醒事项用例需要在测试模拟器中允许 Partner 访问提醒事项。
