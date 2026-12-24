# WebSocket 连接

IPC 和 WebSocket 是连接方式；ACP v2 是聊天协议；飞书、QQ 等是接入渠道。
桌面端用一条连接同时收发管理 RPC 和 ACP v2 聊天消息。

## 设备配对

在「设备与连接」开启「局域网直连」或在「跨网络连接」中开启任意一个渠道，点「＋ 添加设备」生成邀请。
主机可以复制邀请链接或保存二维码图片。另一台设备粘贴链接或从本地选择图片，等主机确认后即可连接。
邀请有效期为 15 分钟，每份只接受一次请求。已配对设备凭证 30 天未连接自动闲置过期（活跃时自动续期），也可在「管理设备」随时撤销授权并立即断开。

```yaml
websocket:
  enabled: true
  port: 7878
  lan: true
  public:
    enabled: false
    channels: [builtin-iroh, builtin-easytier, builtin-opentunnel]
```

旧配置中的 `mode: local` 和 `mode: lan` 分别对应 `lan: false` 和 `lan: true`。
跨网络连接默认关闭。开启后，daemon 按需启动一个独立的 dwo-connect 进程，三种渠道可同时工作。手机或其他电脑通过相同的二维码或链接配对，沿用设备管理中的审批与撤销。无需登录、自建服务器、SSH 或安装 VPN。跨网建立连接仍依赖可用的第三方基础设施。

| 渠道 | 配置 ID | 传输 |
| --- | --- | --- |
| Iroh | builtin-iroh | 使用 n0 地址查询和 QUIC，尽可能直连，必要时通过加密中继连接 |
| EasyTier | builtin-easytier | 使用社区共享节点辅助连接，使用进程内 TCP 和设备独立凭据，无需系统 TUN |
| OpenTunnel | builtin-opentunnel | 首次开启时申请域名和证书，使用内置 SDK 维护反向隧道，客户端直接使用 WSS |

所有邀请统一使用 dwo://pair/v2，局域网、Iroh 和 EasyTier 还会携带主机证书指纹。旧版邀请不再接受，已授权设备无需重新配对。配对客户端优先尝试局域网，错开启动其他候选连接，仅在一个通道发送配对申请。主机未打开局域网监听时也可以使用以上三种渠道。具体实现和构建说明见 [dwo-connect](../connect/README.md)。

公网访问使用独立的 `127.0.0.1:<随机端口>` 回环监听入口（与 `0.0.0.0:7878` 局域网完全隔离），只接受配对请求和已授权设备。在设置中打开「跨网络连接」即可选择渠道。`tunnel.list` 返回内置渠道、已选 ID 和运行状态，`tunnel.set` 接受 `{"enabled":true,"channels":["builtin-iroh"]}`，只允许本机调用。关闭全部渠道后，连接组件随即退出。
局域网配对使用 `wss`，客户端使用邀请中的证书指纹验证主机。连接和重连时优先尝试局域网，已连接的客户端会同步主机新增的地址。若客户端离线期间主机增加了公网地址，客户端可先通过原地址连接一次来取得更新。
本机证书和设备凭据保存在 Profile 的 `secrets/` 下。

## 开启服务

```yaml
websocket:
  enabled: true
  port: 7878
  mode: local
```

mode: local 监听 127.0.0.1，只允许本机连接。
mode: lan 监听 0.0.0.0，不需要配置证书。其他设备通过 ws://后端局域网IP:端口 连接。
LAN 模式供可信的家庭或办公网络使用，防火墙需放行该 TCP 端口；ws:// 不加密 Token 或消息。
桌面端切换为 LAN 时会弹出说明，等待 5 秒后才能确认。已选 LAN、关闭服务后再次开启时也需要确认。
切换模式、端口、开关和重置 Token 会热更新 listener，并断开旧连接。

```text
dwo websocket enable|disable|status
```

Token 使用本机绑定密钥的 AES-256-GCM 信封加密，保存在 `secrets/websocket.secret`，不写入 profile
或配置快照。运行代码不读取旧的 `runtime/websocket/secret.yaml` 或 `.dpapi` 文件。
一枚 Token 授权该后端的管理与聊天。重置后旧 Token 立即失效。
桌面端设置的 Token 旁有循环箭头按钮，确认后生成新 Token，所有 WebSocket 连接都会断开，包括发起重置的 WebSocket 客户端。
本机直接连接使用 IPC，不受重置影响，可以复制新 Token。其他设备需要更新保存的连接凭据，旧 Token 不会自动替换。
旧的 bind/url 与双 Token 格式不再读取，部署时需同步更新配置和凭据。

