# dwo-model-client

OpenAI Responses model transport with separate connection and model-profile identities.

```text
ConfiguredModelClient
|- provider id -> BaseClient (URL, key, headers, timeouts, HTTP pool)
`- provider/modelId -> ModelConfig (family profile, limits, capabilities, reasoning)
```

The transport is fixed to OpenAI Responses. Provider configuration has no protocol or type.
One provider can expose models from multiple families while sharing one `BaseClient`.

```yaml
default:
  model: newapi/ds-v4-pro
  reasoning: high
compactionTriggerRatio: 0.8
providers:
  newapi:
    baseUrl: https://gateway.example.com/v1
    apiKeyEnv: NEW_API_KEY
    models:
      "5.6 Terra":
        modelId: gpt-5.6-terra
        profile: openai/gpt-5.6-terra
      "DeepSeek V4 Pro":
        modelId: ds-v4-pro
        profile: deepseek/deepseek-v4-pro
        compactionTriggerRatio: 0.6 # optional per-model override
```

The map key is the display name. `modelId` is sent upstream and forms the stable selection
`provider/modelId`. `profile` selects model metadata from the built-in catalog or
`resource/models/<family>.yaml`.
`compactionTriggerRatio` may be set per model; when omitted, the profile-level
`compactionTriggerRatio` is used.
`promptCacheKey` is an optional model-level prompt-cache routing key. Set it to
`session` to use the current session id, `off` to disable it explicitly, or to a
fixed string to send that value verbatim. Omit it to inherit the built-in model
default; when there is no default, no `prompt_cache_key` is sent. The built-in
OpenAI profiles default to `session`; other families default to no key.
A provider model entry may also set `promptCacheKey` to override the selected
profile for that deployment; omitting it inherits the profile value.

Official family names provide their base URL and full model list, so direct configuration only
needs credentials:

```yaml
default:
  model: deepseek/deepseek-v4-pro
providers:
  deepseek:
    apiKeyEnv: DEEPSEEK_API_KEY
```

Provider-native reasoning and hosted-tool items are owned by `provider/family`, not just the
connection. Switching families behind one gateway removes incompatible native items while
retaining visible messages and local function call/results.

See [docs/models.md](../../docs/models.md) for supported models, deployment mapping,
capability fields, and the custom Model List format.
