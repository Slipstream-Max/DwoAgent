# Daemon 生命周期

daemon 是唯一的常驻进程，前台命令是 `dwo serve`，带 `--path <profile>` 时只管这一份
Profile。`dwo daemon start` 只是把同一条命令后台化，不复制、也不迁移已有 Profile；
Profile 根目录按 `--path` → `DWO_PROFILE` → 平台默认值的顺序解析（忽略 `install.json`
里的路径字段）。若目标目录尚未存在 `profile.yaml`，`serve` / `daemon start` 会自动初始化
一份空白 Profile（不含内置供应商），交由桌面端 Onboard 或 CLI 按需配置。

## 启动

~~~text
dwo daemon start
dwo daemon status [--json]
~~~

`daemon start` 的步骤是固定的：

1. 已有 daemon 能回答 `daemon.status` 且 `profile_root` 就是请求的 Profile → 直接报
   “already running”。如果它服务的是另一份 Profile，直接报错并提示先 `dwo daemon stop`：
   本地 IPC 端点按用户区分，一个用户同一时刻只有一个 daemon，不能靠端口或 profile 并存。
2. 实例锁被占用 → 立刻失败，并提示先 `dwo daemon stop`。锁文件位于 `dwo-client` 的运行时
   目录（Linux/macOS 是用户私有的运行时目录，Windows 是
   `%LOCALAPPDATA%\DwoAgent\run\dwoagent.lock`），是内核锁，进程退出即释放，不会留下
   陈旧状态。
3. 以当前可执行文件启动 `serve --path <绝对路径>`，并把 `DWO_PROFILE` 一并传入。
   子进程的 stdin 是空设备，stdout/stderr 追加到 `<profile>/logs/daemon.log`。
   结构化日志仍由 daemon 自己写到同目录的滚动文件 `dwo.<date>.jsonl`
   （例如 `dwo.2026-11-17.jsonl`）。
4. 每 100 ms 查询一次 `daemon.status`，最多等 75 秒。

Unix 后台化用 `setsid(2)`：daemon 进入新的 session 与进程组，并且没有控制终端。
`Command::process_group(0)` 不能替代——它只换进程组，daemon 仍属于调用者的 session，
关闭终端或注销时 session 被清理会把它一起带走。Windows 用
`CREATE_NO_WINDOW | DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP`，语义与 `setsid` 对齐：
不继承控制台、不接收启动终端的 Ctrl-C。

子进程提前退出不会被 75 秒的等待掩盖：轮询同时调用 `try_wait`，一旦发现退出就把退出码、
`daemon.log` 路径和最后一段输出一起报出来。配置错误、实例锁冲突、Profile 不完整都会在
这里立即暴露，而不是先等满超时。等待超时（进程还活着但没变成 healthy）时同样给出 pid 和
日志路径。

## 停止与信号

~~~text
dwo daemon stop
~~~

`stop` 先发 `daemon.shutdown` RPC，然后等实例锁释放，最多 30 秒。RPC 会 cancel Host 的
shutdown token；IPC、WebSocket、Channel gateway 和 session 服务都监听同一个 token，因此
无论从哪条路径关闭，收尾逻辑一致。

daemon 自己也监听平台信号，并接到同一个 token：

| 平台 | 输入 | 行为 |
| --- | --- | --- |
| Unix | `SIGINT`（Ctrl-C）、`SIGTERM`（`kill`、`systemctl stop`、launchd） | 优雅关闭 |
| Windows | `CTRL_C`、`CTRL_BREAK`、`CTRL_CLOSE`、`CTRL_LOGOFF`、`CTRL_SHUTDOWN` | 收到控制台事件时请求优雅关闭 |

信号在 Host 构建完成前就会登记：启动途中收到停止请求不会触发默认的“立即终止”，而是在
Host 就绪后马上关闭。第一次信号走优雅路径；如果收尾卡住，第二次信号直接 `exit(1)`，
让 `systemctl`/launchd 的服务管理逻辑接手。Windows 目前只注册控制台事件，没有新增独立的
无控制台会话结束监听；后台进程不能据此保证在系统注销或关机时得到优雅收尾机会。
日常停止通过 `dwo daemon stop` 的 RPC 路径完成，系统强制结束仍可能中断清理。
本轮没有执行 Windows 的实际注销或关机验证。

## 开机自启

三种平台各自使用系统原生的用户级自启，不使用 `dwo` 自己的调度循环。Windows 保留已有的
注册表自启；Linux 与 macOS 由服务管理器直接监管 `dwo serve`（不是 launcher：launcher
拉起 daemon 后立即退出，服务管理器会把它当成“服务已结束”）。

