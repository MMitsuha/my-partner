# Partner

Partner 是 iPhone、iPad 和 Mac 上的个人 AI 伙伴。你可以和它聊周末想拍的照片，再顺着话题说「周六上午九点提醒我带相机」。Partner 会在对话里列出提醒内容和时间，等你点下「添加到提醒事项」，再写入系统提醒事项。

## 开始体验

首次打开时，点「试聊摄影示例」即可体验一段预设对话，无需 API Key。要自由聊天，点「连接模型」，或从侧栏进入「模型提供商」。

1. 添加提供商，选择 **OpenAI Responses** 或 **Anthropic Messages** 协议。
2. 填写 API Key。使用兼容服务时，可以修改 Base URL，支持 HTTP 和 HTTPS。服务返回模型列表后，Partner 会填入首个模型，也可自行选择或填写模型 ID。
3. 点「测试连接」检查文本回复、流式输出和工具调用，再保存。聊天页顶部可随时切换提供商，下一条消息开始使用新配置。

聊天支持实时 Markdown。想让 Partner 记住某个偏好，可以说「记住我喜欢一锅做饭」，再点「记住」。之后可在「记住的事」里查看和删除。

## 从源码运行

应用支持 iOS / iPadOS 17+ 和 macOS 14+。构建需要 Mac、完整的 Xcode、Python 3 和 XcodeGen。项目已使用 Xcode 26.6 构建验证。

```sh
git clone https://github.com/MMitsuha/my-partner.git
cd my-partner
brew install xcodegen
./script/build_and_run.sh
```

上面的脚本会生成 Xcode 工程、构建并打开 Mac 版。要运行 iOS 版，执行以下命令，然后在 Xcode 中选择 **Partner** scheme 和 iPhone 或 iPad 模拟器，点击 Run。

```sh
python3 script/build.py --generate-only
open Partner.xcodeproj
```

`python3 script/build.py` 默认构建两端的 Debug 版本，并打印产物路径。可以指定平台和配置，例如 `python3 script/build.py macos Release` 或 `python3 script/build.py ios-simulator Debug`。需要开发团队签名时，在生成工程前设置 `XCODE_DEVELOPMENT_TEAM` 为自己的 Apple Developer Team ID。

## 数据与模型请求

对话、草稿和已确认的偏好保存在当前设备，提供商配置和 API Key 保存在系统钥匙串。发送普通消息时，当前话题和已保存的偏好会发给所选服务。每轮回复完成后，Partner 会向同一服务额外请求一次短标题，使用现有标题和最近最多四条消息的摘录。

## 项目文档

开发和测试说明见 [AGENTS.md](AGENTS.md)，版本变更见 [CHANGELOG.md](CHANGELOG.md)。项目采用 [MIT 许可证](LICENSE)。
