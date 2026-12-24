# Channel 配置与行为

Channel 是消息平台适配器：它把微信、Telegram、飞书、QQ Bot、Discord 和企业微信的私聊接到 daemon。
所有 channel 共享同一批 Session、模型、工具和权限；它们只是不同的消息入口。

每个渠道可以添加多个独立账号。Telegram 的每个账号使用一个独立 Bot，飞书使用一个
独立应用机器人，QQ 使用扫码接入的独立 Bot，微信使用各自的扫码登录。这里不共用
同一机器人绑定多个用户；重复接入已经绑定的 Bot 会被拒绝。

桌面端点击渠道卡片后展示账号列表，可以「添加账号」、对单个账号独立启停、开启跨会话通知，也可以对某一行「解绑」。渠道卡片本身不再提供总开关，只要该渠道下有任意一个账号处于启用态，该渠道即自动激活。
每行只读显示该账号的当前会话，没有会话选择器。添加、启停或解绑一个账号不停止其他账号。
账号名称后面的铅笔可编辑备注；也可以在对应平台的私聊中发送 `/name 我的微信`，
直接给当前账号命名，桌面列表自动更新。不确定两个账号分别是谁时，建议从各自的聊天中命名。
备注最多 64 个字符，桌面编辑时留空可恢复显示原始账号 ID；改备注不重连，也不改变当前会话。

远程 IDE 或管理面板走独立的 [WebSocket transport](websocket.md)，不属于 Channel。

## 配置字段

Channel 字段在 [Profile 配置](profile.md) 的 channels 段出现。最小示例：

桌面端始终列出六个渠道；`dwo channel list` 列出所有已绑定账号（可按 `--channel`、`--enabled` / `--disabled` 过滤），查看单个渠道或账号详情可用 `dwo channel status <account_id | channel>`。没写进 `channels` 段的渠道按默认值展示，改设置时会按需把默认配置写回 profile——不需要先手写段。

~~~yaml
channels:
  weixin:
    replayTurns: 5
    outputMode: last
  telegram:
    replayTurns: 5
    outputMode: last
    streaming: false
    tgProxy: null
  feishu:
    replayTurns: 5
    outputMode: last
    streaming: false
  qq:
    replayTurns: 5
    outputMode: last
    streaming: false
  discord:
    replayTurns: 5
    outputMode: last
    streaming: false
    discordProxy: null
  wecom:
    replayTurns: 5
    outputMode: last
    streaming: false
~~~

| 字段 | 作用 |
| --- | --- |
| replayTurns | /use 切换 Session 时回放最近多少个完成 turn，范围 0..=10 |
| outputMode | `last` 只发最终回答；`immediate` 发送每一步的回答。微信固定按 `last` 处理 |
| streaming | 除个人微信外都可用，默认 `false`。只控制如何显示，不改变输出模式 |
| tgProxy | Telegram 使用的 HTTP/HTTPS 代理 |
| discordProxy | Discord 独立的 HTTP/HTTPS 代理，同时用于 REST 和 Gateway（包括重连）；为 `null` 时直连 |

每个账号的凭据、独立启停状态（`enabled`）、跨会话通知开关（`notify`）、平台身份、备注和运行状态合并写入
`secrets/channels/<channel>/<随机 UUID v4>.secret`，使用基于本机标识派生的 AES-256-GCM
密钥加密。文件名直接使用随机 UUID，与真实用户 ID、Bot ID 和凭据无关，
也不是这些标识的哈希。绑定向导的临时凭据保存在 `secrets/channels/pending/<channel>.secret`。
旧的单账号文件及退役 `.dpapi` 文件不再由 daemon 直接读取，需要重新绑定或迁移。

设置保存只等待本地校验与原子写盘，不等待平台网络连接或长轮询退出。Host 复用
同一组 manager / gateway；每个账号有独立的生命周期任务和独立启停开关，只调整受影响的账号或渠道，其他账号、渠道连接、绑定向导和模型客户端继续复用。正在初始化的网络
请求可被新配置取消；旧连接清理完成后才启动最新配置，避免并存连接和资源残留。