### Windows

~~~text
dwo daemon autostart enable [--launcher <path>] [--force]
dwo daemon autostart disable
dwo daemon autostart status [--json]
~~~

写 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` 的 `DwoAgent` 值，命令是
`"<launcher>" --path "<profile>"`。`--force` 同时清掉
`Explorer\StartupApproved\Run` 里“已在启动应用里关闭”的标记；`disable` 会删除这两个值，
并清理旧安装器留下的 `dwoagent` 计划任务（权限不足时打印 `schtasks` 提示）。launcher
负责拉起 daemon、写 `<profile>/logs/launcher.log`，并在 daemon 提前退出时给出日志位置。

### Linux（systemd user）

~~~text
dwo daemon autostart enable
dwo daemon autostart status [--json]
~~~

写 `$XDG_CONFIG_HOME/systemd/user/dwoagent.service`（默认
`~/.config/systemd/user/dwoagent.service`），然后 `systemctl --user daemon-reload` 和
`systemctl --user enable --now dwoagent.service`。单元内容：

- 相对 `--path` 会先转成绝对路径再写进 unit；相对值的 `XDG_CONFIG_HOME` 会被忽略
  （回退到 `$HOME/.config`），`HOME` 也必须是绝对路径。
- `Type=simple`，`ExecStart="<dwo>" serve --path "<profile>"`；路径中的空格、`%`、`$`、
  引号按 systemd 规则转义。
- `Restart=on-failure`、`RestartSec=5`：异常退出会重启，`dwo daemon stop` 的正常退出不会。
- `KillMode=mixed`：先只给 daemon 发 `SIGTERM`，让它自己停终端和 turn；超时后才杀整个
  cgroup。`TimeoutStopSec=30` 与 CLI 的停止等待一致。
- `WantedBy=default.target`，属于 user manager，不需要 root。

登录时不带 shell 环境：API Key 等变量应放在 `~/.config/environment.d/*.conf`（或单元的
`Environment=`）里，不要依赖 `.bashrc`。`enable` 会尝试
`loginctl enable-linger`；失败只提示，不影响当前会话。若已有手工启动的 daemon 占着实例锁，
（包括仍占旧 IPC 锁的旧构建）`enable` 只注册单元、不立刻启动，等它退出后再由
`systemctl --user restart dwoagent` 接管。

排查：`systemctl --user status dwoagent.service`、`journalctl --user -u dwoagent`。

### macOS（launchd user agent）

~~~text
dwo daemon autostart enable
dwo daemon autostart status [--json]
~~~

写 `~/Library/LaunchAgents/com.dwoagent.daemon.plist`，再 `launchctl bootout`（忽略未加载）
和 `launchctl bootstrap gui/$UID <plist>`；旧版 macOS 没有 `bootstrap` 时回退到
`launchctl load -w`。定义没变且作业已加载时保持原进程不动，不会无谓重启。相对 `--path`
同样先转绝对路径。如果写入时已有手工启动的 daemon
占着实例锁、而 LaunchAgent 尚未加载，`enable` **只安装 plist，不 bootstrap**：否则新作业
会立刻撞锁，被 launchd 按 `ThrottleInterval` 反复重试。此时先结束占用实例锁的 daemon
（新 daemon 用 `dwo daemon stop`；仍占旧 IPC 锁的旧构建需要用旧二进制停止或结束进程），
再 `launchctl bootstrap gui/$UID ~/Library/LaunchAgents/com.dwoagent.daemon.plist` 交接。
关键字段：

- `ProgramArguments = [<dwo>, serve, --path, <profile>]`，`RunAtLoad = true`。
- `KeepAlive = { SuccessfulExit = false }`：崩溃后重启，正常退出（`dwo daemon stop`）不重启。
- `ThrottleInterval = 10`，避免反复失败时刷屏。
- `StandardOutPath` / `StandardErrorPath` 指向 `<profile>/logs/daemon.log`；
  launchd 不读取 shell 的 rc 文件，环境变量需要用 `launchctl setenv` 或自行在 plist 里加
  `EnvironmentVariables`，否则 `apiKeyEnv` 会取不到。

`disable` 先 `launchctl bootout gui/$UID/com.dwoagent.daemon`，再删除 plist；`status`
用 `launchctl print` 区分“已安装但未加载”和“正在运行（带 pid）”。

## 与桌面端的关系

桌面端通过 IPC/WebSocket 连接同一个 daemon，不参与进程生命周期。`dwo daemon start` 与
自启服务不会启动第二份 daemon：实例锁和 `daemon.status` 在前，任一入口重复调用都是幂等的。
