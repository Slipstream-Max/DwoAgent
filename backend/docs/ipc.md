# 本地 IPC：每用户端点与单实例

daemon 和桌面端、CLI、ACP 桥之间只走本机 IPC。端点按 **操作系统用户** 隔离：同一台机器上的
其他普通账户不能通过本地端点访问当前用户的 daemon；端点名称本身不是秘密。身份来自内核（Windows 进程令牌里的 user
SID、Unix 的 uid），**不读 `USER` / `USERNAME`** —— 环境变量谁都能改，用它拼端点等于把
“连到哪个 daemon”交给调用方的父进程。

Rust 侧实现在 `backend/crates/dwo-client/src/endpoint.rs`；Dart 侧在
`desktop/packages/dwo_rpc/lib/src/endpoint.dart`，两边逐字节对齐，由
`cargo test -p dwo-client` 里的 `endpoint_parity` 用例交叉验证。

## 路径

| 平台 | 端点 | 实例锁 | 权限 |
| --- | --- | --- | --- |
| Windows | `\\.\pipe\dwoagent-<sid-hash>` | `%LOCALAPPDATA%\DwoAgent\run\dwoagent.lock` | 受保护 DACL：仅 LocalSystem + 当前用户 SID |
| Linux | `$XDG_RUNTIME_DIR/dwoagent/dwoagent.sock` | `<runtime dir>/dwoagent.lock` | 目录 0700，socket 0600，锁文件 0600 |
| Linux（`XDG_RUNTIME_DIR` 不可信） | `/tmp/dwoagent-<uid>/dwoagent.sock` | 同目录 | 同上 |
| macOS | `<用户临时目录>/dwoagent/dwoagent.sock` | 同目录 | 同上 |

- `sid-hash` 是当前令牌 user SID 字符串的 FNV-1a 64，输出 16 位小写十六进制。完整 SID 加上
  前缀其实仍在 Windows 管道名 256 字符上限内，用摘要主要是让名字短而稳定，同时不把账号标识符
  带进管道列表、日志和界面；名字不是秘密，真正把关的是 DACL（即使哈希碰撞，跨用户访问也会被
  DACL 拒绝）。
- 读不到身份（例如令牌查询失败）时**不会退回任何共享名字**：daemon 拒绝启动、客户端报明确
  错误；仅供日志/诊断的 `endpoint()` 返回一个本进程独有的名字，客户端和 daemon 永远不会在
  它上面相遇。
- `%LOCALAPPDATA%` 通过 `SHGetKnownFolderPath(FOLDERID_LocalAppData)` 取，`XDG_RUNTIME_DIR`
  和 macOS 用户临时目录（`confstr(_CS_DARWIN_USER_TEMP_DIR)`）都要先过“属于当前用户、不是
  符号链接、group/other 无任何权限”的检查，不合格就回退。
- 端点里**不含 profile 路径**：一个用户一个 daemon，服务启动时指定的 profile。请求启动另一份
  profile 时会报告冲突，需要先结束原进程；不支持靠多开进程让同一用户的多个 profile 并存。

## 权限校验

Unix 侧由 daemon 强制（Dart 客户端选路径时也做同样的 owner/mode 校验，避免两端选到不同目录；
Linux 用 `statx`、macOS 用 `getattrlist` 这类布局稳定的内核接口，不解析易错的 `struct stat`，
并用 `FileStat` 的 mode 交叉校验，校验不了就退回 uid 隔离的临时目录）：

- runtime 目录必须是当前 uid 的真实目录；符号链接直接拒绝，别人拥有的目录直接拒绝，
  自己拥有但权限过宽的目录会被收紧成 0700。
- 绑定前检查已有 socket：活着就报 “another daemon is already listening”；崩溃残留的 socket
  （连接被拒）才删除；符号链接、普通文件、别人的对象一律不碰，避免删数据或顺链写到别处。
- 绑定后把 socket 收紧到 0600 并复核 uid 与 mode。
- 接受连接后用 `SO_PEERCRED`（Linux）或 `getpeereid`（macOS）核对对端 uid；不是当前用户就
  丢弃并记 `ipc.peer_rejected`。Linux 上的 pid 归属逻辑不变（`peer_pid` 仍来自
  `SO_PEERCRED`），agent 终端里的调用方仍按 job object 归属。
