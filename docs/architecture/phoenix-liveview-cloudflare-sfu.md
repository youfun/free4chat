# free4chat Phoenix LiveView + Cloudflare Raw SFU 架构规格

- 状态：评审稿
- 目标读者：free4chat 前后端、基础设施与安全维护者
- 范围：将现有 React/Next + Phoenix/Membrane 方案迁移为 Phoenix LiveView 混合架构
- 输入依据：`frontend/src/hooks/RoomMediaHook.ts`、`frontend/src/hooks/RoomMediaHook.md`、现有 `frontend` React 客户端、现有 `backend` Phoenix/Membrane 服务，以及 Cloudflare Realtime Connection API

## 1. 摘要与架构决策

目标架构采用一个清晰边界：**Phoenix 是控制面，浏览器到 Cloudflare Realtime Raw SFU 的 WebRTC 连接是媒体面**。

```diagram
┌──────────────────────────── Browser ────────────────────────────┐
│                                                                │
│  ┌──────────────────────┐  pushEvent / handleEvent  ┌────────┐ │
│  │ Phoenix LiveView DOM │◀──────────────────────────▶│ Media  │ │
│  │ UI、表单、消息列表   │                            │ Client │ │
│  └──────────┬───────────┘                            └───┬────┘ │
│             │ LiveView WebSocket                         │      │
└─────────────┼────────────────────────────────────────────┼──────┘
              │ 控制/状态                                 │ SRTP
              ▼                                           ▼
┌──────────────────────── Phoenix ───────────────┐   ┌───────────┐
│ RoomLive / Presence / RoomState                │   │Cloudflare │
│ Chat / AI / RealtimeClient（凭据仅在此处）     │──▶│Raw SFU    │
└────────────────────────────────────────────────┘HTTPS API      │
                                                     └───────────┘
```

核心决策：

1. Phoenix LiveView 负责路由、HEEx UI、房间成员、Presence、文字聊天、AI 会话状态和媒体控制状态。
2. 精简 TypeScript `MediaClient` 以一个 LiveView Hook 实现，只负责浏览器能力：
   - `getUserMedia`；
   - 每个浏览器恰好一个 `RTCPeerConnection`；
   - 本地/远端 `MediaStreamTrack`；
   - `audio.srcObject`；
   - Web Audio 分析与 Canvas 绘制；
   - SDP offer/answer 和 ICE gathering。
3. MediaClient 不管理房间成员、聊天、AI、业务状态或 Cloudflare 凭据，也不直接调用 Cloudflare HTTPS API。
4. Phoenix 通过 Cloudflare Realtime Connection API 创建 session、发布/订阅/关闭 track、提交 renegotiation answer。
5. 浏览器媒体包直接连接 Cloudflare SFU；Phoenix 不转发 RTP/SRTP，不再运行 Membrane RTC Engine、集成 TURN 或 Membrane 浏览器协议。
6. `RoomMediaHook.ts/.md` 是迁移起点而不是不可变实现。本规格保留其主要事件，并增加 negotiation ID 与 `media:ready`，消除初始 answer 与首个远端 offer 的竞态。

## 2. 目标与成功标准

### 2.1 目标

- 单一 Phoenix 应用提供页面与实时控制面，不再部署独立 Next 前端。
- 用户无需注册即可按房间名和昵称进入房间。
- 房间内 Presence、静音状态和媒体状态一致可见。
- 支持实时文字聊天；`@luna` 触发服务端 AI，并保留有限的房间上下文与限流状态。
- 每个参与者发布一条麦克风 track，并订阅同房间其他参与者的麦克风 track。
- Cloudflare Realtime App ID/token 和 AI token 不出现在 HTML、JS bundle、LiveView payload 或浏览器网络请求中。
- LiveView patch 不破坏现有 `audio.srcObject`、`RTCPeerConnection` 或 Web Audio 节点。
- 正常离开、断线、超时与部分失败均有有界资源清理。

### 2.2 可验收结果

- 两个浏览器加入同一房间后互相可见、可听、可静音并实时聊天。
- 第三个浏览器加入时，三个 session 的 track 路由最终收敛且没有重叠 SDP negotiation。
- Presence 或聊天 DOM 更新时正在播放的远端音频不中断。
- LiveView 短暂重连不会创建并行 PeerConnection；硬刷新会创建新媒体 generation 并清理旧 generation。
- 服务端 HTTP mock 能证明每个 SFU 请求带服务端 Bearer token，而客户端产物不含 token。
- 项目依赖和前端产物中不再包含 `@membraneframework/membrane-webrtc-js`，运行时不再启动 Membrane RTC Engine/TURN。

## 3. 现状与迁移影响

### 3.1 现有 React 客户端

当前 `frontend` 中：

- `pages/index.tsx`、`pages/room.tsx` 管页面与本地 React 状态；
- `services/chat.ts` 同时管理 Phoenix Channel、Membrane WebRTC、媒体、成员和文字消息，职责耦合；
- `UserCard.tsx` 和 `AudioVisualizer.tsx` 直接持有浏览器媒体对象；
- `RoomMediaHook.ts` 增量包已经给出更合理的浏览器媒体边界。

迁移后 React/Next、RxJS store、Phoenix Channel 客户端和 Membrane 浏览器库全部退出运行路径。可在 LiveView 达到功能等价后删除 `frontend`；迁移期间不得让旧客户端和新 LiveView 同时写同一房间状态。

### 3.2 现有 Phoenix/Membrane 服务

当前 `backend` 中：

- `Free4chat.Room` 启动 Membrane RTC Engine 和 WebRTC endpoint；
- `Free4chatWeb.PeerChannel` 转发 Membrane media event 与 text event；
- `Free4chat.Application` 启动 Membrane telemetry、集成 TURN、DTLS 和集群相关进程；
- router 目前没有可用的浏览器页面/LiveView 路由。

迁移后由 LiveView、Presence、房间状态进程和 Cloudflare API client 替代以上 RTC/Channel 路径。健康检查可以保留；Membrane 专属 metrics scrape endpoint 应移除或改为新控制面指标。

### 3.3 已上传 Hook 的保留与修正

保留：

- 单 Hook root；
- 单 PeerConnection；
- ICE gathering 完成后才向 HTTPS 信令发送 SDP；
- negotiation promise queue；
- `mid -> peerId/trackName` 映射；
- DOM patch 后重挂 `srcObject`；
- 本地即时静音；
- visualizer 生命周期清理。

需要修正：

