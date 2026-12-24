# dwo_speech

客户端独立的本地听写模块。Flutter 界面持有一个 `LocalSpeech`，同一时间只允许一个输入框开始听写。模块不引用账号、RPC、Host 或模型供应商配置。

## 首次使用

- `check()` 只检查当前设备的应用支持目录。首次点击麦克风或在设置中点击「下载并启用」时，由用户确认下载。启动客户端不会联网获取模型。
- `download()` 从 [sherpa-onnx 的模型发布页](https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models) 取回固定的 X-ASR 480 ms 中英带标点 INT8 包，压缩后约 134 MB。在临时目录核对大小和 SHA-256，后台解压后仅安装四个推理文件。最终占用约 161 MiB，安装时建议留出 400 MiB 临时空间。下载可取消，失败可重试。
- 安装后再次点击麦克风，才会请求本机录音权限。`record` 提供 16 kHz 单声道 PCM16 流。Linux 依赖 `pulseaudio-utils` 提供的 `parecord` 和 `pactl`。
- `start()` 返回一次 `Dictation`。CPU 推理在单独的 Dart isolate 内执行，音频不写入文件。结束时补足末尾上下文，一分钟空闲后释放识别器。`remove()` 仅删除本设备上的这一版模型。
- Windows 客户端随应用加载同一目录里的 ONNX Runtime 和 sherpa-onnx DLL。麦克风和推理都在当前设备上运行，手机连接远程主机时也一样。

## 离线安装

在桌面或手机上打开「设置 → 本地语音输入」。未安装时，也可以在主窗口或手机输入框点麦克风，再点「已有模型？从本地导入」。

该页的「复制官方下载链接」对应 [X-ASR 480 ms 中英带标点 INT8 模型（2026-06-05）](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-x-asr-480ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05.tar.bz2)。可以在其他设备下载并传到本机，按文件形式选择一种导入方式。

- **原始压缩包**。点「选择压缩包」，选中下载的 `.tar.bz2`，无需解压。重新打包会改变校验值，请直接导入解压后的文件。
- **已解压的模型**。桌面点「选择文件夹」，选择直接包含以下四个文件的目录。手机点「选择四个文件」，一次选中 `encoder.int8.onnx`、`decoder.onnx`、`joiner.int8.onnx` 和 `tokens.txt`。

客户端在本机核对文件大小和 SHA-256，校验通过后才安装。安装过程中无需连接主机或授权麦克风。桌面端可复制安装路径。「删除模型」需确认，只移除当前设备上的安装副本，保留从其他目录导入的原始文件。

## 输入框

- 桌面聚焦输入框后可按 Ctrl+M 开始或结束听写。录音时按 Enter 或点红色方块将结果写回光标所在位置。点 × 或按 Esc 放弃本次听写。连续听写达到 5 分钟时只写回草稿。
- 识别到语音且附件可发送时，点箭头会结束听写并提交完整草稿。未识别到语音、取消、出错或切换会话时不会提交。
- 识别文字写入普通草稿后沿用客户端现有编辑与发送流程。模型文件、音频和波形都不会传给主机。

## 来源

[X-ASR-zh-en](https://huggingface.co/GilgameshWind/X-ASR-zh-en) 与 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 采用 Apache-2.0。[ONNX Runtime](https://github.com/microsoft/onnxruntime) 采用 MIT。许可证随客户端放在 `assets/licenses`。

## 验证

在本目录运行 `flutter test`。可将环境变量 `DWO_XASR_TEST_ARCHIVE` 设为原始压缩包的绝对路径，额外测试真实压缩包、文件夹、四个文件的导入与损坏校验。测试在临时目录内安装和删除模型。

从 `desktop` 运行 `flutter test test/speech_model_page_test.dart test/composer_speech_test.dart test/shell_composer_test.dart` 验证两端交互。测试使用模拟麦克风，默认不联网，不需要设备授权。