渠道汇总中的 `enabled` 为派生状态（只要该渠道存在至少一个启用账号即为 `true`）；`connected` 表示至少有一个账号已绑定。`accounts` 列出
各账号的随机 `id`、独立 `enabled` / `notify` 开关、平台 `user_id`、可选的 `display_name` 和独立的 `selected_session_id`。网络建立失败会
写入日志，设置保存成功本身不代表平台网络已接通。桌面端从 `channel.get` 中直接更新
该渠道的状态与配置，不再触发全局设置、供应商或模型目录刷新。

绑定成功会默认启用该账号，无需重启 daemon。检查已绑定账号与渠道状态：

~~~text
dwo channel list
dwo channel status <account_id | channel>
~~~

## 绑定平台

### 微信

1. 在渠道详情点击「添加账号」，或运行 dwo channel bind --channel weixin。
2. 按终端提示开始绑定。
3. 用微信扫描终端二维码并按手机提示确认。
4. 用 dwo channel list 确认绑定。添加另一个微信账号时再次扫码，已有账号继续运行。

解绑使用 `dwo channel unbind <账号 ID 或唯一短前缀>`，单账号启停使用 `dwo channel enable|disable <账号 ID>`。

### Telegram

Telegram 使用 Bot API long polling，不需要 webhook 或公网地址。

1. 在 BotFather 创建 bot，取得 token。
2. 在 Telegram「添加账号」向导粘贴并保存 token。
3. 需要代理时设置 tgProxy。
4. 运行 dwo channel bind --channel telegram。
5. 在 bot 私聊中发送终端显示的一次性 /bind <code>。
6. 用 dwo channel list 确认绑定。添加下一个账号时创建新的 Bot，再完成同一向导。

每个 Bot 的 token、标识、user/chat 和当前会话独立加密保存。
photo、document、video 会下载到
runtime/attachments/telegram/<date>/<session-id>/，再作为 resource link 交给模型。

### 飞书

飞书使用开放平台（open.feishu.cn）WebSocket 长连接，不需要 webhook。

1. 创建企业自建应用并启用机器人。
2. 选择长连接事件订阅，订阅 im.message.receive_v1。
3. 开通接收消息、以应用身份发送消息、获取消息资源和上传图片/文件所需权限。
4. 发布应用，让目标用户可以私聊机器人。
5. 在桌面端「添加账号」向导里填 App ID / App Secret。
6. 在私聊里向机器人发送向导给出的 /bind <code>。
7. 用 dwo channel list 确认绑定。添加下一个账号时使用另一个应用机器人。

每个应用的凭据（App ID / Secret）、绑定信息（open_id / chat_id）和当前会话独立加密保存。
入站 text、image、file 会作为 prompt 或 resource link
提交给模型。

### QQ Bot

每个 QQ Bot 连接一个用户的 C2C 私聊；同一个 DWO 可以接入多个独立 Bot。
不支持群聊，也不需要在 profile 中填写凭据。

1. 运行 dwo channel bind --channel qq。
2. 扫描 QQ 官方二维码；返回结果必须包含目标用户的 userOpenid。
3. 用 dwo channel list 确认绑定。添加另一个账号时再次扫码接入另一个 Bot。

二维码返回的 AppID、AppSecret、用户 OpenID 和当前会话按账号独立加密保存。
QQ 出站文件首版限制为 20 MiB。
出站文本消息按 QQ 富文本（markdown）发送，以便渲染加粗、链接、表格等格式。

### Discord

在 Discord Developer Portal 创建 Bot，将它加入你能管理的服务器，再在桌面端的 Discord 频道添加账号。粘贴 Bot Token（不是用户 Token），连接成功后，在 Discord 私聊里发送向导给出的 `/bind <code>`。CLI 也可用 `dwo channel bind --channel discord --token-stdin`。配对后只处理绑定用户的私聊，不读服务器消息，也不需要公网回调。启用流式时更新同一条消息。

### 企业微信

在频道中添加账号，使用企业微信扫码授权智能机器人。授权后，向该机器人私聊发送向导中的 `/bind <code>`，用于确认允许控制 Agent 的私聊身份。二维码是获取机器人凭据的唯一入口，不支持直接填写 Bot ID 和 Secret，不需要外部 CLI。也可以运行 `dwo channel bind --channel wecom` 生成二维码。