1. 初始 `media:join` reply 返回后，Hook 必须先 `setRemoteDescription(answer)`，再发送 `media:ready`。服务端在收到 ready 前不得为该 session 创建远端订阅。
2. 每次服务端 offer 必须带唯一 `negotiationId`；answer 回传同一 ID，服务端拒绝过期/重复 answer。
3. `media:remote-offer` 处理前注册 mappings，answer 成功后才处理下一 offer。
4. `track` 事件早于 mapping 时，按 `mid` 暂存 track，mapping 到达后再归属，不能长期退回到 `event.track.id`，否则 UI peer 归属错误。
5. `updated()` 除远端流外也要重挂本地流，因为 LiveView 可能替换本地 participant card。
6. `waitForIceGathering` 需要超时和 closed 状态处理，避免 Promise 永不完成。
7. `destroyed()` 只做 best-effort leave；服务端不得依赖该消息完成清理。
8. 所有异步回调检查 media generation/operation ID，旧 generation 的 reply 不得修改新连接。

## 4. 组件边界与职责

### 4.1 Phoenix Web 层

#### `HomeLive`

- 渲染房间名、昵称输入和最近房间（若保留该体验）；
- 校验输入长度与字符规则；
- 使用 `push_navigate` 进入 `/rooms/:room_id?name=...`；
- 不请求麦克风，不持有房间状态。

#### `RoomLive`

- 解析并校验 room/name；
- 生成或恢复 `peer_id` 与 media generation；
- 订阅房间 PubSub topic，加入 Presence；
- 渲染参与者、聊天、AI 和媒体状态；
- 实现本文定义的 LiveView media/chat 事件；
- 驱动 `RealtimeClient` 的异步操作并向 Hook `push_event`；
- 为当前 peer 串行化 SFU negotiation；
- 在终止或 leave 时发起幂等清理。

`RoomLive` 不处理 RTP，不接触 `MediaStream`，不解析 SDP 内容。

#### `Free4chatWeb.Presence`

- 以 `room:<room_id>` topic 跟踪在线 peer；
- Presence metadata 仅含可公开 UI 状态：`peer_id`、`name`、`muted`、`media_status`、`joined_at`；
- 不把 Cloudflare token、session ID 或 track ID 暴露给 HEEx/客户端。

Presence 表示“控制面在线”，不是“音频已连通”。UI 应分别展示 online 与 media status。

### 4.2 Phoenix 领域/基础设施层

#### `RoomState`

每个活跃房间一个临时进程，建议由 `DynamicSupervisor + Registry` 管理。职责：

- 保存最近 N 条消息（建议 100）；
- 保存 Luna 最近 N 条上下文（建议 20）；
- 保存房间 AI 小时窗口计数（默认 30 次/小时）；
- 保存服务器内部 media route registry；
- 广播聊天、AI 和 publisher 变化；
- 房间空置一段时间后终止。

它不是媒体服务器。第一阶段状态可仅驻内存；是否跨节点/重启持久化见待决问题。

#### `RealtimeClient`

Cloudflare HTTPS API 的唯一调用边界：

```elixir
@callback create_session(correlation_id()) :: {:ok, session()} | {:error, error()}
@callback publish_tracks(session_id(), sdp(), [local_track()]) ::
            {:ok, track_response()} | {:error, error()}
@callback subscribe_tracks(session_id(), [remote_track()]) ::
            {:ok, negotiation()} | {:error, error()}
@callback renegotiate(session_id(), sdp()) :: :ok | {:error, error()}
@callback close_tracks(session_id(), [mid()], keyword()) :: :ok | {:error, error()}
```

- 使用受监督 HTTP client/pool；
- 设置 connect/request timeout；
- 统一解析非 2xx、`errorCode`、`errorDescription` 和逐 track error；
- 日志只记录 operation、room hash、peer hash、status、latency、Cloudflare request/correlation ID，不记录 token 或完整 SDP；
- 仅对明确可安全重试的请求重试。`sessions/new`、`tracks/new` 在响应未知时不得盲重试。

#### `AIClient`

- 服务端调用 Cloudflare AI Gateway/OpenAI-compatible endpoint；
- 系统 prompt、model、超时和错误映射集中配置；
- 过滤 `<think>` 标签，限制 reply 长度；
- 由 `RoomState` 串行化同一房间 AI 请求并维护历史/限流；
- AI 失败不阻塞普通聊天。

### 4.3 浏览器 `MediaClient` Hook

唯一职责：

- 用户手势触发权限请求；
- 建立/关闭一个 PeerConnection；
- 生成 local offer、应用 server answer/offer、生成 answer；
- 管理本地音频 track 和远端 streams；
- 本地静音即时生效；
- 把 stream 重挂到 LiveView 当前 DOM；
- 管理 Web Audio/Canvas；
- 上报有限状态和安全的错误分类。

明确禁止：

- 直接调用 Cloudflare HTTPS API；
- 持有 App ID/token/AI token；
- 自己维护 Presence/参与者列表；
- 自己广播聊天或 AI 消息；
- 创建多个 PeerConnection 来绕开 negotiation；
- 引入 Membrane 浏览器客户端。

## 5. 状态模型

### 5.1 标识符

| 标识 | 生成方 | 可见性 | 生命周期 |
|---|---|---|---|
| `room_id` | 用户/服务端校验 | URL、房间成员 | 逻辑房间 |
| `client_instance_id` | 浏览器 sessionStorage 随机值 | Phoenix connect params | 浏览器 tab 生命周期 |
| `peer_id` | Phoenix 随机生成或签名恢复 | 房间成员 | 一次逻辑 Presence |
| `media_generation` | Phoenix 单调递增随机 generation | Phoenix + Hook | 一次 PeerConnection |
| `session_id` | Cloudflare | 仅 Phoenix/Hook 的受限信令字段 | 一次 PeerConnection |
| `track_name` | Phoenix，建议 `<peer_id>:mic:<generation>` | 仅控制面 | 一条发布 track |
| `mid` | SDP/Cloudflare | Phoenix + Hook | session 内 transceiver |
| `negotiation_id` | Phoenix | Phoenix + Hook | 一次 server-offer/answer |

session/track ID 不是凭据，但可用于破坏连接，因此不得写入 Presence metadata、DOM data attribute、日志或聊天 payload。`session_id` 只能出现在 Hook 与当前 LiveView 之间的事件中，并由服务端校验属于当前 peer。

### 5.2 服务端 peer media state

建议状态：

```text
PeerMedia {
  peer_id,
  client_instance_id,
  generation,
  session_id,
  phase: idle | creating | awaiting_initial_ready | ready | renegotiating | closing | failed,
  published: %{track_name => %{mid, kind}},
  subscriptions: %{publisher_peer_id => %{session_id, track_name, mid}},
  pending_subscriptions: queue,
  active_negotiation: nil | %{id, offered_mids, deadline},
  last_status,
  lease_expires_at
}
```

