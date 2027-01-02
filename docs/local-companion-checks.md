# 手机和网页端的本地回归检查

本地联调使用同一份工作区里的 Mac 程序、Go 桥、网页资源和 Worker。网页入口在 `website/public/m/`，信令服务在 `website/worker.js`。更改协议时一起检查这几个目录。

## 自动测试

在仓库根目录运行以下命令。浏览器用例需要将环境变量 `CHROME_BIN` 指向 Chromium 或 Chrome 的可执行文件。未设置时仅运行 Worker 用例。

```sh
bash scripts/test.sh
engine/.venv/bin/python -m unittest discover -s Tests
(cd engine/webrtc_bridge && go vet ./... && go test -race ./...)
node --test Tests/web_companion.mjs
```

手机联调命令为 `bash scripts/test.sh --mobile --routes`。它使用本机已缓存的模型、临时配对目录和模拟手机，要求本机的 TCP 49832 端口可用。测试会模拟时间推进，验证手机服务运行期间模型保持加载，服务停止后按空闲时间释放。无需等待十分钟。

## 本机压力测试

在 Apple Silicon Mac 上先准备好运行环境和离线模型。测试使用 Chrome 临时配置、独立配对目录、私有剪贴板和仅监听回环地址的信令服务。默认使用“应用程序”目录里的 Chrome，也可通过 `CHROME_BIN` 指定其他路径。无需登录或部署。

```sh
bash Tests/build_web_harness.sh
node Tests/stress_web.mjs
python3 Tests/stress_models.py voice 500
python3 Tests/stress_models.py cycles 30
python3 Tests/stress_models.py captions 7200
python3 Tests/stress_models.py idle 28800
```

- 网页测试检查 Mac 成功与失败回执、模拟局域网服务崩溃后的恢复、500 次独立音频会话、100 次大图往返和 200 次 WebRTC 重连。可通过 `VOICES`、`IMAGES`、`RECONNECTS` 调整轮数。Swift 驱动逐个校验 PCM 样本并模拟识别结果，图片回传后校验 SHA-256。
- 引擎测试直接调用本地 ASR 和翻译模型。语音模式连续提交工程内的英文示例，校验序号和关键词。字幕模式按样本时长循环并检查译文非空。两者的耗时均包含进程通信，不含录音和目标应用输入。循环模式每轮新建工作进程、加载两个模型并退出。
- 字幕和空闲模式参数以秒计。空闲模式每分钟记录工作进程的常驻内存（RSS）和 macOS 统计的内存占用（physical footprint），进程退出后检查退出码。两种内存指标口径不同，不能相加，也无法覆盖整机。长测结束后检查最后一行 `PASS`、采样间隔与实际时长，保留标准错误日志。样本重复测试用于检查稳定性，识别准确度和字幕界面仍需单独验收。

## 兼容性和手工验收

- Mac 启动 Go 子进程时通过环境变量 `SUBPULSE_BINARY_PCM=1` 请求二进制音频。帧头为 `@会话编号:字节数` 加换行，随后为指定长度的小端 PCM16 数据。Swift 仍可读取旧版 JSON 音频。
- Worker 返回 `longPoll: true` 后，Mac 空闲时每次最多等待 20 秒，新请求会立即唤醒。未确认的连接请求在 4 秒后可再次投递，收到匹配应答才移除。应答可在 35 秒内重复读取。旧服务按能力回退到定时轮询。
- 有多台 Mac 时手动选择，切换后检查旧电脑的剪贴板和重试录音不会出现在新电脑上。浏览器默认不保存历史，可设置保存期限、断开清除或立即清除。清除浏览器本地记录不会删除 Mac 端历史，重新授权连接后可能再次同步。
- 确认文字与图片都在 Mac 处理后才显示结果。检查大图缩放、分块进度、接收预览和复制，并用中断连接验证失败提示。连接状态栏显示直连往返延迟和上次同步时间。
- 录满 5 分钟时确认麦克风停止，手动选择输入、回车或取消。录音失败或结果不确定时，先确认目标输入框内容。网页只在内存里保留最近一次可重试的录音，重试入口显示 2 分钟，开始新录音或丢弃即清除。重试不附带剪贴板，也不会回车。
- 真机验收时分别检查 Mac 睡眠唤醒、同一局域网切换 Wi-Fi、网页进程退出、Android 与网页同时按下录音。确认只有一路输入，重连不会自动重发上次录音。
- 设置中的「状态与测试」显示主程序和推理引擎各自的驻留内存。手机服务开启期间模型保持加载，关闭服务且停止听写、字幕后默认空闲 10 分钟释放。开启「保持本地模型常驻」即可禁用自动释放。
