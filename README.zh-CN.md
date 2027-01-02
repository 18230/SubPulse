<div align="center">

<img src="docs/screenshots/icon.png" alt="SubPulse" width="84" />

# SubPulse

**面向 macOS 与 Android 的本地实时双语字幕、语音输入与剪贴板同步工具**

基于 Apple Silicon 本地 MLX 推理（`Qwen3-ASR` + `Hy-MT2`）。模型下载完成后，实时字幕与语音输入可完全离线运行。

[**下载 Mac 版**](https://subpulse.geekicool.com/download/mac) · [**下载 Android APK**](https://subpulse.geekicool.com/download/android) · [**网页版入口**](https://subpulse.geekicool.com/m/) · [**Release 页面**](https://github.com/18230/SubPulse/releases/latest) · [**官网**](https://subpulse.geekicool.com/zh-Hans/) · [**English**](README.md) · [**安装说明**](安装说明.txt)

<br />

<img src="docs/screenshots/mac-overlay.png" alt="SubPulse macOS 悬浮双语字幕条" width="820" />

</div>

---

## 核心特性

- **实时双语字幕（双行滚动 + 定格阅读）**：新句秒上屏的同时，上一句定稿退到上方淡显保留，快语速也不易漏读。电脑端**悬停**、手机端**按住**悬浮字幕条即可「已定格」暂停刷新（后台继续同步历史 / 缓冲最新句），移开或松手立即追上最新内容。
- **本地模型手动管理**：支持官方 Hugging Face 与国内镜像（`hf-mirror`）切换下载；未下载模型时悬浮条明确提示并引导前往「模型管理」。更新应用保留已下载模型。
- **电脑 & 手机语音输入**：电脑端支持任意键位自定义录制热键；手机端支持按住说话（左滑取消、右滑回车、上滑锁定免按住）。实时翻译进行时直接发起语音输入，会自动暂停翻译、完成后自动恢复（手机实时翻译期间不断连）。
- **中文纠错与翻译同步**：普通中文语音输入支持本地混元同音纠错（长句超过 90 字按标点分句打分，最多等待 3 秒，并注入开发高频词上下文）；手机端配备单次「剪贴板」与持久化「翻译」双图标切换（翻译开关与电脑双向同步）。
- **剪贴板双向同步与悬浮条增强**：电脑 ↔ 手机自动同步最新 10 条文本与图片；电脑悬浮框自动展示剪贴板内容（图片仅显示图标、长网址截断并附带 `↗` 打开完整链接按钮），右上角支持一键复制、每个图标正下方独立悬停提示，并在 **设置 → 悬浮条样式** 支持切换 `苹方` / `冬青黑体` / `圆体` / `兰亭黑`。
- **局域网免扫码安全配对**：同一 Wi-Fi 下自动发现电脑，TLS 证书指纹固定，首次连接需在电脑端核对设备编号并手动点击「允许」。无需扫码、无需 ADB、无需公网中转。

---

## 界面预览

### 电脑端（macOS）

| 模型管理 | 语音与手机 |
| :---: | :---: |
| <img src="docs/screenshots/mac-models.png" alt="macOS 模型管理" width="420" /> | <img src="docs/screenshots/mac-voice-mobile.png" alt="macOS 语音与手机" width="420" /> |
| **引擎与音频** | **悬浮条样式** |
| <img src="docs/screenshots/mac-engine.png" alt="macOS 引擎与音频" width="420" /> | <img src="docs/screenshots/mac-appearance.png" alt="macOS 悬浮条样式" width="420" /> |

<sub>注：局域网 IP 与已配对设备编号已打马赛克处理。</sub>

### 手机端（Android）

<div align="center">
<table>
  <tr>
    <td align="center"><img src="docs/screenshots/android-live.png" alt="Android 实时翻译" width="210" /><br /><sub><b>实时翻译</b></sub></td>
    <td align="center"><img src="docs/screenshots/android-voice.png" alt="Android 语音输入" width="210" /><br /><sub><b>语音输入</b></sub></td>
    <td align="center"><img src="docs/screenshots/android-voice-recording.png" alt="Android 按住说话手势滑轨" width="210" /><br /><sub><b>按住手势滑轨</b></sub></td>
    <td align="center"><img src="docs/screenshots/android-clipboard.png" alt="Android 共享剪贴板" width="210" /><br /><sub><b>共享剪贴板</b></sub></td>
  </tr>
</table>
<sub>注：局域网 IP 与私人剪贴板内容已打马赛克处理。</sub>
</div>

---

## 快速上手

### macOS（Apple Silicon，macOS 14+）

1. 下载最新 DMG，将 **SubPulse.app** 拖入「应用程序」。
   *（当前为本地自签名，未经 Apple 公证；首次打开请核对 Release 里的 SHA-256 校验值。）*
2. 打开 **模型管理**，按网络情况选择官方源或镜像源，手动下载一个语音识别模型和一个翻译模型。
3. 在菜单栏点击 **开始实时翻译**，按提示授予「录屏与系统录音」权限。
4. *（可选）* 如需语音直接输入到光标位置，请授予「辅助功能」权限。

### Android（Android 10–16）

1. 安装最新 APK，确保手机与 Mac 连接同一局域网并开启 Mac 的「手机服务」。
2. 手机会自动发现电脑，核对设备编号后在 Mac **设置 → 语音与手机** 点击 **允许**。
3. 电脑实时字幕显示在电脑，手机实时字幕显示在手机；语音输入与剪贴板双向互通。

### 网页版入口（iPhone / 任意手机浏览器）

无需装 App、无需装证书、无需扫码：与 Mac 连接同一 Wi-Fi 后打开 [**subpulse.geekicool.com/m/**](https://subpulse.geekicool.com/m/)（可「添加到主屏幕」），通过**纯局域网 WebRTC DataChannel** 直连 Mac 使用语音输入与剪贴板双向同步（无 TURN 公网中转，语音与剪贴板不经过公网服务器）。首次连接在 Mac **设置 → 语音与手机** 点「允许」即可（列表内标记 **网页**）。

在 **电脑与隐私** 中可以切换 Mac、设置剪贴板历史保留时间。浏览器默认不保存历史，清除记录只影响当前浏览器。重新连接后可能再次同步 Mac 的最近记录。双向图片传输和发送回执需要 Mac 端 v0.9.18 或更高版本。

> 完整操作与手势说明见 [安装说明.txt](安装说明.txt)。

---

<details>
<summary><b>从源码构建</b></summary>

### macOS

需要 Xcode Command Line Tools、`uv` 与 `rsync`。

```sh
./scripts/setup_engine.sh
./scripts/build_app.sh
./scripts/test.sh --mobile --routes
```

### Android

需要 JDK 21 与 Android SDK 37。

```sh
cd android
./gradlew :app:testDebugUnitTest :app:lintDebug :app:assembleRelease
```

</details>