不变量：

1. 一个 `(peer_id, generation)` 最多对应一个 Cloudflare session。
2. 一个 session 同时最多存在一个未完成 server-offer negotiation。
3. 同一 publisher track 对同一 subscriber session 最多订阅一次。
4. 只有 `ready` phase 可创建远端订阅。
5. event 中的 generation/session/negotiation ID 必须与当前 state 完全匹配。
6. `closing/failed` generation 不接受新的 track 或 answer。

### 5.3 房间与消息状态

```text
RoomState {
  room_id,
  messages: bounded_queue<Message>,
  publishers: %{peer_id => PublishedTrack},
  ai_history: bounded_queue<AiMessage>,
  ai_rate: %{window, count},
  ai_request: nil | request_ref,
  last_activity_at
}

Message {
  id, peer_id, name, type: user | bot | system,
  body, inserted_at
}
```

消息 ID 与时间由 Phoenix 生成。昵称从当前 socket assigns 读取，不能信任客户端提交的 name。消息正文限制长度（建议 2,000 Unicode code points），HEEx 按文本转义，不接受原始 HTML。

## 6. 端到端数据流

### 6.1 页面、Presence 与聊天

1. `HomeLive` 导航到房间。
2. `RoomLive.mount/3` 校验 room/name；connected mount 订阅 PubSub、获取/启动 `RoomState` 并 `Presence.track`。
3. Presence diff 触发参与者 assign 更新；HEEx patch participant 列表。
4. `chat:send` 由 `RoomLive` 校验后交给 `RoomState`；RoomState 赋 ID、保存并广播。
5. 各 RoomLive 收到广播后更新 bounded message stream。
6. 若消息包含显式 `@luna` mention，RoomState 排队服务端 AI 请求；AI reply 作为 `bot` message 广播。

### 6.2 初次发布麦克风

```diagram
Browser MediaClient       RoomLive/RoomState       RealtimeClient       Cloudflare SFU
        │                        │                        │                    │
        │ getUserMedia           │                        │                    │
        │ createOffer + ICE      │                        │                    │
        │ media:join             │                        │                    │
        │ {generation, SDP,...}  │                        │                    │
        │───────────────────────▶│ create_session         │                    │
        │                        │───────────────────────▶│ POST session/new   │
        │                        │                        │───────────────────▶│
        │                        │ publish_tracks         │ POST tracks/new    │
        │                        │───────────────────────▶│───────────────────▶│
        │      reply {sessionId, answer, tracks}          │                    │
        │◀───────────────────────│                        │                    │
        │ setRemoteDescription   │                        │                    │
        │ media:ready            │                        │                    │
        │───────────────────────▶│ register publisher + route pending tracks   │
        │                        │                        │                    │
        │════════════════════════════════ SRTP media ════════════════════════▶│
```

`media:join` 内的 `roomId` 仅作一致性检查；权威 room ID 来自 socket assigns。服务端先创建 session，再用浏览器 offer 发布 local microphone track。任何一步失败都进入补偿清理；响应未知时记录 orphan candidate，由后台 janitor 尝试查询/关闭，而不是重复创建。

### 6.3 订阅远端 track

当 publisher ready 后，RoomState 广播内部 `publisher_available`。每个其他 `RoomLive`：

1. 若自己的 session 尚未 ready，将 publisher 放入去重 pending queue。
2. 若没有 active negotiation，批量取当前 pending tracks，调用 `POST tracks/new`，location 为 `remote`。
3. Cloudflare 返回 `requiresImmediateRenegotiation: true`、server offer、每条 track 的 mid。
4. 服务端建立 `{mid, peerId, trackName}` mappings，生成 `negotiationId`，向 Hook push `media:remote-offer`。
5. Hook 先注册 mapping，再应用 offer、创建 answer、等待 ICE complete，发送 `media:renegotiate`。
6. 服务端校验 generation/session/negotiation ID，调用 `PUT renegotiate`。
7. 成功 reply 后标记 subscriptions active，并处理下一批 pending tracks。

若 Cloudflare 返回不需要 renegotiation，则直接推 `media:track-mappings` 并标记 active。不得假定所有 `tracks/new` 都产生 offer。

### 6.4 静音

1. 点击静音后 Hook 立即设置本地 track `enabled = false/true` 并更新按钮 `aria-pressed`。
2. Hook 发送 `media:mute-changed {generation, muted}`。
3. RoomLive 校验并更新 Presence metadata。
4. 其他 LiveView 仅更新静音 UI；不操作该远端 track。

静音不调用 Cloudflare track close。这样取消静音无需 renegotiation。

### 6.5 离开与远端移除

- 主动离开：Hook 停止 tracks/AudioContext/animation frames/PC，并发送 `media:leave`；Phoenix 将 generation 标记 closing，调用 `tracks/close`（优先 `force: true`），从 route registry 删除 publisher，最后取消 Presence。
- participant 离开：其他 peer 把对应 subscription 标记 closing，并调用自己的 session `tracks/close`。第一阶段使用 `force: true` 避免额外 offer；transceiver 可在 session 生命周期内保持 inactive，不复用。
- LiveView 崩溃/网络断开：RoomState lease 到期后执行同一幂等清理。Hook `destroyed()` 只是加速路径，不能是唯一清理保证。

## 7. LiveView 事件契约

所有事件 payload 都需要 schema 校验、长度限制和当前 socket 归属检查。未知字段忽略；缺失/类型错误返回稳定 error code，不返回内部异常。

### 7.1 Client -> Server

#### `media:join`

```json
{
  "roomId": "room-slug",
  "generation": "opaque-generation",
  "sessionDescription": {"type": "offer", "sdp": "..."},
  "tracks": [
    {"kind": "audio", "location": "local", "mid": "0", "trackName": "microphone"}
  ]
}
```

Reply：

```json
{
  "sessionId": "cf-session-id",
  "generation": "opaque-generation",
  "sessionDescription": {"type": "answer", "sdp": "..."},
  "tracks": [{"mid": "0", "peerId": "peer-id", "trackName": "server-track-name"}]
}
```

失败：`{"error": "invalid_offer|already_joined|sfu_unavailable|timeout"}`。

客户端给出的 `trackName` 只是逻辑提示；发送给 Cloudflare 的唯一 track name 由服务端生成。

#### `media:ready`（在上传契约上新增，必须）

```json
{"generation": "opaque-generation", "sessionId": "cf-session-id"}
```

表示 Hook 已成功应用 initial answer。Reply 为 `{}` 或稳定 error。收到它之前服务端不得向此 session 添加 remote tracks。

#### `media:renegotiate`

