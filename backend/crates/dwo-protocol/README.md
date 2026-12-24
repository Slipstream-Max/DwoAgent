# dwo-protocol API

`dwo-protocol` 是 DwoAgent 本地 IPC、远程 WebSocket、CLI、Edge ACP 和 Flutter binding 共享的
统一 DWO Native Protocol（纯 JSON-RPC 2.0）线协议 crate。它只定义传输无关的 envelope、错误、
调用方权限作用域（`CallerScope`）、能力发现、方法注册表和少量共享 DTO，不负责打开 socket，也不执行 Host 业务。

ACP v1 / v2 仅作为边缘翻译层存在于 `dwo-acp`（`dwo acp` stdio 入口），不再封装在 daemon 线协议内。

## 依赖

```toml
[dependencies]
dwo-protocol = { path = "../dwo-protocol" }
```

## Envelope

每个请求声明纯 JSON-RPC 2.0 版本、字符串 request id、方法和参数（无 `route` 字段）：

```json
{"jsonrpc":"2.0","id":"req-42","method":"config.get","params":{}}
```

成功与失败响应互斥：

```json
{"jsonrpc":"2.0","id":"req-42","result":{"defaultModel":"gpt-5"}}
{"jsonrpc":"2.0","id":"req-42","error":{"code":"invalid_params","message":"model name is required"}}
```

事件没有 request id：

```json
{"jsonrpc":"2.0","method":"config.changed","params":{"seq":18,"params":{}}}
{"jsonrpc":"2.0","method":"session.event","params":{"sessionId":"session-1","seq":12,"payload":{"kind":"assistant_delta","delta":"hi"}}}
```

Rust 客户端通常使用构造器生成 request id：

```rust
use dwo_protocol::RpcRequest;
use serde_json::json;

let request = RpcRequest::new("config.get", json!({}));
assert_eq!(request.jsonrpc, "2.0");
```

`RpcRequest::new` 使用 UUID 生成 id。需要在超时重试时保持幂等的客户端，应自行保存并复用
第一次请求的 id，而不是重新调用构造器。

## 公开类型

| 类型 | 用途 |
| --- | --- |
| `CallerScope` | `LocalHuman` / `Agent(String)` / `RemotePaired` / `RemoteLegacy` 权限边界 |
| `RpcRequest` | 纯 JSON-RPC 2.0 请求 envelope，`new()` 自动填充版本和 UUID |
| `RpcResponse` | 互斥的 `result` / `error` 响应，使用 `success()`、`failure()` 构造 |
| `RpcError` / `TypedRpcError` | 结构化错误及可选 `data` 载荷 |
| `RpcEvent` | 无 id 的服务端事件 envelope |
| `ManagementCapabilities` | `dwo.capabilities` 的序列化结果 |
| `MethodSpec` | 方法名、操作类型、副作用、权限标记和关联事件 |
| `MethodOperation` | `Query`、`Command`、`Subscription` |
| `SessionRecord` / `SessionSnapshot` | 客户端只读的精简 Session 投影 |
| `SessionOptions` | Session 当前配置和模型选项 |
| `PromptDirectiveOptions` | 当前 Session 可用的 Skill directive |

## 方法注册与能力发现

注册表是所有 transport 的路由和副作用真相来源：

```rust
use dwo_protocol::{capabilities, is_side_effect_method, method_allowed, method_spec};

assert!(method_allowed("model.list.available"));
assert!(method_allowed("session.prompt"));
assert!(is_side_effect_method("config.set"));

let spec = method_spec("channel.get").unwrap();
assert_eq!(spec.name, "channel.get");
let advertised = capabilities();
assert_eq!(advertised.protocol_version, 4);
```

客户端启动时应调用 `dwo.capabilities`，不要把本地 crate 版本中的方法列表当作远程 Host 一定具备的能力。

注册表将方法分成：

- `Query`：只读，不进入 Host request cache；
- `Command`：有副作用，transport 应携带稳定 request id；
- `Subscription`：建立事件流，由 transport 管理连接生命周期。

`dwo-protocol` 只负责分类。实际去重由 `Host::handle_request(client_id, request_id, ...)`
执行，key 是 client id 与 request id 的组合。

## 错误码

`RpcError` 当前提供以下稳定类别：

| code | 客户端含义 |
| --- | --- |
| `invalid_request` | envelope 或版本不合法 |
| `invalid_params` | 字段缺失、类型错误或业务输入非法 |
| `method_not_found` | 当前 Host 不支持该方法 |
| `not_found` | Session、Job、Provider 等资源不存在 |
| `conflict` | request id 被复用于不同请求等状态冲突 |
| `permission_denied` | 当前调用方无权执行 |
| `auth_required` | 需要登录或 OAuth 授权 |
| `unavailable` | 下游服务或连接当前不可用 |
| `timeout` | 操作超时 |
| `internal_error` | 未归入可操作类别的服务端错误 |
| `confirmation_required` | 编辑/回退需用户二次确认（附 `data.removedTurns`） |
| `CREDENTIALS_MISSING` | 通道凭证缺失 |
