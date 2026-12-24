# Profile 配置

Profile 是 daemon 的运行配置，新建时默认位于 `~/.dwoagent/profile/profile.yaml`。它决定默认权限、模型、
日志、资源目录、消息 Channel 和 WebSocket listener。Schedule 不在 Profile 中，按 Project
或 global scope 保存；Session、Project 和 Schedule 数据存在 `database/dwo.sqlite3` 中。

## 完整模板

~~~yaml
policyMode: confirm
logging:
  level: info
  retentionDays: 14
externalSkillsDirs: []
externalRuleFiles: []
model:
  default:
    model: deepseek/deepseek-flash
    reasoning: max
  titleGenerationEnabled: true
  subagent:
    model: deepseek/deepseek-flash
    reasoning: max
  providers:
    deepseek:
      apiKeyEnv: DEEPSEEK_API_KEY
      models:
        DeepSeek V4 Pro:
          modelId: deepseek-v4-pro
          profile: deepseek/deepseek-v4-pro
        DeepSeek V4.1 Flash:
          modelId: deepseek-flash
          profile: deepseek/deepseek-flash
context:
  compactionTriggerRatio: 0.7
  backgroundCompaction: false
  backgroundCompactionLeadTokens: 20000
channels:
  discord:
    enabled: false
    replayTurns: 5
    outputMode: last
    streaming: false
    discordProxy: null
  feishu:
    enabled: false
    replayTurns: 5
    outputMode: last
    streaming: false
  qq:
    enabled: false
    replayTurns: 5
    outputMode: last
    streaming: false
  telegram:
    enabled: false
    replayTurns: 5
    outputMode: last
    streaming: false
    tgProxy: null
  wecom:
    enabled: false
    replayTurns: 5
    outputMode: last
    streaming: false
  weixin:
    enabled: false
    replayTurns: 5
    outputMode: last
websocket:
  enabled: false
  port: 7878
  mode: local
~~~

Profile 使用 camelCase 字段名并拒绝未知字段。未配置的模型覆盖、空请求选项不会写成一长串 null。WebSocket 只支持 `enabled`、`port` 和 `mode`，旧的 `bind` / `url` 字段会被拒绝。daemon 修改配置时先校验完整文件；校验失败会
继续使用旧配置。

## 顶层字段

| 字段 | 必填 | 默认值 | 作用 |
| --- | --- | --- | --- |
| policyMode | 是 | 无 | 新 Session 的权限：full_access 或 confirm |
| logging | 否 | info / 14 天 | JSONL 日志配置 |
| externalSkillsDirs | 否 | [] | 额外 Skill 目录；相对路径相对 Profile 根目录 |
| externalRuleFiles | 否 | [] | 额外规则文件；相对路径相对 Profile 根目录 |
| model | 否 | 自动选择 | 默认模型和 Provider |
| context | 否 | ratio 0.8 / 后台关 | 自动压缩比例与后台预压缩设置 |
| channels | 否 | {} | 消息平台配置 |
| websocket | 否 | disabled / 127.0.0.1:7878 | 远程 ACP 和 Management RPC |

policyMode 只影响新 Session。已有 Session 的权限可独立修改。权限如何控制工具见
[Agent 工具](tools.md)。

## logging

~~~yaml
logging:
  level: info
  retentionDays: 14
~~~

| 字段 | 默认值 | 约束 |
| --- | --- | --- |
| level | info | error、warn、info、debug 或 trace |
| retentionDays | 14 | 1..=365 |

日志写入 Profile 根目录的 logs/ 并按日轮转。日志记录控制流、ID、耗时和错误，不记录 prompt、
模型回答、tool 参数、授权头或 Channel 正文。DWO_LOG 可临时覆盖级别，例如：

    DWO_LOG=dwo_agent_service=debug,dwo_host=trace

## model

Model 段负责“连接哪个 Provider，并选择哪个部署模型”。怎样新增 Model List、声明模型能力和
支持范围，见 [模型与 Provider](models.md)。

### default

~~~yaml
model:
  default:
    model: deepseek/deepseek-v4-pro
    reasoning: high
  titleGenerationEnabled: true
  title:
    model: deepseek/deepseek-flash
  summary:
    model: deepseek/deepseek-flash
~~~

