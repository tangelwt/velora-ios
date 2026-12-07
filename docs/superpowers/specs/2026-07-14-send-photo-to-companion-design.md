# 发图给AI看 — 设计文档

2026-07-14

## 背景

聊天输入框已经有"选照片"按钮（PhotosPicker）、照片气泡渲染、照片压缩逻辑，但选完照片后只是本地存一条消息，从未真正发给 AI，AI 也从不"看图回复"。本次把这条链路接通。

后端文字模型已在同一会话内合并为统一使用 `meta-llama/llama-4-scout`（原生支持多模态识图），不再按订阅分档，这是本功能的前提。

## 流程

1. 用户点"+"选照片 → 照片进入"待发送"状态，显示缩略图预览在输入框上方，可以点 × 取消。
2. 文字输入框保持可用：可以打字当配文，也可以不打直接点发送。
3. 点发送 → 照片（必要时先压缩/限制最大边长）+ 配文（可为空）一起发给 AI。
4. AI 回复方式和现在纯文字消息完全一样：打字机效果、可停止、失败有兜底提示、计入每日免费聊天次数。

## 改动范围

### 1. `Packages/ChatXNetworking/Sources/ChatXNetworking/DTOs/ChatStreamDTOs.swift`
`ChatMessageDTO` 增加一个可选字段 `imageBase64: String?`（不带 `data:` 前缀的纯 base64），`content` 字段继续当文字/配文用。

### 2. `Packages/ChatXNetworking/Sources/ChatXNetworking/Services/BackendLLMService.swift`
`chatStream` 组装请求体时，如果某条消息带 `imageBase64`，把该消息的 `content` 从字符串换成数组形式：
```json
[
  {"type": "text", "text": "<配文，可为空字符串>"},
  {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64,<...>"}}
]
```
这是 OpenAI/OpenRouter 通用的多模态消息格式，网关那边已经能直接透传（见下）。`messages` 数组类型从 `[[String: String]]` 放宽为 `[[String: Any]]`。

### 3. `ChatXApp/iOSApp/Features/GlobalCompanion/GlobalCompanionPrototypeView.swift`
- `inputBar`：加一个 `@State private var pendingImageData: Data?`。选完照片后不再立即发送，而是存进这个状态，输入框上方显示缩略图 + 取消按钮。
- `handleSelectedPhoto`：改成压缩（JPEG quality 0.82，并把最长边限制在约 1024px 内，避免原图太大拖慢/费钱）后存入 `pendingImageData`，不再直接 append 消息。
- 发送逻辑（`sendMessage` 或新函数）：如果 `pendingImageData` 有值，构造 `.userImage(data:, caption:)` 消息（caption = 当前输入框文字，可为空），调用 `streamReply` 时带上图片；发送完清空 `pendingImageData` 和输入框。
- `FigmaChatMessage.chatDTO`：`.userImage` case 映射到 `ChatMessageDTO`，把 `Data` base64 编码填入 `imageBase64`。
- `runtime.streamReply(...)`：新增可选参数 `imageData: Data? = nil`，有值时把它编进本次发送的 `ChatMessageDTO`。其余逻辑（每日次数检查、失败兜底、记忆提取）不变，图片消息和文字消息走同一条路径、同样计入每日免费额度。

### 4. 后端网关 `VeloraGateway/`
**不需要改动。** `textProviders.js` 里的 `normalizeMessages()` 已经能透传数组类型的 `content`（图文混合格式）直接转发给 OpenRouter；且文字模型已统一为支持识图的 `llama-4-scout`。

清理：`textProviders.js` 里 `messagesHaveImage()` 函数一直没被调用（半成品遗留），本次一并删除。

## 边界情况

- 单条消息只支持一张图片（不做多图，现有 PhotosPicker 也是单选）。
- 图片理解失败（模型拒绝/网络错误）复用现有的 `streamReply` 失败兜底文案，不单独做新 UI。
- 发图和发文字一样占用免费用户每日聊天次数，不额外收金币（金币只用于生图，这条已有共识）。