```json
{
  "generation": "opaque-generation",
  "sessionId": "cf-session-id",
  "negotiationId": "server-generated-id",
  "sessionDescription": {"type": "answer", "sdp": "..."}
}
```

Reply：`{}` 或 `{"error": "stale_negotiation|invalid_answer|sfu_unavailable"}`。

#### `media:mute-changed`

```json
{"generation": "opaque-generation", "muted": true}
```

静音媒体动作已在本地完成；服务端只更新状态。

#### `media:leave`

```json
{"generation": "opaque-generation", "sessionId": "cf-session-id"}
```

清理操作幂等；重复 leave 回复成功。

#### `media:status`

```json
{"generation": "opaque-generation", "status": "connecting|connected|disconnected|failed|closed"}
```

只更新 UI/telemetry。服务端对 status 使用 allowlist，不能把客户端状态当作资源存在性的权威来源。

#### `media:error`

```json
{"generation": "opaque-generation", "code": "permission_denied|ice_timeout|webrtc_failed|unknown"}
```

浏览器仅发送分类 code；原始浏览器异常可留在本地 console，避免把设备名或敏感 SDP 送入 telemetry。

#### `chat:send`

```json
{"body": "hello"}
```

服务端从 socket 获取 peer/name，校验 Unicode 长度、速率和空白；reply 为 `{}` 或 error code。

### 7.2 Server -> Client

#### `media:remote-offer`

```json
{
  "generation": "opaque-generation",
  "sessionId": "cf-session-id",
  "negotiationId": "server-generated-id",
  "sessionDescription": {"type": "offer", "sdp": "..."},
  "tracks": [{"mid": "1", "peerId": "publisher-peer", "trackName": "publisher-track"}]
}
```

Hook 必须按 negotiation queue 串行执行，并回传同一 negotiation ID。

#### `media:track-mappings`

```json
{
  "generation": "opaque-generation",
  "tracks": [{"mid": "1", "peerId": "publisher-peer", "trackName": "publisher-track"}]
}
```

用于不需要 SDP negotiation 的 mapping 增量或修复早到 `track` 事件。

#### `media:set-muted`

```json
{"generation": "opaque-generation", "muted": true}
```

只用于明确的服务端管理动作；普通 Presence 更新不得触发它。

#### `media:leave`

```json
{"generation": "opaque-generation", "reason": "room_closed|duplicate_peer|session_expired"}
```

Hook 关闭本地媒体，不回声发送 leave。

## 8. Cloudflare Realtime 服务端接口与鉴权

### 8.1 基础配置

- Base URL：`https://rtc.live.cloudflare.com/v1`
- Header：`Authorization: Bearer <CLOUDFLARE_REALTIME_APP_TOKEN>`
- Header：`Content-Type: application/json`
- App ID 进入服务端 URL path；按本项目安全要求与 token 一样不渲染到客户端。

环境变量：

```text
CLOUDFLARE_REALTIME_APP_ID
CLOUDFLARE_REALTIME_APP_TOKEN
CLOUDFLARE_REALTIME_BASE_URL=https://rtc.live.cloudflare.com/v1  # 通常不覆盖
CLOUDFLARE_REALTIME_CONNECT_TIMEOUT_MS=3000
CLOUDFLARE_REALTIME_REQUEST_TIMEOUT_MS=10000
```

应用启动时生产环境必须校验 App ID/token 存在。日志、crash report、telemetry metadata 和 error reply 都不得包含 token。

### 8.2 使用的 API

#### 创建 session

`POST /apps/{appId}/sessions/new?correlationId=<opaque-id>`

成功为 HTTP 201，读取 `sessionId`。correlation ID 使用不可逆 room/peer hash 或随机 operation ID，不发送昵称和原始 room 名。

#### 发布 local track

`POST /apps/{appId}/sessions/{sessionId}/tracks/new`

```json
{
  "sessionDescription": {"type": "offer", "sdp": "..."},
  "tracks": [
    {"location": "local", "mid": "0", "trackName": "unique-server-name", "kind": "audio"}
  ]
}
```

读取 answer、track mid/name、逐 track error 和 `requiresImmediateRenegotiation`。

#### 订阅 remote track

同一 `tracks/new` endpoint：

```json
{
  "tracks": [
    {"location": "remote", "sessionId": "publisher-session", "trackName": "publisher-track"}
  ]
}
```

通常返回 server offer、subscriber session 内的新 mid 和 `requiresImmediateRenegotiation: true`。

#### 提交 answer

`PUT /apps/{appId}/sessions/{sessionId}/renegotiate`

```json
{"sessionDescription": {"type": "answer", "sdp": "..."}}
```

只有当前 active negotiation 可调用。

#### 关闭 track

`PUT /apps/{appId}/sessions/{sessionId}/tracks/close`

```json
{"tracks": [{"mid": "1"}], "force": true}
```

第一阶段用 `force: true` 停止数据流并避免额外 SDP 往返。若后续需要复用 transceiver 或长时 session 控制，再设计 force=false 的关闭 negotiation。

### 8.3 HTTP 失败语义

- 401/403：配置或权限故障，熔断短期后续请求并报警，不向用户暴露细节。
- 404：session/track 已过期；将 generation 标记 failed，通知 Hook 重建。
- 409/422 或 body `errorCode`：协议/状态错误；不自动重试，记录 operation ID。
- 429：尊重 `Retry-After`，UI 显示服务繁忙；不重复创建 session。
- 5xx/timeout：结果可能未知。读取类可重试；创建/添加类先进入 reconcile/orphan cleanup，不盲重试。

## 9. 成本与计费

本架构直接使用 **Cloudflare Realtime Raw SFU**，不是 RealtimeKit。因此不适用 RealtimeKit 的 participant-minute 计费；适用 Cloudflare Realtime SFU/TURN 的流量计费。以下价格与口径依据 Cloudflare 官方文档在本规格修订时公布的信息（Realtime pricing 页面最后更新于 2026-04-21，TURN FAQ 最后更新于 2026-07-14）。上线前和预算评审时仍需重新核对官方价格。

### 9.1 官方计量口径

| 服务/方向 | 是否计费 | 当前公开价格 |
|---|---:|---:|
| Client/publisher -> Cloudflare SFU（推流 ingress） | 否 | $0/GB |
| Cloudflare SFU -> Client/subscriber（拉流 egress） | 是 | $0.05/GB |
| TURN client -> Cloudflare TURN（ingress） | 否 | $0/GB |
| Cloudflare TURN -> TURN client（egress，含认证成功后的 TURN overhead） | 是 | $0.05/GB |
| TURN server <-> peer 一侧的内部路径 | 不作为 TURN billing path | — |
| Cloudflare STUN `stun.cloudflare.com` | 否 | 免费且不限量 |