| 字段 | 必填 | 默认值 | 作用 |
| --- | --- | --- | --- |
| default.model | 否 | 自动选择 | provider/modelId，必须存在于解析后的模型列表 |
| default.reasoning | 否 | 模型默认值 | off、auto、low、medium、high、xhigh 或 max，以模型声明为准 |
| titleGenerationEnabled | 否 | true | 是否使用模型自动生成会话标题；关闭时截取首句前 10 字 |
| title | 否 | 无 | 标题生成专用模型（`model` + 可选 `reasoning`）；省略时跟随当前会话模型 |
| summary | 否 | 无 | 上下文压缩摘要专用模型；省略时跟随当前会话模型 |

启动或重新加载配置时，如果默认模型为空，DwoAgent 按配置顺序从已启用的供应商中选择第一个模型。
它跳过空列表，并优先选择无需密钥或已有密钥配置的供应商。没有可选模型时，桌面端会引导你先添加模型。
新话题默认使用这一选择，手动切换仅影响当前话题。

## context

~~~yaml
context:
  compactionTriggerRatio: 0.8
  backgroundCompaction: false
  backgroundCompactionLeadTokens: 20000
~~~

| 字段 | 必填 | 默认值 | 作用 |
| --- | --- | --- | --- |
| compactionTriggerRatio | 否 | 0.8 | 自动压缩比例，范围 (0, 1] |
| backgroundCompaction | 否 | false | 开启后台压缩：提前 `backgroundCompactionLeadTokens` 开始摘要 |
| backgroundCompactionLeadTokens | 否 | 20000 | 后台压缩提前量（token），范围 1–1000000 |

旧配置文件中写在 `model` 段下的这三个字段在读取时会自动迁移到顶层 `context` 段，并在下次写回时清理旧字段。

压缩阈值为：

    (contextWindowTokens - maxOutputTokens) * compactionTriggerRatio

单个部署模型可以覆盖 compactionTriggerRatio。

打开 `backgroundCompaction` 后，模型在压缩阈值前 `backgroundCompactionLeadTokens`
个 token 就开始在后台摘要：摘要完成的当下把结果换进上下文并继续当前回合，期间
新产生的消息原样接在摘要后面；到压缩阈值还没跑完就等它，不取消重来。后台任务
失败或结果已失效（历史被改写、Provider 变了）时丢弃，退回原来的同步压缩，60 秒
内不再重试。`contextWindowTokens` 小于 64000 的模型不启用后台压缩。

### subagent

`model.subagent` 可选：配置后，新建子会话（含 Fork）没显式指定时默认用它，
方便「强模型规划、便宜模型执行」。

~~~yaml
model:
  default:
    model: deepseek/deepseek-v4-pro
    reasoning: high
  subagent:
    model: deepseek/deepseek-flash
    reasoning: low
~~~

| 字段 | 必填 | 默认值 | 作用 |
| --- | --- | --- | --- |
| subagent.model | 否 | 无 | provider/modelId，必须存在于解析后的模型列表 |
| subagent.reasoning | 否 | 模型默认值 | 同 default.reasoning，以该模型声明为准 |

省略 `subagent` 时行为不变：新子会话继承父会话的模型和 reasoning。

### providers

每个供应商的覆盖单独保存在 `config/providers/<provider-id>.yaml`，与 `config/models/`
同在 `config/` 目录下；`profile.yaml` 只留偏好。文件里只写跟内置预设不一样的部分，预设更新后自动继承。

官方 Family 可以只写凭据：

~~~yaml
providers:
  deepseek:
    apiKeyEnv: DEEPSEEK_API_KEY
~~~

自定义网关需要 baseUrl 和非空 models：

~~~yaml
providers:
  gateway:
    baseUrl: https://gateway.example.com/v1
    apiKeyEnv: GATEWAY_API_KEY
    headers:
      X-Client: dwo
    request:
      requestTimeoutMs: 300000
      streamIdleTimeoutMs: 300000
    extraBody: {}
    models:
      DeepSeek V4:
        modelId: ds-v4
        profile: deepseek/deepseek-v4-pro
~~~

| Provider 字段 | 默认/限制 | 作用 |
| --- | --- | --- |
| baseUrl | 官方 Family 可省略；自定义必填 | API root，实际请求 baseUrl/responses |
| apiKeyEnv | 可选 | API key 所在的环境变量 |
| apiKeyRef | 可选 | 指向 `secrets/providers/<provider-id>.secret` 的 provider id |
| apiKey | 仅兼容旧配置 | 启动时自动加密迁移；新配置不要使用 |
| headers | {} | 额外 HTTP Header |
| request.requestTimeoutMs | 300000，必须 >0 | 单次请求总超时 |
| request.streamIdleTimeoutMs | 300000，必须 >0 | 流式响应空闲超时 |
| extraBody | {} | Provider 级额外 JSON Body |
| models | 官方 Family 可省略；自定义必填且非空 | 部署模型映射 |

