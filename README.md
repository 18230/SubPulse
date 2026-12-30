# SubPulse v0.9.1 · macOS + Android 本地实时双语字幕与手机语音输入

专为 Apple Silicon Mac（macOS 14.0+）和 Android 手机（Android 10–16）设计的**本地离线、透明置顶、鼠标可穿透**实时双语字幕与语音输入工具。

## 核心特性

- **双本地 MLX 离线引擎（零 API 成本）**
  - 语音识别：`Qwen3-ASR`（0.6B / 1.7B 的 4-bit / 8-bit 自由切换，首次自动下载）
  - 专用翻译：腾讯混元 **`Hy-MT2`（1.8B 4-bit / 8-bit）或 `HY-MT1.5 7B`**，支持 **33 种核心语言互译**（含繁體中文、粤语等变体）；可在「设置 → 翻译与术语」或菜单栏切换**全局翻译目标语言**（统一作用于 Mac 视频字幕、手机视频字幕与手机语音输入），当识别语言与目标语言相同时自动跳过翻译。
  - 可选：自定义 OpenAI 兼容 LLM API（仅用于 Mac 本机字幕）
- **常驻不抢焦点悬浮框**
  - 透明置顶悬浮条，支持全屏空间置顶与鼠标穿透锁定；除非主动隐藏，否则始终常驻。
  - **灰字斜体草稿 + 白字定稿**，独立进程 Silero VAD 智能切句，支持自定义术语表（`原词=译词`）。
  - Mac 本机实时翻译与手机服务完全解耦；手机临时语音输入插队时，不重置本机字幕上下文与时间轴，结束后无缝恢复。
- **安卓手机免扫码零配置协同（4.3 MB，零模型、零 ADB）**
  - 同一局域网下打开 Mac 和手机 App 即可**自动发现并 TLS 加密直连**，无需扫码、无需手动输 IP、无需相机权限。
  - 待机双向状态心跳（安卓前台每 5 秒探测，Mac 超过 10 秒自动回到等待态）；推流中 3 秒 WebSocket 心跳。
  - **实时翻译**：Android 14+ 默认直接授权共享「整个屏幕」音频（Android 10–13 原生即为整个屏幕），手机与 Mac 悬浮框可同步显示字幕。
  - **微信式长按语音输入**：中间大圆形麦克风按钮，**长按说话、上滑取消、松开完成**；带 1.28s 预缓冲防吞首字，识别文本同时显示在 Mac 悬浮框、**回显到手机状态卡**，并直接写入 Mac 光标输入框（原生 `AXSelectedText` 直写 + Chrome/Electron/微信/终端临时剪贴板 `⌘V` 并恢复原剪贴板，不按回车，密码框跳过）；不在输入框内则自动复制到剪贴板。

## 安装与使用

### Mac 端（Apple Silicon · macOS 14.0+）
1. 下载 Release 中的 `SubPulse-0.9.1-arm64.dmg`，将 `SubPulse.app` 拖入「应用程序」并打开。
   - 若为本地自签名未公证构建，首次跨机打开如被拦截，请在「系统设置 → 隐私与安全性」点击「仍要打开」（或执行 `xattr -cr /Applications/SubPulse.app`）。
2. 在「模型管理」点击「下载所选模型」（默认组合约 1.73 GB），下载保存在 `~/Library/Application Support/SubPulse/Models/`。
3. **本机实时翻译**：点击菜单栏 SubPulse 图标 →「开始实时翻译」，按提示授予「录屏与系统录音」权限。
4. **手机语音输入**：在「系统设置 → 隐私与安全性 → 辅助功能」勾选 `SubPulse`，即可向光标所在输入框直接输入。
5. **手机连接**：「手机服务」默认开启并记住状态；打开手机 App 即可自动连接并使用实时翻译或语音输入（无需扫码）。

> [!NOTE]
> 免扫码模式默认允许同局域网手机连接并语音输入，建议仅在可信的家庭 Wi-Fi 下使用；公共网络下请在 Mac 设置中关闭「手机服务」。

### 安卓端（Android 10–16）
1. 安装 Release 中的 `SubPulse-0.9.0-android.apk`（安卓端无需升级，与 Mac `v0.9.1` 完全兼容）。
2. 确保手机和 Mac 连接同一局域网 Wi-Fi，打开 App 即可自动显示绿点「连接成功」。
3. 切到「实时翻译」点击开始（允许悬浮窗/录音/通知并确认共享整个屏幕），或切到「语音输入」长按中间圆形麦克风按钮说话、松开完成。

## 开发者构建

```bash
# Mac 端（需要 Apple 命令行工具、uv、rsync）
./scripts/setup_engine.sh   # 自动锁定 macOS 14.0 arm64 的 mlx 0.32.5 wheel
./scripts/build_app.sh      # 自动检测本地 "SubPulse Local Dev" 证书或回退 ad-hoc
./scripts/package_dmg.sh    # 输出 dist/SubPulse-0.9.1-arm64.dmg

# 安卓端（需要 JDK 21、Android SDK 37）
cd android && ./gradlew :app:testDebugUnitTest :app:lintDebug :app:assembleRelease
```

若配置了 `~/Library/Application Support/SubPulse/Signing/android-signing.properties`，安卓 `assembleRelease` 会自动使用固定 release keystore 签名；否则回退为 debug 签名。

## 回归测试

```bash
./scripts/test.sh
./scripts/test.sh --demo
engine/.venv/bin/python Tests/test_model_cache.py
```

诊断日志位于 `~/Library/Logs/SubPulse.log`（语音输入仅记录元数据，不记录转写正文）。