SFU 只对 **Cloudflare 发往订阅客户端**的字节计费。发布者上传到 SFU 的字节不收费，即使该 track 没有任何订阅者。TURN 按 RFC 8656 Figure 1 中 **Cloudflare TURN server 发往 TURN client** 的方向计量；客户端发往 TURN server 的方向免费。若通信两端都是独立 TURN client，则每个“TURN edge -> 对应 client”的接收方向都可能形成计量 egress。

### 9.2 SFU 与 TURN 共享免费额度

- 当前免费额度是 **每月前 1,000 GB**。
- 这 1,000 GB 是 Cloudflare Realtime **SFU 与 TURN 共用的一个额度**，不是 SFU 1,000 GB 加 TURN 1,000 GB。
- SFU 和 TURN 在 Cloudflare 账单中合并为一个 Realtime line item。
- 当月合计计量 egress 为 \(G\) GB 时，公开价格下的媒体流量费用为：

\[
\text{monthly cost} = \max(G - 1000, 0) \times \$0.05
\]

因此，本架构**不是“永久免费”**。只有当同一 Realtime 账单项下的月度 SFU + TURN 计量 egress 合计不超过当前 1,000 GB 免费额度时，Cloudflare Realtime 媒体流量费用才可能为 $0。超过额度会按当前 $0.05/GB 收费；Phoenix 托管、日志/监控、AI Gateway/Workers AI、域名及其他产品费用也不包含在该免费额度中。

### 9.3 同时使用 SFU 与 TURN 不重复计费

当受限网络中的浏览器通过 Cloudflare TURN 连接 Cloudflare Realtime SFU 时：

```diagram
Publisher ──▶ Cloudflare SFU ──▶ Cloudflare TURN ──▶ Subscriber
  ingress          inter-service（不重复计费）          egress（计一次）
   免费                                                    计费
```

Cloudflare 官方明确说明：Realtime TURN 与 Realtime SFU（以及 Cloudflare Stream WHIP/WHEP）之间的流量不会重复收费；SFU + TURN 同时用于同一数据路径时只收一次。也就是说，不能把同一媒体字节简单计算为一次 SFU egress 再加一次 TURN egress。

“不重复计费”不代表所有 TURN 流量免费：TURN 单独连接非 Cloudflare SFU/Stream peer 时，TURN server -> TURN client 的 egress 仍按共享额度和 $0.05/GB 计费；不同订阅者各自收到的媒体副本也分别属于 egress。

### 9.4 全互订阅的成本模型

本规格的首版媒体拓扑是：每个参与者发布一条麦克风 track，并订阅同房间其他所有参与者。房间人数为 \(n\)，每条音频的平均**实际计量 egress** 为 \(b\) kbit/s，房间运行 \(h\) 小时时：

- 发布 track 数：\(n\)；
- SFU 输出订阅 route 数：\(n(n-1)\)；
- 计费量近似为：

\[
G_{room} \approx \frac{n(n-1) \times b \times 3600h}{8 \times 10^6}
= 0.00045 \times n(n-1) \times b \times h \text{ GB}
\]

这说明全互订阅的 SFU egress 随人数按 \(O(n^2)\) 增长，而不是按参与者数线性增长。发布 ingress 虽然免费，但每个订阅者收到的每份副本都会贡献 egress。

下表仅作容量规划示例，假设每条音频平均实际计量速率为 **50 kbit/s**，使用十进制 GB，且该月没有其他 SFU/TURN 用量：

| 房间人数 | 订阅 routes | 每房间小时估算 | 示例月用量 | 超出 1,000 GB | 当前估算费用 |
|---:|---:|---:|---:|---:|---:|
| 4 | 12 | 0.27 GB | 5,000 room-hours = 1,350 GB | 350 GB | $17.50 |
| 12 | 132 | 2.97 GB | 500 room-hours = 1,485 GB | 485 GB | $24.25 |
| 50 | 2,450 | 55.125 GB | 20 room-hours = 1,102.5 GB | 102.5 GB | $5.13 |

“room-hour”表示一个该人数房间持续一小时。例如 100 个 4 人房间各运行 50 小时，共为 5,000 个 4 人 room-hours。

50 kbit/s 不是 Cloudflare 保证值或固定 Opus 账单速率，只是示例假设。真实计量受 Opus VBR/DTX、RTP/RTCP、UDP/IP、DTLS、重传、静音行为和 TURN overhead 影响。预算应使用 staging/production analytics 观测到的实际 egress，而不能只用 codec target bitrate；建议至少保留 20%–50% 容量余量。

### 9.5 成本风险与控制

- **人数是平方级成本杠杆**：从 12 人增加到 50 人不是约 4.2 倍 egress，而是从 132 增至 2,450 routes，约 18.6 倍。
- **免费额度按月共享**：同一 Realtime 账单项下的独立房间、staging、SFU 和 TURN 用量会共同消耗 1,000 GB，不能为每个房间重复使用额度。
- **静音不等于零流量**：是否接近零取决于客户端编码器和 DTX；预算不能假定 muted track 完全不产生字节。
- **重连/泄漏会产生额外订阅**：orphan session、重复 generation 或未关闭 track 会继续消耗 egress，因此 route 去重、lease 和 janitor 也是成本控制机制。
- **拒绝无限房间规模**：首版应设置 `ROOM_MAX_PEERS`（本规格建议 12），并在创建第 \(n(n-1)\) 条 route 前执行上限检查。
- **规模化时改拓扑**：大型房间应采用 active-speaker/按需订阅、角色化发布、stage/audience 或只订阅选定 tracks，把输出 route 从全互 \(O(n^2)\) 降至接近 \(O(n)\)。
- **预算与告警**：采集 SFU/TURN 月累计 egress、每 room-hour GB、每 peer-hour GB 和 active route 数；在免费额度的 50%/75%/90%/100% 设置告警，并配置 Cloudflare billing notification/budget controls（以账户支持能力为准）。

成本估算不得作为固定报价。Cloudflare 可以调整价格、免费额度或计量规则，生产预算以当期官方文档、Dashboard analytics 和实际账单为准。

## 10. DOM 与 Hook 生命周期

### 10.1 HEEx 所有权边界

Hook 只挂在稳定 root：

```heex
<section
  id="room-media"
  phx-hook="RoomMediaHook"
  data-room-id={@room_id}
  data-local-peer-id={@peer_id}
  data-media-generation={@media_generation}
>
  <button type="button" data-media-action="join">Join audio</button>
  <button type="button" data-media-action="toggle-mute">Mute</button>

  <article :for={participant <- @participants}
           id={"participant-#{participant.peer_id}"}
           data-media-peer-id={participant.peer_id}>
    <div id={"media-island-#{participant.peer_id}"} phx-update="ignore">
      <audio data-media-audio autoplay={participant.peer_id != @peer_id}></audio>
      <canvas data-media-visualizer width="320" height="48"></canvas>
    </div>
    <span>{participant.name}</span>
    <span>{participant.media_status}</span>
  </article>
</section>
```