`apiKeyEnv`、`apiKeyRef`、`apiKey` 三者只能出现一个。`dwo provider set-key`
会把 key 写入 `secrets/providers/<provider-id>.secret`（使用本机身份派生密钥的 AES-256-GCM 信封加密，配置位于 `config/providers/<provider-id>.yaml`），`profile.yaml` 只保留引用。
`apiKeyRef: <provider-id>`。

models 的外层 Key 是显示名称；modelId 是请求参数和稳定身份；profile 是
family/catalogModelId，用于复用 Model List 中的上下文窗口、Reasoning、能力和 Hosted Tool。
部署模型还可覆盖 contextWindowTokens、maxOutputTokens、defaultReasoningEffort、
reasoningEfforts、reasoningSummary、capabilities、hostedTools、temperature、topP、
compactionTriggerRatio、promptCacheKey 和 extraBody。完整字段见
[模型与 Provider](models.md)。模型 profile 的 `promptCacheKey` 可被部署模型覆盖。

## channels

Profile 在这里列出所有字段；平台绑定、收发行为和故障排查见
[Channel 配置与行为](channels.md)。

| Channel | 字段 | 必填/默认 | 作用 |
| --- | --- | --- | --- |
| 全部 | replayTurns | 可选，默认 5（0..=10） | /use 后回放的完成 Turn 数 |
| 全部 | outputMode | 可选，默认 last | last 只发最终回答；immediate 每段回答就发；微信按 last 处理 |
| Telegram | tgProxy | 默认 null | http:// 或 https:// 代理 |
| Discord | discordProxy | 默认 null | 直连；配置代理后 REST、Gateway 和重连均走该代理，与 Telegram 独立 |
| 除普通微信外 | streaming | 默认 false | 回复是否分帧展示，与 outputMode 独立。last 在确认最终回答后才展示 |
| Discord、企业微信 | 无凭据字段 | - | Bot 凭据、独立启停状态与已绑定的私聊身份保存在 `secrets/channels/<channel>/<UUID>.secret` |
| Telegram | 无凭据字段 | - | 每个 Bot 的 token、启停状态、绑定信息与运行状态保存在 `secrets/channels/telegram/<UUID>.secret` |
| 飞书 | 无凭据字段 | - | 每个应用的 App ID、Secret、启停状态、绑定信息与运行状态保存在 `secrets/channels/feishu/<UUID>.secret` |
| 微信 | 无凭据字段 | - | 每次独立登录的 token、启停状态、绑定信息与运行状态保存在 `secrets/channels/weixin/<UUID>.secret` |
| QQ | 无凭据字段 | - | 每个 Bot 的凭据、启停状态、绑定信息与运行状态保存在 `secrets/channels/qq/<UUID>.secret` |

UUID 为随机生成的 v4，与真实用户、机器人 ID 或它们的哈希无关。账号凭据、独立启停开关与运行状态
使用基于本机唯一标识（Windows `MachineGuid` / Linux `/etc/machine-id`）派生的 AES-256-GCM 密钥加密，防止跨机复制直接解密。旧单账号文件及已退役的 `.dpapi` 格式不再由 daemon 直接读取（旧 `.dpapi` 文件可通过迁移脚本转换或重新绑定）。每个账号有独立当前会话与独立启停开关（只要渠道下有任意账号启用即激活），
多个账号也可以选择同一会话；回放轮数、输出模式、流式与代理等配置由整个渠道共享。

## websocket

~~~yaml
websocket:
  enabled: false
  port: 7878
  mode: local
~~~

| 字段 | 默认值 | 约束与作用 |
| --- | --- | --- |
| enabled | false | 是否启动 listener |
| port | 7878 | 端口为 1..65535 |
| mode | local | local 仅本机；lan 允许局域网连接 |

管理和聊天共用一枚 Token，使用同样的本机 AES-256-GCM 信封加密保存于 `secrets/websocket.secret`。连接地址、Token 轮换
和 TLS 部署见 [WebSocket 连接](websocket.md)。

## resources

Profile 只声明两类外部资源路径：externalSkillsDirs 和 externalRuleFiles。System.md、AGENTS.md、
Skill 目录与加载优先级统一见
[Prompt 与 Skill](resources.md)。

## Profile 根目录