## 连接与消息

本机：ws://127.0.0.1:7878
局域网示例：ws://192.168.1.22:7878
公网加密代理示例：wss://agent.example.com（默认 443 端口，也可以指定其他端口）
不要把监听地址 0.0.0.0 当作客户端连接地址。

客户端只使用 Authorization: Bearer <token>。URL 不允许 query 参数，包括 ?token=。
当前入口供可设置 Authorization 握手头的原生客户端使用，浏览器 WebSocket API 不支持这种握手头。
每个 WebSocket text frame 是一个完整 JSON 对象；不接受 binary frame。
管理请求维持原有 JSON-RPC 格式：

```json
{"route":"dwo","jsonrpc":"2.0","id":"status","method":"daemon.get","params":{}}
```

聊天消息内部遵守标准 ACP v2，外层只标记消息归属，隔离请求 ID：

```json
{"route":"acp","message":{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":2,"info":{"name":"client","version":"1"},"capabilities":{}}}}
```

管理与聊天共用连接，处理任务并行执行。断开连接只释放连接资源，不取消已接受的任务。
本机 IPC 使用同样的消息分发，靠系统权限限制访问，不需要 Token。

## 外部 ACP 客户端

需要标准 stdin/stdout 的外部客户端使用 dwo acp --protocol v2。
该桥接只给消息添加/移除外层路由，ACP 实现运行在 daemon 内。
对外的 stdin/stdout 只出现标准 ACP 消息。

## 远程部署

可信局域网直连的后端配置：

```yaml
websocket:
  enabled: true
  mode: lan
  port: 7878
```

前端添加远程连接，保存 `ws://后端局域网IP:7878` 和后端 Token。不要把该明文端口直接暴露到公网。

公网访问时，后端选择 `mode: local`，同机的代理软件提供 TLS 加密转发：

```text
远程前端 wss://agent.example.com
    → 后端电脑上的加密代理
    → ws://127.0.0.1:7878
    → dwoagent
```

证书由代理软件管理，后端没有证书配置项。代理需要支持 WebSocket upgrade，并转发 Authorization 头。
前端保存代理的 wss:// 地址和后端 Token，证书需要与该地址匹配并受客户端信任。
使用 SSH 隧道时，前端也可连接自己电脑上的 ws://127.0.0.1:<本地转发端口>，由 SSH 加密电脑之间的流量。

每个 listener 最多接受 64 个连接；超出的 TCP 连接直接关闭，不排队创建任务。
WebSocket 握手最多 10 秒，消息和帧大小都在解码层受 16 MiB 上限约束。
关闭服务或重置 Token 会取消已有连接及正在握手的连接。

这是同一个后端的完整访问凭据，不提供用户之间的数据隔离。
Token 没有自动过期；泄露时需要在桌面端重置 Token。不要把管理 Token 分发给不可信客户端。

## 已配对设备的远程终端

独立终端使用电脑当前系统账户。命令可直接读写文件，工作目录不构成隔离边界，也不经过会话里的模型权限策略。仅给本人信任的设备授权。

仅已配对的 WebSocket 连接可调用下列终端接口。桌面本机 IPC 负责管理设备授权，不能创建独立终端。Agent 进程和旧式远程管理 Token 也不能调用这些接口。

远程访问要求通过配对凭据认证，每台设备默认关闭。电脑本机从 `device.list` 读取 `allowTerminal`，通过 `device.terminal.set` 传入 `{id, allow}` 修改。取消授权会断开这台设备的连接并回收它的终端，设备可以重新连接使用会话。撤销配对则使设备凭据失效。客户端应先检查 `dwo.capabilities`，并单独处理 `permission_denied`。

| 方法 | 参数 | 行为 |
| --- | --- | --- |
| `terminal.open` | `sessionId` | 从已存在会话取得工作目录，返回 `terminalId` 和 `cwd`，单连接最多 4 个终端 |
| `terminal.write` | `terminalId`, `input` | 发送原始按键，每次最多 16 KiB，回车和中断由调用方传入 |
| `terminal.read` | `terminalId` | 增量读取 `output` 和 `exited`，单次等待最多 480 ms，同一终端仅允许一个读取请求 |
| `terminal.close` | `terminalId` | 释放该终端并返回 `closed` |

句柄仅在创建它的 WebSocket 连接内有效。连接断开后需重新打开。输入输出不进入通用请求缓存或会话事件流。打开 Agent 运行记录仅查看已有输出，不使用这些方法。