边界规则：

- participant list、昵称、静音和状态文本由 LiveView patch；
- 只有每个 participant 内的 media island 使用 `phx-update="ignore"`，且有稳定唯一 ID；
- 不可在整个 `room-media` root 上设置 ignore，否则 LiveView 无法增删参与者；
- LiveView 可以增加/删除整个 participant article；Hook 在 `updated()` 中按 `data-media-peer-id` 查找新 island 并重挂 stream；
- Hook 不缓存 DOM element，只缓存 stream 和 peer ID，避免引用已分离节点；
- participant 删除时，Hook 在下一次 reconcile 停止该 peer visualizer；RoomState 的 track close 才是媒体路由权威清理。

### 10.2 Hook callbacks

- `mounted`：建立纯 JS state、委托 click handler、注册 server event handler，不自动请求麦克风。
- `beforeUpdate`：可记录当前 peer element set，用于 updated 后清理消失的 visualizer；不得清空 srcObject。
- `updated`：重挂本地与远端 streams、同步静音按钮、清理已不存在 peer 的 visualizer。
- `disconnected`：标记 signaling disconnected，但短暂保留 PC/media；启动 grace timer。
- `reconnected`：取消 timer，发送 resume/status；不得创建第二 PC。
- `destroyed`：取消 listener/timer/animation frame、关闭 AudioContext/PC/track，best-effort push leave。

## 11. 错误恢复、重连与并发

### 11.1 Negotiation 串行化

浏览器有 promise queue，服务端也必须有状态机；不能只依赖 WebSocket 消息顺序，因为 Cloudflare HTTP 是异步的。

- 每个 subscriber session 一次只执行一个 `tracks/new -> remote offer -> browser answer -> renegotiate`。
- 新 publisher 在 active negotiation 期间进入去重 queue；完成后尽可能批量订阅。
- active negotiation 设置 deadline（建议 15 秒）。超时将 generation 标记 failed，并要求完整重建，不尝试在不确定 signaling state 上继续。
- Hook 收到 generation 不匹配的 offer 直接忽略并上报 stale event metric。
- LiveView 收到 negotiation ID 不匹配的 answer 回复 `stale_negotiation`，不得提交 Cloudflare。

### 11.2 加入/离开竞态

- publisher 在 subscriber 的 `tracks/new` 完成前离开：若 API 已成功，立即 close 返回 mid；若未知，加入 cleanup queue。
- subscriber 在异步 HTTP 完成前离开：通过 generation 检查丢弃 UI reply，并清理响应中的 session/mid。
- 同一 peer 双击 Join：Hook `starting` + operation ID 阻止；服务端 phase 非 idle 时返回 `already_joined`。
- leave 与 join reply 交叉：旧 operation ID 的 reply 不应用；若 reply 新建了 session，Hook best-effort leave，服务端 async result handler 执行补偿关闭。
- Presence diff 可能合并/乱序：媒体路由使用 RoomState publisher registry 与 generation，不以 UI participant array 作为权威源。

### 11.3 LiveView 网络重连

- 短暂 WebSocket 断开期间 PC/SRTP 可以继续；Hook grace period（建议 15 秒）内不关闭媒体。
- 同一 DOM/LiveSocket reconnect 后发送 `{clientInstanceId, peerId, generation, sessionId}` 的 resume 请求；Phoenix 只在签名 reconnect token/lease 匹配时恢复。
- 无法恢复或 lease 已过期时，服务端 push `media:leave {reason: "session_expired"}`，Hook 完整关闭后由用户重新 Join。
- 硬刷新会销毁 PC；新页面必须使用新 generation。旧 session 由 disconnect cleanup/lease janitor 回收。

第一阶段可采用“LiveView 断线即要求重新加入”的较简单策略，但必须在 UI 明示，且保留服务端 lease 清理。透明 resume 属于后续增强，不能通过把 token/session 注册表暴露给浏览器实现。

### 11.4 浏览器媒体故障

- permission denied：不重试，显示操作指引；Presence 仍可聊天。
- device lost/track ended：上报并关闭当前 generation，允许用户再次 Join。
- ICE gathering 超时：关闭 generation；不要发送不完整 offer。
- `connectionState=disconnected`：短 grace timer；恢复 connected 则取消，超时进入 failed/rejoin。
- autoplay rejection：用户已经通过 Join 手势；仍失败时展示“点击启用音频”按钮，由 Hook 对现有 audio 调用 `play()`。
- AudioContext suspended：仅在用户手势后 resume；页面隐藏时可暂停绘图降低 CPU，不关闭媒体。

## 12. 资源清理

### 12.1 浏览器

- 停止所有 local tracks；
- `RTCPeerConnection.close()`；
- 所有 audio `srcObject = null`；
- cancelAnimationFrame；
- 关闭所有 AudioContext；
- 删除 streams/mappings/pending track 缓存；
- 自增 operation ID 使所有旧异步结果失效；
- 移除事件 listener 与 timeout。

### 12.2 Phoenix/Cloudflare

- leave、terminate、Presence leave 和 janitor 都调用同一幂等 cleanup function；
- 先将 state 标记 closing，阻止新订阅，再关闭订阅 mids 和发布 mids；
- 从 publisher registry 删除并广播；
- 清理失败进入有界重试队列，指数退避并设最大生命周期；
- 房间为空后延迟终止 RoomState，防止快速重连导致频繁重建；
- Cloudflare API 没有 session delete 时，通过关闭所有已知 tracks + PC 关闭完成清理；未知 orphan 依赖 reconcile/平台 session 生命周期。

## 13. 安全

### 13.1 凭据与信任边界

- Cloudflare Realtime token、App ID、AI Gateway token 只存在于 Phoenix runtime secret/config。
- 不使用 `NEXT_PUBLIC_*`、HEEx data attribute、LiveView connect params、JS bundle 或 local/sessionStorage 存储任何 Cloudflare credential。
- 浏览器提交的 roomId、peerId、sessionId、trackName、mid、name 都不可信；必须与 socket assigns/RoomState registry 对照。
- 仅当前 peer 可操作自己的 Cloudflare session；不能接受任意 sessionId 的 close/renegotiate。

### 13.2 输入与滥用防护

