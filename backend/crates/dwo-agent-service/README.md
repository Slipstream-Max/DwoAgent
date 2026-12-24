# dwo-agent-service

Standalone session runtime for the dwoagent rewrite. The `dwo-agent` binary
hosts it behind local IPC and adapts ACP and Weixin clients to this API.

## Agent profile

The rewrite profile has one strict `profile.yaml` and fixed resource paths:

```text
<agent-profile>/
|- profile.yaml
`- resource/
   |- prompts/System.md
   |- prompts/AGENTS.md
   |- models/<family>.yaml
   |- providers/<provider-id>.yaml
   `- skills/<skill>/SKILL.md
```

```yaml
policyMode: confirm
externalSkillsDirs: []
externalRuleFiles: []
model:
  default:
    model: deepseek/deepseek-v4-pro
    reasoning: high
  providers:
    deepseek:
      apiKeyEnv: DEEPSEEK_API_KEY
context:
  compactionTriggerRatio: 0.5
```

There are no tool switches or provider protocols. Official family names supply
their URL and complete model list. Custom providers declare one API root and a
display-name map whose entries select an upstream `modelId` and Model List
`profile`. User Model Lists live under `resource/models/`; per-provider
overrides live under `resource/providers/<provider-id>.yaml`, one file per
provider.

`load_profile(path)` canonicalizes one profile root, loads `profile.yaml`,
resolves it against the built-in model catalog, and validates the fixed prompt
resources. `profile.full.yaml` documents every supported profile field.

## Persistent shape

Production sessions use one SQLite repository per profile:

```text
data/
`- dwo.sqlite3
```

The database keeps sessions, projects, schedule entries, one mutable header/context
row per session, lazy
context-entry descriptors, shared content chunks, the complete append-only
event stream, durable compaction versions, and the derived turn index. A loaded
`SessionRecord` contains message descriptors and lazy `MessageStore` references;
message bodies are read only when a model request, compaction, fork, or explicit
snapshot needs them. The complete transcript remains available through the
repository snapshot API, while passive views and history windows query only the
small event ranges they need.

The former `session.json`, `model_context.json`, and
`client_transcript.jsonl` files are migration inputs only. They are not created
or scanned by the daemon. The current SQLite schema upgrades an older database
in place when it is opened and reclaims retired header/context document versions.

Runtime phases (`Idle`, `Running`, `WaitingPermission`, `Cancelling`, and
`Closing`) are actor state and are never persisted as authoritative session
state. If a persisted title is empty, activation repairs it from a user prompt
in the bounded transcript tail, normalized and capped at 10 Unicode characters. A
session with no history applies the same rule when its next prompt arrives.

Session usage uses the latest Responses `total_tokens` value after each model
reply. The reported count survives checkpoints and reloads; only context added
after that reply is estimated until the next response. Without reported usage,
or after context replacement, the runtime estimates the complete context.
This count describes the current context rather than cumulative billed tokens.

## Runtime ownership

```text
SessionService
|- SessionRepository
|- ModelRuntime
|- AgentProfile root / external skill dirs / external rule files
|- Arc<FileEditManager>
|- Arc<ToolPolicyEngine>
`- loaded: SessionId -> Arc<SessionHandle>
   `- SessionActor behind the crate-private SessionHandle mailbox
      |- SessionRecord / ContextManager ownership
      |- one active TurnExecution or manual compaction
      |- one session-local ToolManager / TerminalManager
      `- sequence-numbered session event stream
```

Creating, listing, inspecting and watching sessions do not create actors or load
model context. Prompt submission loads the runtime; loading an active ID reuses its actor. Different session actors run concurrently. `prompt` starts immediately
when idle. During an active turn, user and internal messages enter that turn's
short-lived steer inbox and are consumed at the next model-step boundary. The
actor does not maintain a long-lived queued-message business state. Environment
changes are scanned directly by `TurnExecution`; they do not use `prompt_internal`.

Direct user steering does not interrupt a model request or a tool batch. It caps
the remaining waits of terminal starts and output-only polls in that batch at
five seconds after the first pending user steer arrived. A shortened wait still
returns the terminal ID, actual process status and unread output with
`wait_reason: "user_steer"`; it does not stop the command. Other tools and
terminal input/kill calls finish normally before the next step.

An idle actor with live terminals releases its committed model context and cached
transcript after five minutes, while keeping terminal control and bounded replay
state alive. Passive views read a transcript window without reloading context;
the next prompt or compaction restores it. An explicit snapshot can read the full
context temporarily without making it resident again. The `loaded` flag describes
actor existence, including these lightweight terminal actors.

The SQLite repository serializes writes through one profile-local writer and
uses a separate read-only connection for inventories, passive views and lazy
message bodies. Each read operation sees one committed WAL snapshot without
waiting for the writer mutex. Deletion collects only documents and chunks owned
by the target session; foreign-key lookups use indexes. Header and context
metadata are single mutable rows; only lazy context-entry message bodies use
document storage. Records for
different sessions share the database transaction boundary but do not load one
another's context. `cwd` is runtime state resolved from the persisted workspace
binding by the Host and is part of the stored session header; it is not a
separate workspace or project assignment field.

Idle actors are evicted after five minutes, checked every 30 seconds. Active turns,
compaction and title generation prevent idle reclamation; live terminals retain
only the lightweight actor after context reclamation. Ephemeral
expiration also works after eviction. Explicit `unload` cancels and unloads a session, retaining its record for a later load.
`delete` unloads the actor first, removes the repository record, and prevents a
concurrent load from recreating the actor while deletion is in progress.