- Linux / macOS / BSD 一定拿得到对端凭据；这些平台上**取不到也拒绝**（`ipc.peer_rejected`），
  只有明确不支持 peer credentials 的目标才退回“私有目录即隔离”的假设。
- 客户端同样在写第一个字节**之前**核对服务端：Unix 用同一份 peer uid 校验（取不到就拒绝并
  关闭 socket），Windows 见下。不再依赖“目录应该还是 0700”的推断。

Windows 侧：

- 管道使用 `O:<用户 SID>D:P(A;;GA;;;SY)(A;;GA;;;<用户 SID>)`：受保护 DACL，只有
  LocalSystem 与当前用户 SID 拿到 `GENERIC_ALL`，不继承任何 ACE。
- 显式把 owner 钉成用户 SID。管理员令牌默认 owner 是 `BUILTIN\Administrators`，如果用
  `OW` 写 ACL，同一个用户普通权限启动的桌面进程会连不上提权运行的 daemon。
- `reject_remote_clients(true)` 保持开启，远端 SMB 连接直接拒绝。
- 管道名是用户 SID 的可预测摘要，别的账户可以抢先占名。因此**客户端在发任何 RPC 之前**用
  `GetSecurityInfo(OWNER_SECURITY_INFORMATION)` + `EqualSid` 核对已打开句柄的 owner 就是
  当前用户；读不到或不是本人一律拒绝并关闭句柄（Rust CLI/ACP 与 Dart 桌面端都这么做）。
  owner 是抢占者改不了的部分：把对象 owner 钉成别的账户需要普通进程没有的特权。

## 旧端点升级

升级前的端点是与所有人共享的固定名字：`\\.\pipe\dwoagent` 或 `$TMPDIR/dwoagent.sock`，
锁在 `<临时目录>/dwoagent.lock`。新客户端**默认不回连**这些旧端点——Windows 上管道名全机
共享，别的账户可以先占住它，回连等于把安全交给抢占者。

因此升级后必须让旧 daemon 退出一次：

1. 先停旧 daemon：用升级前的 `dwo daemon stop`，或在任务管理器 / `kill` 结束那个进程；
2. 再启动新版本（`dwo daemon start`，或让桌面端重新拉起 launcher）；
3. 新 daemon 日志（`daemon.ready`）里的 `endpoint` 应是新的 per-user 名字。

如果旧 daemon 还活着，新 daemon 会拒绝启动并在日志里给出提示
（`an older dwoagent daemon is still running on the shared legacy IPC endpoint ...`）。
桌面端本机连接失败时会把 launcher 日志路径一起显示出来，提示就在那份日志里。

## 自查

| 用途 | 命令 |
| --- | --- |
| 看 daemon 端点 | daemon 日志里 `daemon.ready` 的 `endpoint` 字段（`logs/`），或按上表推导 |
| 看锁路径 | `dwo daemon start` 报 “another dwoagent daemon … (lock <path>)” 时打印的就是它 |
| Windows 列出管道 | `Get-ChildItem \\.\pipe\ \| Where-Object Name -like 'dwoagent*'` |
| Linux/macOS 看权限 | `ls -ld "$XDG_RUNTIME_DIR/dwoagent" /tmp/dwoagent-$(id -u)` |

## 测试

- `cargo test -p dwo-client`：端点派生、Windows 活管道 DACL（`GetSecurityInfo` 逐条 ACE 核对）、
  Unix 目录/符号链接/socket 0600/对端 uid、旧锁提示，以及跨语言一致性
  （`tests/endpoint_parity.rs` 调 Dart 侧 `test/endpoint_parity_test.dart` 比对结果）。
- `dart run test/endpoint_parity_test.dart` 可单独跑，只打印/校验本机推导出的端点与锁路径，
  不连接任何 daemon。
- 这些测试都使用私有临时目录和测试监听器，不碰已安装的 daemon，也不改部署文件。
