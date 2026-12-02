<p align="center">
  <img src="docs/assets/partner-icon.png" width="128" height="128" alt="Partner 应用图标">
</p>

<h1 align="center">Partner</h1>

<p align="center">给 iPhone、iPad 和 Mac 的原生 AI 伙伴</p>

<p align="center">
  <strong>iOS / iPadOS 17+</strong> · <strong>macOS 14+</strong> · <strong>SwiftUI</strong>
</p>

<p align="center">
  <a href="#快速上手">快速上手</a> ·
  <a href="#主要功能">主要功能</a> ·
  <a href="#从源码运行">从源码运行</a> ·
  <a href="#数据与模型请求">数据说明</a>
</p>

## 快速上手

首次打开 Partner，点 **「试聊摄影示例」** 就能体验一段预设对话，无需 API Key。

> 「周六上午九点提醒我带相机。」

Partner 会在对话里列出提醒内容和时间。点 **「添加到提醒事项」** 后，这条提醒就会写入系统提醒事项。

### 连接自己的模型

1. 点 **「连接模型」**，或从侧栏打开 **「模型提供商」**，添加提供商。
2. 选择 **OpenAI Responses** 或 **Anthropic Messages**，填写 API Key。使用兼容服务时，可填写自定义 Base URL，支持 HTTP 和 HTTPS。
3. Partner 会尝试获取模型列表。如果模型栏为空，会自动填入列表中的首个模型。你也可以从列表选择或手动输入模型 ID。
4. 点 **「测试连接」** 检查文本回复、流式输出和工具调用，再保存。之后可以在聊天页顶部切换提供商，下一条消息会使用新配置。

## 主要功能

| 功能 | 用法 |
| --- | --- |
| **对话** | 查看实时渲染的 Markdown 回复，回到历史话题继续编辑草稿，或用自动生成的标题找到之前的对话。 |
| **附件** | 从照片图库或文件选择器添加图片、PDF 和 UTF-8 文本，和模型一起讨论附件内容。 |
| **记忆** | 说「记住我喜欢一锅做饭」，点「记住」后保存。之后可在「记住的事」里查看或删除。 |
| **提醒** | 在聊天中提出提醒，核对卡片上的内容和时间后，将它添加到 Apple 的「提醒事项」。 |
| **通讯录** | 在「设置」中分别开启读取或写入。可以按姓名查找联系人、列出所有获准访问的联系人，也可以在确认卡上核对并新建联系人。修改已有联系人需要同时开启读取和写入。 |

## 从源码运行

需要一台 Mac，并安装完整的 Xcode、Python 3 和 XcodeGen。项目使用 Xcode 26.6 验证过构建。

### 在 Mac 上运行

```sh
git clone https://github.com/MMitsuha/my-partner.git
cd my-partner
brew install xcodegen
./script/build_and_run.sh
```

脚本会从 `project.yml` 生成 Xcode 工程，然后构建并打开 Partner。

### 在 iPhone 或 iPad 模拟器中运行

完成上面的克隆和依赖安装后，在仓库目录执行以下命令。

```sh
python3 script/build.py --generate-only
open Partner.xcodeproj
```

在 Xcode 中选择 **Partner** scheme 和 iPhone 或 iPad 模拟器，点击 **Run**。

<details>
<summary>构建选项与签名</summary>

`python3 script/build.py` 默认构建 macOS 和 iOS 模拟器的 Debug 版本，并打印产物路径。也可以指定平台和配置。

```sh
python3 script/build.py macos Release
python3 script/build.py ios-simulator Debug
```

需要开发团队签名时，在生成工程前将 `XCODE_DEVELOPMENT_TEAM` 设为自己的 Apple Developer Team ID。

</details>

## 数据与模型请求

对话、草稿、附件和已确认的偏好保存在当前设备。提供商配置和 API Key 保存在系统钥匙串。

发送消息时，当前话题的对话内容、附件和已保存的偏好会发给所选的模型服务。每轮回复完成后，Partner 会向同一服务请求一个简短的标题，请求包含现有标题和最近最多四条消息的文字摘录。

按姓名查找联系人时，最多会将 10 条匹配记录的姓名、电话和邮箱发给本轮使用的模型服务。请求列出所有联系人时，会一次发送所有获准访问的联系人的这些信息。

## 项目文档

[开发与测试指南](AGENTS.md) · [更新日志](CHANGELOG.md) · [MIT 许可证](LICENSE)