## Session configuration

`SessionService::set_config` accepts one strongly typed `SessionConfigUpdate`:

```text
Mode(SessionMode)
Model(String)
Reasoning(Option<String>)
```

The service persists a valid update before publishing `ConfigChanged`. A mode
change applies to the next tool batch. Model and reasoning changes apply to the
next model request. Work already dispatched keeps its captured configuration.

Switching from an image-capable model to a text-only model is a context
migration. When the session is idle, the service first asks the current (or
last successfully used) image-capable model to summarize every image-bearing
turn, rebuilds the SQLite context entries without image blocks, and only then
persists the target model. The client transcript remains unchanged for replay.
A failed summary leaves both model and context unchanged. A downgrade is
rejected while an image turn is active, and a text-only model rejects new image
prompts before they are persisted.

## Turn call path

```text
SessionService::prompt(session_id, origin, user_message)
  -> persist user checkpoint
  -> TurnExecution with session SystemPromptBlock
     -> scan mutable profile/environment state and append watcher changes
     -> compare last turn input usage with the selected model compact trigger
     -> compact old history with the last successful model when the trigger is reached
     -> ModelClient::request
     -> on transient model failure, persist partial output and retry the same step up to five times
     -> on ContextLengthExceeded, compact and retry that request once
     -> stream assistant deltas
     -> without tool calls, drain turn-local steer messages after the response
     -> with tool calls, ToolManager::execute_batch using current SessionMode snapshot
     -> drain turn-local steer messages after the tool-call batch
     -> persist the complete response/tool/message checkpoint
     -> repeat model/tool steps
  -> TurnCompleted | TurnCancelled | TurnFailed
```

`ModelClient` is implemented by the provider-configured HTTP client in
`dwo-model-client`. All model requests are streaming and share one entry
point, `ModelClient::request`: user turns pass their tool schemas, while
compaction summaries and session titles pass none.

Compaction estimates the complete model request and keeps approximately the
newest 20K tokens. It can split a turn: the user question is retained with the
newest agent suffix while the removed prefix is summarized. The summary input
is unfiltered; only retained tool content is reduced, while tool calls and
results remain paired. A shared 5K token budget covers raw user messages in the
front section and reserve. A model switch
uses the last successfully used model and its reasoning mode together for that
summary, and records the target as `last_model` with `last_reasoning` only after
its first successful turn request. Older contexts without `last_reasoning` use
the source model's default rather than borrowing the target's reasoning mode.

Manual, automatic, and recovery compaction use the same executor. Automatic
and recovery compaction ask the selected model for a summary when history must
be removed. Manual compaction is a session context operation with its own
`compaction_id`; it does not create a turn, user message, or assistant
response.

Image capability downgrades use a stricter plan: the summary request retains
all image blocks so the source model can describe them, while the rebuilt model
context retains no images at all. Switching back to an image-capable model does
not restore compacted images; the original blocks remain available only in the
append-only client transcript.

Only an explicitly classified `ContextLengthExceeded` response enters reactive
recovery. Authentication, rate-limit, network, and other invalid-request
errors do not masquerade as context errors. Transient network, provider,
protocol, and stream-interruption errors use the shared model retry policy.
Retries keep the same turn active, absorb pending user/runtime messages before
the next request, and preserve partial assistant content in both transcript and
model context. A permanently failed or retry-exhausted turn remains idle.

## Execution plans

Each session may persist one current `ExecutionPlan`. The model-facing `todo`
tool supports only `get` and `update`; an empty update clears the plan, and a
plan whose entries are all `completed` or `cancelled` is removed from current
session state after its terminal update is published.

Plans never start, resume, queue turns, or inject notices into model context.
Complete plan entries remain solely in `SessionRecord.current_plan` and in the
todo tool result. `PlanUpdated` is a client/UI event. An empty update clears the
current plan.

Context usage is recomputed from system prompt, messages, reasoning, images,
tool calls/results, and tool schemas after each checkpoint. Provider input and
output usage is optional transport metadata and is not accumulated. The model
trigger uses `contextWindowTokens - maxOutputTokens`, multiplied by the effective
model `compactionTriggerRatio` (or its profile-level default); changing models
immediately publishes the estimate against the target model's context-window size.

## Observation and control

`list` and passive `status` read a published runtime summary without entering the
actor mailbox. Each phase/active-turn transition publishes that summary before
its acknowledgement, so a slow checkpoint in one actor cannot stall the sidebar.
Fork validation still uses an ordered actor request. Event-hub and loaded-session
registries never hold their global locks while reading repository event sequence.

`watch(id)` returns a passive view plus a bounded live receiver. The view contains
only a header, the latest three transcript turns, runtime state and sequence watermark.
A lightweight event hub survives actor eviction/reload while any viewer remains attached.
Hot view/subscription capture happens in one actor request; cold capture serializes with
activation and metadata edits. Only events after the watermark are delivered. Closing a
viewer releases its forwarding tasks and transport without cancelling model work.

`view(id, turns)` also returns turn summaries for navigation. `history(id, turn_id, radius)`
seeks the requested turn window using the derived disk index. A turn starts with an idle
prompt and ends on completion, error or cancellation; steering stays in the same turn.
Only explicit `snapshot(id)` and fork copying read the complete transcript.

Any endpoint may cancel the current turn or resolve a pending permission; the
first permission response wins. `unload` waits for cancellation checkpoints
before stopping the actor.

Internal messages are persisted as `MessageKind::Runtime` context messages and
do not emit `UserPromptSubmitted`. An internal prompt starts an idle session or
enters the active turn's steer inbox.
