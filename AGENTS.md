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
| 聊天界面和 Markdown | `Partner/Views/Chat/` 下的 `ConversationView.swift` 管理输入和消息列表，`MessageView.swift` 显示单条消息和确认卡。流式内容和历史消息共用 Markdown 渲染器，持久化保留原始文本。 |
| 会话与附件 | `Partner/Conversations/` 下的 `Conversation.swift` 定义存储格式，`PartnerStore.swift` 管理状态、持久化和卡片确认，`AttachmentFiles.swift` 管理附件文件。读取旧数据时保留兼容性。 |
| 提供商和凭据 | `Partner/Agent/Connection.swift` 管理端点、协议和钥匙串迁移。`Partner/Views/Providers/` 包含提供商编辑和模型选择界面。 |
| 模型请求 | `Partner/Agent/` 下的 `ResponsesAgent.swift` 驱动工具循环，`ResponsesAgent+Transport.swift` 处理 HTTP 和流式响应，`AnthropicMessages.swift` 与 `ProviderTurn.swift` 处理协议差异。每轮使用发送时选定的连接。 |
| 系统工具 | `Partner/Tools/` 存放提醒、日历、定位、通讯录、地点、天气、健康、剪贴板、地理围栏、网页搜索和网页抓取的接口。工具开关在 `Partner/Views/SettingsView.swift`，权限说明和本地化文案在 `Partner/Resources/`。 |
| 后台标题 | 标题任务按会话 ID 回写。切换会话或收到更新回复时，旧请求的结果不能覆盖新标题。 |
| 回复通知与后台运行 | 回复完成时，若用户不在前台或已切到其他对话，`Partner/Conversations/ReplyNotifier.swift` 发送一条本地通知（对话标题加回复摘要）。`PartnerStore` 在请求进行中进入后台时为 iOS 预留 `beginBackgroundTask` 时间。开关在设置的「后台运行」中，偏好仅存本机。 |

记忆、提醒、本地通知、邮件草稿、剪贴板写入、地理围栏、日程和提醒的修改删除以及写入联系人的工具调用先生成待确认卡片，由用户确认后写入。需要引用已有日程或提醒的修改操作使用仅本轮有效的 token，系统标识符不发给模型。地理围栏保存在 `Library.geofences` 中，仅本机持久化，启用时需要「始终」位置权限。测试提供商行为时使用模拟端点和测试用密钥，联系人测试使用虚构数据。

## 运行测试

首次检出或更改工程配置后，先生成工程，再执行对应的测试。

```sh
python3 script/build.py --generate-only
xcodebuild -scheme PartnerCoreTests -destination 'platform=macOS' test
```

核心测试位于 `Tests/`，覆盖协议、工具回传、持久化和 Markdown。界面测试位于 `UITests/`，使用 `PartnerPhoneTests` scheme。在 Xcode 中选择已安装的 iPhone 模拟器后执行 Test。提醒事项用例需要在测试模拟器中允许 Partner 访问提醒事项。