- room slug、昵称、消息设 Unicode 长度上限并规范化；禁止控制字符。
- LiveView join/chat/media event 分别限流；房间人数设置硬上限。
- SDP 设置合理 body 大小上限（例如 128 KiB），只允许 offer/answer 类型；不把 SDP写日志。
- AI 每房间与每 peer 双层限流；prompt 只包含有界历史。
- CSRF/session signing 使用 Phoenix 默认保护；LiveSocket 校验 origin。
- 生产启用 TLS、安全 cookie、严格 CSP。`connect-src` 仅允许自身 LiveView websocket；Cloudflare HTTPS API 不需要开放给浏览器。WebRTC/STUN 不是 CSP connect-src API 凭据通道。
- 昵称、聊天和 AI reply 都按纯文本渲染；链接化如需要必须使用安全 sanitizer。
- telemetry 使用 room/peer keyed hash，避免记录可识别昵称、原始 room、消息或 SDP。

### 13.3 权限策略

麦克风只在用户点击 Join audio 后请求。建议响应头设置：

```text
Permissions-Policy: microphone=(self), camera=()
```

本阶段无摄像头，因此明确禁用 camera。

## 14. Presence、聊天与 AI 归属

| 能力 | 权威所有者 | 浏览器职责 |
|---|---|---|
| 在线成员 | Phoenix Presence | 渲染 LiveView patch |
| 昵称/静音/媒体状态 | RoomLive + Presence metadata | Hook 只上报本地媒体状态 |
| 消息历史/广播 | RoomState/PubSub | 提交文本、渲染 patch |
| AI 历史/限流/in-flight | RoomState | 无直接 AI 请求 |
| AI provider 调用 | AIClient | 无 token、无 provider API |
| session/track route registry | RoomState + 当前 RoomLive media state | Hook 只保存当前 PC 所需 ID/mapping |
| 麦克风/PC/MediaStream/Web Audio | MediaClient Hook | 完全所有 |

`@luna` 流程：用户消息先作为普通消息入房间并广播；RoomState 检测 mention，按房间串行调用 AI。AI 超时或限流时广播可识别的系统消息或仅向请求者显示错误（产品选择见待决问题），不回滚用户消息。

## 15. 可观测性

### 15.1 Metrics

- LiveView：connected rooms、connected peers、mount/reconnect/terminate；
- Presence：join/leave、room size 分布；
- SFU：request count/latency/error by operation/status、active sessions、published/subscribed tracks、negotiation duration/timeout、cleanup backlog；
- Media client reports：permission denied、ICE timeout、connection failed（低基数 code）；
- Chat/AI：messages count、rate-limit count、AI latency/error、history size；
- 安全：schema rejection、ownership mismatch、rate limit，不记录 payload。

### 15.2 Logs/trace

每个控制面 operation 使用 `operation_id`，关联：LiveView event -> RealtimeClient request -> Cloudflare response -> push_event。metadata 只含 hashed room/peer、generation 前缀、operation、HTTP status、duration。完整 SDP、token、昵称、聊天内容、AI prompt/reply均禁止记录。

### 15.3 Health/readiness

- liveness：BEAM/Endpoint 存活；
- readiness：PubSub/Room supervisor 可用，且 Realtime/AI 配置格式有效；不应每次 readiness 主动创建 Cloudflare session；
- 外部 provider 可用性通过最近请求指标和独立低频 synthetic check 观察。

## 16. 测试策略

### 16.1 Elixir 单元测试

- RealtimeClient request path、Bearer header、JSON schema、error mapping、timeout；
- 明确断言日志/error inspection 不含 token/SDP；
- RoomState bounded chat/AI history、限流窗口、publisher 去重、空房终止；
- media state machine 的合法/非法转换；
- stale generation、stale negotiation、session ownership 拒绝；
- cleanup 幂等与 retry queue。

Cloudflare HTTP 使用 Bypass/Mock transport，不在普通测试调用真实 API。

### 16.2 LiveView 测试

- landing validation 与导航；
- connected mount 加入 Presence、terminate 离开；
- 两个 LiveView 的 participant/chat diff；
- `media:join` 正确组合 create + publish，并且 ready 前不 subscribe；
- `media:ready` 后为双方路由 track；
- 一个 session 同时只 push 一个 remote offer；
- answer ID 不匹配被拒绝；
- mute 更新 Presence；
- `@luna` 成功、限流和 provider error UI。

### 16.3 TypeScript 测试

使用 Vitest/JSDOM 测纯状态与 DOM 生命周期；WebRTC API 以窄 fake 实现：

- start 去重、单 PC；
- initial answer 后才发送 ready；
- remote offer 串行；
- generation/operation stale reply 被忽略；
- track-before-mapping 暂存与重放；
- LiveView updated 后本地/远端 stream 重挂；
- ignored media island 被替换/移除时 visualizer 清理；
- leave/destroyed 完整释放；
- ICE wait timeout。

### 16.4 端到端测试

Playwright + 两个浏览器 context，媒体设备使用 Chromium fake audio：

- 两 peer 加入、Presence 与聊天；
- SFU staging app 上发布/订阅并观察 `connectionState=connected`、远端 `track`/audio 数据；
- 第三 peer 并发加入验证 negotiation queue；
- LiveView DOM patch 后 `audio.srcObject` 身份保持；
- mute 改变本地 track enabled 与远端 UI；
- participant leave 后远端 track ended/清理；
- LiveSocket 断网恢复与硬刷新；
- bundle/HTML/network capture 中不存在 Cloudflare credential。

真实 SFU E2E 使用独立 staging App/token，串行或限并发运行，并在 afterEach 强制清理。

## 17. 分阶段迁移

### 阶段 0：契约与测试基线

- 评审本规格并解决阻塞性待决问题；
- 固化 RealtimeClient mock schema；
- 为当前文字/Presence/媒体关键行为建立验收清单；
- 准备 staging Cloudflare Realtime App 和最小权限 token。

### 阶段 1：LiveView 页面、Presence、聊天、AI（无媒体切换）

- 加入 Phoenix LiveView/HTML/assets；
- 实现 HomeLive、RoomLive、Presence、RoomState、AIClient；
- 文字聊天和 AI 由 LiveView 提供；
- 旧 React 仍可作为独立回退环境，但不可与 LiveView 共用生产房间 namespace。

退出条件：页面、Presence、聊天、AI 的单元/LiveView/E2E 通过。

### 阶段 2：RealtimeClient 与 MediaClient

- 把 Hook 移至 `backend/assets/ts`（或项目采用的 assets 路径），注册到 LiveSocket；
- 实施本规格的 generation、ready、negotiation ID、track-before-mapping 修正；
- 实现 Cloudflare session/publish/subscribe/renegotiate/close；
- 用 feature flag 仅在 staging/内部房间启用 Raw SFU。

退出条件：2/3 peer staging E2E、DOM patch、leave/cleanup、credential scan 通过。

