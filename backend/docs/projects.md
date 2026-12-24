# Project、Section 与 Session

Project 是工作目录的持久化索引。它记录项目根目录、可选名称、Section 和 Session 归属；
Session 自己只保存对话与运行配置，归属关系由 Project 记录。

## 文件布局

~~~text
runtime/
|- projects.legacy/              # 旧 Project 文件导入后的备份
|- sessions/<session-id>/...
|- sessions/archive/<session-id>/...
|- workspaces/<session-id>/      # 没有 Project/cwd 时自动创建
`- workspaces/<project-id>/      # Project 文件夹缺失时的兜底目录
~~~

Project、Section、assignment 和 Schedule 的当前数据保存在 `database/dwo.sqlite3`。
Project 的规则文件不放在 runtime 中，而是放在项目根目录：

~~~text
<project.pwd>/AGENTS.md
~~~

它由 `project.rules.get/set` 管理。Session prompt 不再注入 Session 专属规则；模型
上下文使用 profile rules，以及当前 session cwd 向上查找得到的 `AGENTS.md`。

## project.json

~~~json
{
  "id": "project-example",
  "name": "dwoagent",
  "pwd": "C:/work/dwoagent",
  "sections": [
    {"id": "section-default", "name": "默认", "color": "#6b7280", "order": 0}
  ],
  "defaultSectionId": "section-default",
  "sessionAssignments": [
    {"sessionId": "session-example", "sectionId": "section-default"}
  ],
  "createdAtMs": 0,
  "updatedAtMs": 0
}
~~~

`sections` 至少保留一个默认 Section。Section 只有 `id`、名称、颜色和显示顺序；它不包含额外
层级或文件。每个 Session 在一个 Project 中最多有一条 assignment，省略
`sectionId` 时使用 `defaultSectionId`。没有 assignment 的 Session 不属于任何 Project。

Project 创建时输入绝对 `pwd`，名称可省略，Host 会用目录名作为默认名称并创建默认 Section。
同一个 pwd 只能绑定一个 Project。

## Session 与工作目录

SQLite 中的 Session header 不保存 `project`、`section` 或规则注入字段。Host 创建
Session 时根据调用参数和父 Session 解析 cwd，然后将归属写入 Project：

| 创建方式 | cwd | Project assignment |
| --- | --- | --- |
| `--project <id>` | Project root | 写入指定 Section，省略时默认 Section |
| `--cwd <path>` | 调用者指定路径 | 若存在同 pwd 的 Project，自动挂到默认 Section；否则无 assignment |
| 既无 `--project` 也无 `--cwd` | `runtime/workspaces/<session-id>` | 无 Project |
| 子 Session 未覆盖 cwd/project | 继承父 Session 的 cwd 和 Project/Section | 保持父 assignment |

固定 Schedule 目标复用已有 Session 的 cwd 与 assignment。Project Schedule 创建的新
Session 使用 Project root；Global Schedule 可以指定任意 `cwd`，
也可以在没有 cwd 时使用 managed workspace。

## 工作目录容错

会话的 cwd 解析失败（目录不存在）时，Host 会修复：属于某个 Project 的会话重挂到该 Project
的根目录；如果 Project 文件夹本身也不存在，Host 会在
`runtime/workspaces/<project-id>` 新建兜底目录并把 Project 指向它，该 Project 的全部会话立即
全量重挂到新目录。没有 Project 归属的会话获得自己的 managed workspace
（`runtime/workspaces/<session-id>`）。修改 Project pwd 时，其全部会话同样立即全量重挂到新目录。

修复失败不会阻塞会话打开：本次加载临时使用该会话的 managed workspace 服务，会话保持与原
Project 的关联不变，下次加载自动重试修复。

创建或修改 Project 的 pwd 时，Host 会把 cwd 等于该 pwd、尚无 Project 归属的活跃
Session 自动挂到默认 Section；Host 启动时也会对所有 Project 做一次同样的 reconciliation。

## Section 与归属

~~~text
dwo project status <name|id>
dwo project create --project <name> --cwd <path>
dwo project create --project <name|id> --section <name>
dwo project update <new-name> --project <name|id> [--cwd <path>]
dwo project update <new-name> --section <section-id>
~~~

Section 只能通过 `project create/update` 管理，没有独立的 `dwo section` 命令。不能删除默认
Section，也不能删除仍有 Session assignment 或 Schedule 条目的 Section。
`dwo project archive` 删除 Project 的 project.json 并解除归属；Session transcript 和工作
目录不会被隐式移动。

## Rules

~~~text
project.rules.get { project_id }
project.rules.set { project_id, content }
~~~

读取不存在的 `AGENTS.md` 返回空内容；写入使用原子替换。Project rules 与 Session rules 是
同一个 cwd 规则体系，Session 创建不会复制、拼接或覆盖它们。

## Archive 与删除

Session 生命周期分为 active、archived 和 deleted：

~~~text
dwo session archive <session-id>
dwo session unarchive <session-id>
dwo session delete <session-id>
~~~

`archive` 在 Session repository 中设置 archived 标记。Project assignment
由 Host 在归档时清理（或保持无归属状态）；Archive 中的 Session 仍可查询或通过 `unarchive` 恢复为活跃状态，但归档期间不能继续执行 Prompt 或作为 Schedule 的
fixed 目标。`delete` 只接受 archived Session，成功后才会删除 SQLite Session 记录和它拥有的
managed workspace。Project root 和外部 cwd 不会被删除。

`dwo session prompt --once` 会在回合结束后立刻删除这条会话，适合一次性的子任务；其余会话
默认长期保留，不需要 `keep`。

## Schedule 归属

Schedule 是独立 runtime 模块。条目和运行历史与 Project 一起存在
`database/dwo.sqlite3`，只读取新结构，不导入旧规划任务 YAML。条目可以
指定 Section；Section 删除前必须没有引用它的条目。具体 schema 和触发行为见
[Schedule](schedule.md)。
