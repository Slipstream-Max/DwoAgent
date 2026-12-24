# dwo-connect

桌面主机把内置渠道放在单独的 Rust 工作区，主 daemon 仅依赖 dwo-connect-api 的管道协议。主机启动第一个内置渠道时运行一个 dwo-connect serve，关闭最后一个渠道时回收子进程。在 profile.yaml 的 websocket.public.channels 中选择 builtin-iroh、builtin-easytier 或 builtin-opentunnel，也可以通过桌面端「跨网络连接」直接开关。

## 连接与授权

* 配置经继承的 stdin 传递。stdout 只返回渠道、状态和入口。种子保存在 profile 的 secrets/tunnels/connect.secret。每个渠道有独立身份，原始设备令牌留在 daemon 和客户端。
* Iroh 的地址是端点公钥，使用 n0 DNS 及中继。QUIC 流的 ALPN 是 dwo/wss/1。连接后仍校验 Dwo 证书和设备授权。
* EasyTier 使用进程内网络，临时 UDP 端口用于打洞，虚拟网络仅允许 Dwo 对应的 TCP 流量。网络主密钥留在主机。邀请和设备令牌通过带用途前缀的 SHA-256 分别派生入网凭据，不能用入网凭据直接调用 Dwo。主机通过一条短期凭据完成审批回复，邀请在首个请求时即失效。关闭转发、UPnP 和系统 TUN。
* EasyTier 当前使用 [Slarker](https://wiki.slarker.me/application/easytier.html) 和 [DreamLife](https://easytier.dreamlife.indevs.in/) 提供的共享节点。共享服务能看到连接元数据，其可用性和转发能力取决于运营者及网络。在禁止 UDP 的网络上，建议同时开启 OpenTunnel。不会扫描局域网，也不从邀请码接收任意共享节点。
* OpenTunnel 通过 SDK 自动申请并保存身份，远端 WSS 在主机上的 helper 终止 TLS，转发到仅接受配对及设备凭证的随机回环端口。关闭渠道会停止连接并保留本机身份，便于下次使用同一域名。
* 桌面客户端按需运行 dwo-connect dial。Android 与 iOS 复用相同的原生拨号代码，OpenTunnel 只需系统 WSS 客户端。每次拨号仅接受一个回环客户端，8 秒没有客户端则退出。Iroh 和 EasyTier 透传固定主机证书的 WSS。客户端在多个候选连接中选一个发送配对请求，关闭其余连接。
* 手机是连接客户端，主机审批及渠道开关在运行 daemon 的电脑上。各渠道统一签发和接收 v2 邀请。旧版邀请失效，已授权设备继续使用原有设备凭据。

## 开发构建

需要 Rust 1.95+、平台原生编译工具、CMake 和 protoc。发布脚本会把桌面连接组件放入主进程可执行文件旁的 connect 子目录，Windows 下为 connect/dwo-connect.exe。普通开发可在仓库根目录运行以下命令。

```sh
cargo build --locked --manifest-path backend/connect/Cargo.toml --bin dwo-connect --target-dir backend/target
cargo test --locked --manifest-path backend/connect/Cargo.toml --lib
```

调试 daemon 会在同一目录查找 dwo-connect。开发模式下的 Flutter 可通过 --dart-define=DWO_CONNECT_BIN=<绝对路径> 指向该文件。正式包仅使用随应用安装的路径。

Android 在 Gradle 构建时按 Flutter 的 target-platform 选择 ABI。先用 rustup target add 安装相应的 aarch64-linux-android、armv7-linux-androideabi 或 x86_64-linux-android。需要 Android SDK 37 和 Flutter 指定的 NDK。iOS 在 Xcode 的 Dwo Connect 构建阶段生成静态库，真机需要 aarch64-apple-ios，模拟器需要 aarch64-apple-ios-sim 或 x86_64-apple-ios。

常规测试只使用本机回环。以下命令单独测试两个公网服务，使用随机身份和测试字节，不加载用户配置。

```sh
cargo test --locked --manifest-path backend/connect/Cargo.toml --lib public_ -- --ignored
```

## 第三方组件

EasyTier 版本和 Git 提交固定在 Cargo.toml，源码可从 [EasyTier 仓库](https://github.com/EasyTier/EasyTier/tree/0d9c52b169dc2112687ddefcf571cd01d383193c) 取得。替换 EasyTier 实现时需同时替换两个 crate，更新 Cargo.lock 并重新构建 helper 或手机原生库。授权文本随 Flutter 的 assets/licenses 分发。正式分发前需按各平台的链接方式准备对应的源码、许可及重新链接材料，尤其是 iOS 静态库。