### 阶段 3：切流与移除 Membrane

- 将生产入口切到 Phoenix LiveView；
- 观察 SFU errors、negotiation timeout、cleanup backlog；
- 删除 React/Next frontend、RxJS、Membrane JS client；
- 删除 Phoenix PeerChannel、Membrane Room/Engine/TURN/DTLS、依赖和旧 metrics；
- 更新 Docker/release/workflow，使 Phoenix 同时构建静态 assets。

退出条件：一个完整观察窗口内无严重回归，Membrane 运行路径和 credential 泄漏扫描为零。

### 阶段 4：恢复能力与扩展（可选）

- 签名 resume lease；
- 多节点 RoomState/Presence 一致性；
- 持久化聊天/AI（若产品要求）；
- transceiver 复用、批量订阅优化和更精细带宽策略。

## 18. 构建与部署配置

### 18.1 Phoenix assets

- `backend/assets` 管理 LiveView JS、TypeScript Hook 和 CSS；
- 使用 Phoenix 既有 esbuild/tailwind 集成或等价的单一 bundle pipeline；
- `app.js` 注册 `RoomMediaHook` 到 `LiveSocket`；
- production release 前执行 assets build + digest；
- source map 不得内嵌环境变量；CI 对 bundle 做 token/name pattern scan。

### 18.2 Runtime secrets

除 Phoenix 常规 `SECRET_KEY_BASE`/host 外：

```text
CLOUDFLARE_REALTIME_APP_ID
CLOUDFLARE_REALTIME_APP_TOKEN
CF_AIG_TOKEN
CF_AI_GATEWAY_BASEURL
CF_AI_MODEL=workers-ai/@cf/zai-org/glm-4.7-flash
ROOM_MAX_PEERS
CHAT_RATE_LIMIT
AI_ROOM_HOURLY_RATE_LIMIT=30
```

这些值从运行时 secret store 注入，不编译进 assets，不写 `.env` 到镜像。开发环境可完全使用 mock Realtime/AI client；缺少真实 token 时 UI 明确显示媒体 provider 未配置，而不是使用测试 token 回退到生产服务。

### 18.3 网络与发布

- Phoenix 需要出站 HTTPS 到 Realtime API 和 AI Gateway；
- 浏览器需要麦克风权限，并能通过 WebRTC ICE/DTLS/SRTP 连接 Cloudflare；
- 不再开放 Membrane RTP/TURN UDP 端口；在阶段 3 后删除对应 firewall、证书和 env；
- 多实例部署需要 Phoenix PubSub/Presence 集群；RoomState 在未实现分布式所有权前必须 sticky/单 owner，详见待决问题。

## 19. 明确非目标

- 本阶段不支持视频、屏幕共享或多条本地媒体 track。
- 不实现端到端媒体加密（WebRTC 传输加密仍由 DTLS-SRTP 提供）。
- 不实现录制、转码、服务端混音或媒体内容检查。
- 不使用 WebRTC DataChannel 承载聊天；聊天走 LiveView。
- 不在浏览器调用 Cloudflare HTTPS API。
- 不继续兼容 Membrane media event 协议或 Membrane 浏览器客户端。
- 不保证聊天/AI 历史跨部署持久化，除非待决问题选择持久层。
- 不在本阶段实现大型房间带宽管理、active speaker、音量自动订阅或跨房间转播。
- 不把 React 组件嵌入 LiveView；浏览器脚本只保留 MediaClient Hook。

## 20. 待决问题

以下问题需要在实施前由产品/运维确认；括号内是建议默认值：

1. **房间人数上限**：Raw SFU 全互订阅为 O(n²) track routes。（建议首版 12 人硬上限。）
2. **状态持久化**：聊天与 AI 历史是否需跨 BEAM 重启？（建议首版仅内存，UI 不承诺历史。）
3. **多节点所有权**：当前生产是否立即要求多 Phoenix node？若是，RoomState 需 Horde/全局 owner 或外部存储，不能依赖本地 Registry。（建议先单节点完成切流，再设计分布式 owner。）
4. **断线体验**：第一版是否接受 LiveView 控制面断线后手动重新加入音频？（建议接受，透明 resume 放阶段 4。）
5. **AI 失败展示**：只通知请求者还是广播系统消息？（建议只通知请求者，避免 provider 故障刷屏。）
6. **Luna 上下文隐私**：AI prompt 是否包含房间普通消息，还是只包含显式 @luna 对话？（建议仅显式 @luna 用户消息和 Luna reply。）
7. **Cloudflare App token 权限与轮换**：部署平台的 secret 管理和双 token 无损轮换方式需确认。
8. **track close 策略**：是否接受 session 内保留 inactive transceiver 直到 leave？（建议首版 `force: true`，房间时长若很长需压测。）
9. **房间/昵称兼容**：是否需要兼容旧 `/room?id=` URL 和 localStorage rooms 格式？（建议入口做一次重定向兼容，不把旧 React storage 作为权威。）
10. **浏览器基线**：Safari 最低版本及 iOS 后台音频恢复要求需明确；这会影响 autoplay/AudioContext 测试矩阵。

## 21. 实施前评审清单

- [ ] 同意 Phoenix 控制面 / Cloudflare 媒体面 / Hook 浏览器能力三边界。
- [ ] 同意新增 `media:ready`、`generation`、`negotiationId`，而非原样照搬上传 Hook。
- [ ] 确认 RoomState 持久化和多节点策略。
- [ ] 确认首版最大房间人数与断线体验。
- [ ] 确认 Luna 上下文与错误展示隐私策略。
- [ ] 创建隔离的 Cloudflare Realtime staging App/token。
- [ ] 接受阶段 3 完全删除 Membrane 浏览器和服务端 RTC 路径。
- [ ] 以 2/3 peer 真 SFU E2E、DOM patch 媒体保持、凭据扫描和 cleanup 指标作为切流门槛。

## 22. 参考资料

- 上传契约：`frontend/src/hooks/RoomMediaHook.md`
- 上传实现：`frontend/src/hooks/RoomMediaHook.ts`
- Cloudflare Realtime Connection API：<https://developers.cloudflare.com/realtime/sfu/https-api/>
- Cloudflare Realtime OpenAPI：<https://developers.cloudflare.com/realtime/static/realtime-api-2024-05-21.yaml>
- Cloudflare Sessions and Tracks：<https://developers.cloudflare.com/realtime/sfu/sessions-tracks/>
- Cloudflare Realtime SFU/TURN Pricing：<https://developers.cloudflare.com/realtime/sfu/pricing/>
- Cloudflare Realtime TURN FAQ：<https://developers.cloudflare.com/realtime/turn/faq/>
