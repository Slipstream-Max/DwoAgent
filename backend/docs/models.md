# 模型与 Provider

本文回答一个问题：配置好 Provider 以后，怎样让 Dwo 认识一个模型。

Profile 中的 `model.default`、`model.subagent`、`model.title`、`model.summary`、`context.compactionTriggerRatio` 和 `config/providers/` 是运行配置，
字段说明在 [Profile 配置](profile.md#model)。本文只讲 Model List、全量模型库、Provider 预设、模型能力和新模型接入。

## 内置模型

Dwo 使用 Responses API。当前内置 Model List：

| Family | Model ID | 图片 | Hosted Tool | Reasoning |
| --- | --- | --- | --- | --- |
| claude | claude-fable-5.2 | inline | 无 | low、medium、high、xhigh、max（默认 high） |
| claude | claude-fable-5.1 | inline | 无 | low、medium、high、xhigh、max（默认 high） |
| claude | claude-fable-5 | inline | 无 | low、medium、high、xhigh、max（默认 high） |
| claude | claude-opus-5.5 | inline | 无 | low、medium、high、xhigh、max（默认 medium） |
| claude | claude-opus-5 | inline | 无 | low、medium、high、xhigh、max（默认 high） |
| claude | claude-opus-4.8 | inline | 无 | low、medium、high、xhigh、max（默认 high） |
| claude | claude-opus-4.7 | inline | 无 | low、medium、high、xhigh、max（默认 high） |
| claude | claude-opus-4.6 | inline | 无 | low、medium、high、max（默认 high） |
| claude | claude-sonnet-5.5 | inline | 无 | low、medium、high、xhigh、max（默认 high） |
| claude | claude-sonnet-5 | inline | 无 | low、medium、high、xhigh、max（默认 high） |
| claude | claude-sonnet-4.6 | inline | 无 | low、medium、high、max（默认 high） |
| deepseek | deepseek-v4-pro | fileRef | deepseek_web_search、deepseek_read_url | low、high、max（默认 high） |
| deepseek | deepseek-flash | fileRef | deepseek_web_search、deepseek_read_url | low、high、max（默认 high） |
| gemini | gemini-4-carbon | inline | 无 | low、medium、high（默认 medium） |
| gemini | gemini-4-neon | inline | 无 | low、medium、high、xhigh（默认 high） |
| gemini | gemini-4-argon | inline | 无 | low、medium、high（默认 medium） |
| gemini | gemini-4-hydrogen | inline | 无 | low、medium、high、xhigh（默认 high） |
| gemini | gemini-3.8-flash | inline | 无 | low、medium、high（默认 medium） |
| grok | grok-4.5 | inline | web_search、x_search | low、medium、high（默认 high） |
| grok | grok-4.6 | inline | web_search、x_search | low、medium、high、xhigh（默认 high） |
| grok | grok-4.7 | inline | web_search、x_search | low、medium、high、xhigh（默认 high） |
| kimi | kimi-k3 | inline | 无 | low、high、max（默认 max） |
| kimi | kimi-k3.1-pro | inline | 无 | low、high、max（默认 max） |
| kimi | kimi-k3.1-pro-highspeed | inline | 无 | low、high、max（默认 max） |
| openai | gpt-6.2-astra | inline | web_search | low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-6.2-sol | inline | web_search | low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-6.1-sol | inline | web_search | low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-6.1-terra | inline | web_search | off、low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-6.1-luna | inline | web_search | off、low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-6-astra | inline | web_search | low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-6-sol | inline | web_search | low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-6-terra | inline | web_search | low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-6-luna | inline | web_search | off、low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-5.6-sol | inline | web_search | low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-5.6-terra | inline | web_search | low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-5.6-luna | inline | web_search | low、medium、high、xhigh、max（默认 medium） |
| openai | gpt-5.5 | inline | web_search | low、medium、high、xhigh（默认 medium） |
| openai | gpt-5.4 | inline | web_search | low、medium、high、xhigh（默认 medium） |
| qwen | qwen4-max | inline | web_search、web_extractor | low、high、xhigh（默认 high） |
| qwen | qwen4-35b-a3b | inline | web_search、web_extractor | low、high、xhigh（默认 high） |
| qwen | qwen3.8-max | inline | web_search、web_extractor | low、medium、xhigh（默认 xhigh） |
| qwen | qwen3.8-flash | inline | web_search、web_extractor | low、medium、xhigh（默认 xhigh） |
| qwen | qwen3.8-27b | inline | web_search、web_extractor | low、medium、xhigh（默认 xhigh） |
| qwen | qwen3.7-max | none | web_search、web_extractor | low、medium、xhigh（默认 xhigh） |
| qwen | qwen3.7-plus | inline | web_search、web_extractor | low、medium、xhigh（默认 xhigh） |
| qwen | qwen3.7-flash | inline | web_search、web_extractor | low、medium、xhigh（默认 xhigh） |
| tencent | hy4 | inline | 无 | off、high（默认 high） |
| zhipu | glm-5.4 | inline | 无 | low、high、max（默认 max） |
| zhipu | glm-5.3 | none | 无 | low、high、max（默认 max） |
| zhipu | glm-5.3-flash | inline | 无 | low、high、max（默认 max） |

同时内置 30 个官方及常用 **Provider 预设**（含 `claude`、`deepseek`、`grok`、`openai`、`qwen`、`tencent`、`zhipu` 等）：
首次使用对应官方 Provider 时只需填入 Key（或使用对应环境变量），默认 `baseUrl` 与推荐模型列表自动继承；用户修改后只把差异写回 `config/providers/<id>.yaml`。

Dwo 只接入支持本地 Tool Call 的模型，不提供关闭工具调用的配置。实际启用项以 dwo provider list 为准。Provider 名称是模型
引用的前缀，例如 deepseek/deepseek-v4-pro。能力来自 Model List，不根据模型名称推测。

DeepSeek 的 `web_search` 与 `deepseek_web_search` / `deepseek_read_url` 不能同时声明。
内置模型统一用后者；部署不认时，在该模型上把 `hostedTools` 覆盖回 `[web_search]`。

`claude`、`gemini`、`kimi` 三个家族不写 `baseUrl`：Anthropic、Google、Moonshot 官方接口都没有
Responses API，引用这些家族的 Provider 必须自己配 `baseUrl`（例如转发 `/v1/responses` 的网关）。

腾讯混元 Hy4 可直接使用内置配置。将 `TENCENT_API_KEY` 设置为 TokenHub API Key，并在 Profile 中配置：

~~~yaml
model:
  default:
    model: tencent/hy4
  providers:
    tencent:
      apiKeyEnv: TENCENT_API_KEY
~~~

内置 API root 为 `https://tokenhub.tencentmaas.com/v1`；模型目录声明 1024K 上下文、960K 最大输入、64K 最大输出，并支持图片输入。

## 全量模型库与用户覆写（`config/models/`）

`<profile>/config/models/` 下维护两个 YAML 文件：

    <profile>/config/models/model-catalog.yaml   # 出厂内置 + 在线更新覆盖（源自 models.dev/api.json）
    <profile>/config/models/model-extra.yaml     # 用户自定义家族与覆写（永不被在线更新覆盖）

Provider 的覆盖文件位于同级 `config/providers/` 目录：

    <profile>/config/providers/<provider-id>.yaml

- `model-catalog.yaml` 采用磁盘流式按需读取，不常驻 daemon 内存；可通过桌面端（设置 → 模型与提供商 → 模型家族 → **更新数据**）或 `dwo provider catalog update [--url <mirror>]` 原子更新（支持 `ETag` 304；若上游移除已有供应商引用的模型，更新前自动转存到 `model-extra.yaml`）。
- 用户新增或覆盖模型家族写入 `config/models/model-extra.yaml`（根字段为 `families:`）：

~~~yaml
families:
  my-family:
    displayName: My Family
    models:
      my-model:
        modelName: My Model
        contextWindowTokens: 128000
        maxOutputTokens: 8192
        defaultReasoningEffort: auto
        reasoningEfforts: [auto, low, medium, high]
        reasoningSummary: auto
        capabilities:
          imageInput: inline
        hostedTools: [web_search]
~~~

字段：

| 字段 | 必填 | 作用 |
| --- | --- | --- |
| baseUrl | 否 | 该 family 的默认 API root；Provider 未覆盖时使用 |
| displayName | 否 | 该 family 在界面中的展示名称 |
| models | 是 | model id 到能力描述的映射 |
| models.<id>.modelName | 否 | 模型的默认显示名称，可自定义；不改变模型 ID 或请求参数 |
| contextWindowTokens | 是 | 上下文窗口大小 |
| maxOutputTokens | 是 | 单次最大输出；必须小于窗口 |
| defaultReasoningEffort | 否 | 默认 reasoning，默认 auto |
| reasoningEfforts | 否 | 允许的 reasoning 列表 |
| reasoningSummary | 否 | 是否请求 reasoning summary，目前为 auto 或省略 |
| promptCacheKey | 否 | 缓存提示键；`session` 表示按当前会话自动生成，`off` 表示显式关闭，其他非空字符串为固定值；省略时沿用内置模型默认值，没有默认值则不发送 |
| capabilities.imageInput | 否 | 图片输入模式：`none`（不支持）、`inline`（内联 base64，兼容旧布尔 `true`）、`fileRef`（先上传文件再引用） |
| capabilities.imageFileUrl | 当 imageInput=fileRef 时必填 | 上传图片文件接口地址（如 `https://api.deepseek.com/files`） |
| models.<id>.hostedTools | 否 | 此模型启用的供应商工具，例如 [web_search]；名称不得重复 |
| temperature / topP | 否 | 请求采样参数 |
| extraBody | 否 | 额外 JSON 请求字段，不可覆盖 Dwo 保留字段 |

供应商工具按模型独立配置；Provider 模型可以覆盖或追加自己的工具清单。
旧 capabilities.toolCalls: true 可读取但不再写出；false 会被拒绝。
界面推理候选统一为 auto、low、medium、high、xhigh、max；各模型仍只提供自己配置的档位。
auto 不发送 effort 参数，使用供应商默认行为。后端保留 off/none 的旧配置兼容，不在新界面提供。

`families.<name>` 决定 family 名称；同名 family 会覆盖内置 family 或 `model-catalog.yaml` 的同名模型。解析失败会阻止整个 profile
加载，未知字段也会报错。（旧版 `resource/models/<family>.yaml` 启动时会自动合并迁移进 `config/models/model-extra.yaml`。）

## 在 Provider 中映射部署模型

Provider 的 models map 允许把部署名称映射到目录中的能力 profile：

~~~yaml
model:
  default:
    model: gateway/ds-v4
    reasoning: high
  providers:
    gateway:
      baseUrl: https://gateway.example.com/v1
      apiKeyEnv: GATEWAY_API_KEY
      models:
        DeepSeek V4:
          modelId: ds-v4
          profile: deepseek/deepseek-v4-pro
~~~

- 外层 key 是给人看的显示名。
- modelId 是真实请求中的 model 值，也是稳定的 provider/model 标识。
- profile 指向 family/model id，复用它的上下文、reasoning、能力和 hosted tools。
- 自定义 Provider 必须有 baseUrl、非空 models，以及每个模型的 profile。
- 官方 family 可以省略 models，此时会启用该 family 的全部目录模型。
- Provider 的 extraBody、headers 和 request 会应用到该 Provider 的请求；模型 entry 的同名字段
  覆盖 Provider 默认。
- 模型 entry 可覆盖 `promptCacheKey`，用于给同一 profile 的不同部署指定缓存路由；
  省略时沿用 profile 的值。

完成后运行：

    dwo provider list

如果 default.model 不在解析后的模型列表中，daemon 不会启动。

## 能力和上下文

模型上下文由 system prompt、消息、reasoning、图片、tool call/result 和 tool schema 共同组成。
自动压缩触发点为：

    (contextWindowTokens - maxOutputTokens) * compactionTriggerRatio

compactionTriggerRatio 在 profile 的 `context` 段设置，单个 Provider 模型 entry 可以覆盖它。

设置 `context.backgroundCompaction` 后，压缩改为在阈值前
`backgroundCompactionLeadTokens`（默认 20000）个 token 提前启动并后台完成：跑完
就地换上继续当前回合，到阈值仍未完成则等它，不取消重来。`contextWindowTokens`
小于 64000 的模型不使用后台压缩。

模型切换到不支持图片的模型时，当前 model_context 会移除图片，但完整输入仍保存在 transcript。
不同 provider/family 间切换时，Dwo 会清理只对旧兼容域有效的原生 reasoning 和 hosted-tool item。

## 新增模型的检查清单

1. 确认服务是否提供 Responses API，API root 是否能访问 /responses。
2. 在 Model List 声明窗口、最大输出、reasoning 和能力。
3. 在 `config/providers/<provider-id>.yaml` 中配置 key、baseUrl 和模型映射
   （也可以写在 profile 的 providers 里，daemon 保存时会拆出去）。
4. 将 model.default 指向 provider/modelId，并选择支持的 reasoning。
5. 运行 dwo config-show 和 dwo provider list。
6. 用一个新 Session 做文本、工具和图片（如果声明支持）测试。

Model List 是“模型是什么”，profile 是“当前部署如何连接它”。不要把 API key、token 或
部署地址中的私密信息写进共享的 Model List 文件。