~~~text
<profile>/
|- profile.yaml
|- config/
|  |- providers/
|  |  `- <provider-id>.yaml
|  |- models/
|  |  |- model-catalog.yaml
|  |  `- model-extra.yaml
|  `- onboarding.json
|- resource/
|  |- prompts/
|  |  |- System.md
|  |  `- AGENTS.md
|  `- skills/
|     |- <skill>/SKILL.md
|     `- .disabled/<skill>/
|- database/
|  `- dwo.sqlite3
|- secrets/
|  |- websocket.secret
|  |- devices.secret
|  |- providers/
|  |  `- <provider-id>.secret
|  |- tunnels/
|  |  `- connect.secret
|  `- channels/
|     |- pending/<channel>.secret
|     `- <channel>/<uuid>.secret
|- runtime/
|  |- workspaces/<session-id>/
|  |- attachments/
|  |  |- desktop/
|  |  `- <channel>/
|  |- power-policy.json
|  `- projects.legacy/
`- logs/
~~~

Profile 目录不创建 `bin/`；应用程序和 launcher 位于桌面应用的安装目录。

Project 文件与 Session header 的字段见 [Project 文件与行为](projects.md) 和
[Session 与子 Agent](session.md)。上下文压缩会更新 SQLite 中的有效模型上下文，完整
transcript events 仍单独保留。旧 JSON/JSONL 会话只通过独立迁移工具导入。

## 运行期保护与单实例

Windows daemon 运行期间用共享模式句柄保护 runtime 中由应用管理的普通 JSON/YAML 状态文件：
外部程序可以读，但写入、删除和改名会被拒绝（"file in use"，os error 32）。SQLite session
目录使用 SQLite 自身的数据库、WAL 与共享内存锁，不叠加普通文件的禁止写入句柄，避免阻止
数据库重新打开或 checkpoint。维护和迁移 session 数据前应先停止 daemon（`dwo daemon stop`）。
内核锁随进程退出释放，崩溃后无需手动清理锁。

可以随时修改的路径：

| 路径 | 说明 |
| --- | --- |
| profile.yaml、config/**、resource/** | Profile、Provider、Model Catalog/Extra、Prompt 与 Skill |
| `<project.pwd>/AGENTS.md`、Session cwd 下的 `AGENTS.md` | Project 与工作目录规则文件，保持运行期可编辑 |
| runtime/workspaces/**、runtime/projects/<id>/workspace/** | Session 与 Project 的工作目录 |
| runtime/*.log、*.tmp | 部署脚本日志与崩溃残留的临时文件 |

secrets/** 与 legacy project/schedule 文件沿用普通文件保护。daemon 自己写入这些文件时
临时释放对应句柄，写完重新保护；`database/dwo.sqlite3` 由 SQLite 连接管理，不参与普通文件
保护扫描。legacy `runtime/projects` 在首次导入后移到
`*.legacy`，不会再次被导入。

平台差异：只有 Windows 提供内核级强制（共享模式句柄）。Linux 和 macOS 没有等价机制（`flock` 只是
咨询锁，rename 可以覆盖只读文件），保护在那些平台是显式空操作；daemon 在那里本来也不会因为文件被
外部打开而失败。

### 单实例

本地 IPC 端点按 **操作系统用户** 隔离：Windows 是
`\\.\pipe\dwoagent-<token user SID 的 FNV-1a 64>`，Linux 是
`$XDG_RUNTIME_DIR/dwoagent/dwoagent.sock`（不可用时回退 `/tmp/dwoagent-<uid>`），macOS 在用户
临时目录下的 `dwoagent/dwoagent.sock`。daemon 因此仍按用户单实例：

- 启动时在 `<runtime dir>/dwoagent.lock` 上取内核锁（Windows：
  `%LOCALAPPDATA%\DwoAgent\run\dwoagent.lock`）；已有 daemon 时新进程直接报错退出，不读写任何状态。
- 锁随进程退出、崩溃或被杀自动释放，没有需要手动清理的陈旧锁。
- `dwo daemon start` 会先探测：已有 daemon 时提示 already running；旧进程不响应 IPC 时提示用
  `dwo daemon stop` 或结束该进程。
- `dwo daemon stop` 会等到锁释放（进程退出）后再返回。
- 升级前的 daemon 仍占着旧的共享端点，新客户端不会回连；新 daemon 会提示先用旧版本停止或
  结束旧进程，细节见 [本地 IPC](ipc.md)。

## 热加载与校验

daemon 监视 Profile、Prompt、Skill、Model List 和规则文件。可热加载的配置会在完整校验
通过后应用；Channel 和 WebSocket 可能重启相应连接。修改后运行：

~~~text
dwo config-show
dwo daemon status
~~~

失败时旧配置继续运行，具体错误见 logs/。