启用流式后，机器人用对应私聊消息的回调更新回复。没有匹配回调时（例如从桌面端发起会话），回退为普通消息。两个新频道当前支持私聊文本输入、文本和文件输出。

## 消息如何进入 Session

- 普通文本提交到当前 Session；没有当前 Session 时会自动创建一个。
- 每个账号独立保存当前 Session。一个账号的 /new 或 /use 不改变其他账号的选择。
- 多个账号选择同一 Session 时，所有观察该 Session 的账号都会收到对方的用户消息和
  回合结束的助手回复；自己刚发出的用户消息不重复回发。选择不同 Session 则各自收发。
- 解绑只删除指定账号的连接和凭据，不删除 Session，也不取消其中正在执行的任务。
- /new 创建并选择 Session，/use 切换，/fork [N] 从第 N 个已结束的轮次分支；省略 N 时从最近可分叉的已落盘 prompt 或最终回答分支，来源仍在运行也不必暂停。创建后切换到分支。
- 微信、QQ 等渠道会把 生成 UI 表格、选项和表单转为文字。用户可直接回复题号和答案，也可用自然语言作答。动态数据或交互控件需在 DwoAgent 客户端查看。
- 旧会话遗留的待答问卷仍可在客户端处理。
- 仅发送图片或文件也是有效 prompt。
- confirm 模式下直接发送 /allow 或 /deny 处理当前权限请求。
- /cancel 才会中断当前 turn；发送新消息只会排队，不会取消工具。
- `outputMode: last`（默认）只发送最后一条回答。开启 `streaming` 时，等回合结束确认最后一条后，逐段更新同一条回复；关闭时整条发送。取消或失败时保持原有状态消息。
- `outputMode: immediate` 在每一步完成后按顺序发送回复正文。网页搜索前后的正文各用一条消息，前一段发送完成后再发送下一段。开启 `streaming` 时使用频道的流式接口发送正文。微信固定按 `last` 处理且不支持 `streaming`。
- 普通回答会由 adapter 自动发送；发文件或主动发送消息时使用
  `dwo channel send --file <path>` 或 `dwo channel send --text "..."`（可选 `--account <id>`）。
  在渠道会话（以及由其派生的分叉、子 Agent、定时任务新会话）中省略 `--account` 会自动回发给来源账号；桌面会话在全系统仅启用一个账号时也会自动路由到该账号。

命令完整语法见 [Slash Commands](slash-commands.md)，CLI 发送和管理命令见 [CLI 命令参考](cli.md)。

## 跨会话主动推送

频道默认只关注各自账号当前选择的会话；此外，从某个渠道账号发起的会话（含由其创建的 `--to new` / `--to new-each` 定时任务会话）会自动记录来源账号，即使该账号已切换到其他会话，回合结束、权限请求和问卷也会自动通知回该来源账号。打开某个账号的跨会话通知后，
**其他任意会话**的回合结束、权限请求和问卷也会主动发到该账号的聊天里；账号当前
选择的会话不重复推送，因为那条会话的回复、批准请求和问卷本来就会正常送达。

开关按账号保存（桌面端在「设置 → 常规 → 通知 → 频道主动推送」或渠道详情
的账号行尾铃铛），新绑定的账号默认关闭。同一条事件对同一账号最多发一次；
渠道未启用、账号未绑定或网络未接通时推送只写日志，不阻塞会话执行。

推送文案直接带可执行命令，短 ID 与 `/use` 列表里的一致：

~~~text
修复登录问题 已完成
/use 12ab34cd 查看结果
~~~

~~~text
修复登录问题 请求权限
/allow 12ab34cd 或 /deny 12ab34cd
~~~

`/allow` 和 `/deny` 都接受会话短 ID，因此不必先 `/use`
切换过去。直接 `/allow` / `/deny` 仍然作用于当前选择会话的待批准请求。
桌面端另有一套本地通知开关（从不 /
未聚焦 / 一直）和提示音，与频道的账号级开关互不影响。

## 排查

~~~text
dwo daemon status
dwo channel list
~~~

依次确认目标账号的 `enabled: true`、绑定状态、平台应用已发布并具备所需权限。凭据由
daemon 从各账号的 `.secret` 文件读取。`connected` 不等于实时网络连接健康；详细错误看
`<profile>/logs/`。
