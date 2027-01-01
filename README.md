# LanMac Pro

超轻量、零第三方运行时依赖的 **跨平台（Windows ↔ macOS）全向多机远程监控墙 & 低延迟硬件编解码远程控制软件**。  
Ultra-lightweight, native **Windows ↔ macOS** all-in-one multi-device surveillance video wall & low-latency hardware-accelerated remote desktop controller.

---

## 核心特性 (Highlights)

- **全向四通 · 单程序二合一**：一台电脑只需运行 **1 个程序**，自动同时具备「主控监控墙」与「后台被控待机」能力，完整支持 `Win ↔ Win`、`Win ↔ Mac`、`Mac ↔ Win`、`Mac ↔ Mac`。
- **多独立大屏并发操控**：支持在 2×2 / 3×3 监控墙中同时双击弹出 **多个独立大屏窗口**（可拖到不同显示器、各自独立全屏/切画质/切多屏）；点击大屏 `×` 或 `⊞ 缩回宫格` 仅将该台设备无损缩回监控墙，不中断连接也不暂停其他大屏。两端都是 5.5 起的 Mac 时，对方有几个屏幕就自动打开几个窗口。
- **极致低功耗硬件管线**：
  - **Windows**：纯原生 Win32 + Direct3D 11 + Media Foundation DXVA 硬解 + Intel QuickSync / NVENC / AMF 硬编 + DXGI Desktop Duplication，待机内存仅 **~12 MB**、空闲 **0% GPU**。
  - **macOS**：纯原生 Swift + AppKit + ScreenCaptureKit + VideoToolbox 硬件编解码 + `AVSampleBufferDisplayLayer` 零拷贝渲染。
- **桌面独立应用，无黑框终端**：
  - **Windows**：支持编译为真正单文件独立 `LanMacPro.exe`（内置高分图标 + 内置 EasyTier 组件 + Win32 Job Object 自动清理子进程，无 `.cmd`、无 `.ico`、无残留）。
  - **macOS**：一键打包生成桌面原生 `LanMac Pro.app`（带 `AppIcon.icns` 与内置 EasyTier 生命周期管理）。
- **局域网 + 公网穿透（兼容增强模式 VPN）**：局域网支持多网卡定向广播自动发现；可在应用内设置私有 EasyTier 加密组网，用配对码加入（5.2.5 起，AES-256-GCM + `no_tun` + `use_smoltcp` + 本地 SOCKS5 网关），在增强模式 VPN 环境下依然毫秒级直连。
- **全平台 v5.1 完整互联（Win ↔ Mac / Win ↔ Win / Mac ↔ Mac）**：全程端到端加密（X25519 + AES-256-GCM + 60 万次 PBKDF2-SHA256 双向 PIN 证明，密码永不明文传输），防降级记忆，断线自动重连，剪贴板文字/图片/文件双向同步，拖放文件进大窗直达对方「下载」，48 kHz Opus 远端声音同步与被控端扬声器防崩溃自动静音，**双端隐私保护屏保**（物理屏幕覆盖暗色幕布防偷窥且拦截本机键鼠篡改，远端画面不受影响，支持本机 `Ctrl+Alt+Esc` / `⌃⌥Esc` 紧急解除与断连自动撤销），**Windows & macOS 双端应用内自动更新与启动异常自动回滚**，支持 `2560 2K` 与 `原生 4K` 高清画质。
- **触控板手势（5.2 起）**：在远端大窗里捏合缩放、三指轻扫切换桌面、打开调度中心等，按被控端系统对应执行；还可查看实时性能、改走公网中继、登录 Windows 时自动打开。
- **自己的中继服务器（Mac，5.2.8 起）**：两台电脑不能直连时，改走自己服务器已有的 SSH 端口，不开放新端口，也不在上面安装程序。可以添加多台，随配对码同步到其他 Mac，连接时自动选最快的一台或手动指定，画面不低于 1920。
- **防死机与安全机制**：
  - 每台设备首次运行自动生成独立 8 位安全密码（PIN），连接过的设备会记住并显示在监控墙上，可记住对方密码（Windows 用 DPAPI 加密保存，macOS 存在当前账户的偏好设置里），修改密码立即踢掉旧会话。
  - 4 层防双向互控死机保护（拦截互控和循环控制，允许 C→A→B 这样的接力控制 + 非阻塞发送队列 + 合成输入回环熔断 + 断连自动释放修饰键/鼠标按键）。
  - 全屏模式带顶部自动隐藏科技风悬浮退出条（`⤢ 退出全屏` / `⊞ 缩回宫格` / `📌 固定`）与全局热键。

---

## 项目结构 (Repository Structure)

```text
LanMac-Pro/
├── src/
│   ├── windows/
│   │   ├── LanMacClient.cs        # Windows 原生 Win32/D3D11/DXVA 监控墙、多独立大屏与嵌入式 EasyTier 管理
│   │   ├── WinHostEngine.cs       # Windows 原生 DXGI 抓屏 + QuickSync/NVENC/AMF H.264 硬件编码被控引擎
│   │   ├── SecureLink.cs          # X25519 + AES-256-GCM 加密通道、PBKDF2 双向 PIN 验证与断线重连策略
│   │   ├── FileExchange.cs        # 剪贴板图片/文件（CF_HDROP/PNG/DIB）双向同步与拖放传文件
│   │   ├── RemoteAudio.cs         # 48 kHz Opus 远端声音编解码、WASAPI Loopback 采集与被控端防崩溃静音
│   │   ├── PrivacyShield.cs       # Windows 10 2004+ 捕获排除隐私保护屏保与物理输入拦截
│   │   ├── WinUpdater.cs          # Windows 应用内自动更新（SHA-256/版本校验、私有组网保留、崩溃自动回滚）
│   │   ├── Features.cs            # 触控板手势、实时性能、公网组网设置、公网中继与登录时自动打开
│   │   ├── MeshIdentity.cs        # 公网组网的配对码与 mesh.conf
│   │   ├── VideoMetrics.cs        # 视频耗时统计
│   │   └── tests/                 # 编译检查，以及与 macOS 代码的互通测试（需要 Docker）
│   └── macos/
│       ├── LanDeskMac.swift       # macOS 原生 AppKit/ScreenCaptureKit/VideoToolbox 二合一程序
│       ├── SecureLink.swift       # 加密握手与数据包保护
│       ├── FileExchange.swift     # 剪贴板图片、文件与拖放传送
│       ├── RemoteAudio.swift      # 远端声音采集与播放
│       ├── Reconnect.swift        # 断线重连策略
│       ├── MeshSocket.c           # 让组网的探测和打洞绕过代理的虚拟网卡
│       ├── TrackpadGestures.swift # 触控板手势的转发与还原
│       ├── AppInstall.swift       # 安装到「应用程序」、应用内更新、登录时自动打开
│       ├── build_mac_app.command  # 一键编译并安装到 /Applications/LanMac Pro.app
│       ├── release_mac.sh         # 签名打包并发布到 GitHub Releases（供 App 内更新）
│       └── start_mac_lan.command  # macOS 纯局域网模式启动脚本
├── assets/
│   ├── LanMac.ico                 # Windows 4 分辨率高分图标 (256/48/32/16)
│   ├── LanMac.png                 # macOS AppIcon 源文件 (1024x1024)
│   └── DrawIcon.swift             # 绘制图标的代码
├── licenses/                      # 随安装包附带的 EasyTier（LGPL-3.0）与 Concentus（BSD-3-Clause）许可说明
├── build_windows.ps1              # Windows 一键编译脚本（支持单文件封装 EasyTier 与私有 mesh.conf）
├── release_win.ps1                # Windows 公开版自动打包与发布脚本（生成 zip 与 latest-win.json 供应用内更新）
├── mesh.example.conf              # 公网加密组网配置模板（复制为 mesh.conf 使用，已被 .gitignore 忽略）
└── LICENSE
```

---

## 快速构建与运行 (Build & Run)

### 1. 配置公网私有组网（可选，纯局域网可跳过）
如需跨公网/跨 VPN 自动发现并加密直连多台电脑，在应用里设置即可（5.2.5 起）：点击顶栏的「公网未设置」，或菜单里的「公网组网设置…」。

1. 在第一台电脑上点「创建新组网」，复制生成的配对码。
2. 在其他电脑上粘贴这个配对码，点「加入」。

配对码相当于组网的钥匙，不要发到公开的地方。连接时仍然需要对方的 PIN。

也可以用配置文件设置：复制模板并填入你自己的随机网络名与密钥。

```bash
cp mesh.example.conf mesh.conf
# 编辑 mesh.conf，设置自定义的 network_name 和 network_secret（所有设备填写一致即可）
```
> **安全提示**：`mesh.conf` 已写入 `.gitignore`，切勿将你自己的私钥提交到公开仓库。也可以直接通过环境变量 `LANMAC_MESH_NAME` / `LANMAC_MESH_SECRET` 传入。

### 2. Windows 构建（无需安装 Visual Studio）
使用 Windows 自带 .NET Framework 4.x `csc.exe`，在 PowerShell 中执行：

```powershell
# 纯局域网 / 外置 mesh.conf 快速构建（约 430 KB，自动内嵌纯 C# Concentus Opus 音频引擎）：
.\build_windows.ps1

# 完整单文件独立版（自动下载官方 EasyTier v2.6.4 + Concentus 并内嵌进单个 LanMacPro.exe，如本地存在 mesh.conf 也会一并封装）：
.\build_windows.ps1 -BundleEasyTier

# 打包不含任何私有配置的 GitHub Release 安装包与 latest-win.json（加 -Publish 可自动上传到 Release）：
.\release_win.ps1 -NotesFile .\notes.md
```
生成的可执行文件位于 `dist\LanMacPro.exe`，直接复制到桌面双击即可运行。运行后会自动检测 GitHub Release 新版本并支持应用内一键下载更新与异常自动回滚（已内嵌私有 `mesh.conf` 的个人版在首次更新时会自动将其保留到 `%LOCALAPPDATA%\LanMac\mesh.conf`）。

### 3. macOS 构建（需要 Xcode Command Line Tools）
在 Mac 上双击或在终端执行：

```bash
chmod +x src/macos/build_mac_app.command src/macos/start_mac_lan.command
./src/macos/build_mac_app.command
```
脚本会自动编译 `LanDeskMac.swift`、下载对应架构（Apple Silicon / Intel）的官方 EasyTier、生成图标并安装到 **`/Applications/LanMac Pro.app`**，以后从启动台或「应用程序」打开即可。

> 首次在 macOS 上允许被其他电脑控制时，请在「系统设置 → 隐私与安全性」中授予 `LanMac Pro` **屏幕录制** 与 **辅助功能** 权限。

---

## 常用快捷键 (Shortcuts)

| 功能 | Windows | macOS |
|---|---|---|
| 切换全屏 / 退出全屏 | `Ctrl+Alt+F`（监控墙支持 `Esc` / `F11`） | `⌃⌥F` / `⌃⌥Esc` |
| 将当前大屏缩回监控宫格 | `Ctrl+Alt+G`（或点大屏 `×`） | `⌃⌥G`（或点大屏 `×`） |
| 收起主窗口，软件继续运行 | - | 点主窗口的关闭按钮，点程序坞图标还原 |
| 切换画质（自动 / 1920 / 1600 / 1280 / 2K / 原生） | `Ctrl+Alt+0` ~ `3` / `5` / `6` | `⌃⌥0` ~ `3` / `5` / `6` |
| 开关远端声音 / 静音对方扬声器 | `Ctrl+Alt+S` / `Ctrl+Alt+U` | 菜单栏「声音」 |
| 开启/关闭远端隐私保护屏保 | `Ctrl+Alt+P`（本机紧急解除 `Ctrl+Alt+Esc`） | `⌃⌥P`（5.6 起连接后自动开启；在被控端解除 `⌃⌥Esc`，随即锁屏，可自定义） |
| 切换远端下一块物理显示器 | `Ctrl+Alt+M` | `⌃⌥M`（两端都是 Mac 时，5.5 起每个屏幕一个窗口，此键到下一个窗口） |
| 切换远端虚拟桌面（上/下） | `Ctrl+Alt+[` / `Ctrl+Alt+]` | `⌃⌥[` / `⌃⌥]` |
| 远端调度中心 / 任务视图 | `Ctrl+Alt+↑` | `⌃⌥↑` |
| 远端 App Exposé（Windows 为显示桌面） | `Ctrl+Alt+↓` | 三指向下轻扫 |
| 游戏鼠标（锁定指针、转动视角，5.3 起，两端都是 Mac） | - | `⌃⌥L` |
| 游戏模式（60 帧和低延时优先，5.4 起，两端都是 Mac） | - | `⌃⌥Y` |
| 专业色彩 4:4:4（5.3 起，两端都是 Mac） | - | `⌃⌥C` |
| 切换远端输入法 | `Ctrl+Alt+Space` | `⌃⌥Space` |
| 强制刷新关键帧 | `Ctrl+Alt+R` | `⌃⌥R` |
| 一键复制本机密码 (PIN) | 右键顶栏 `PIN` 胶囊 | 点击顶栏 `PIN` → 复制密码 |

---

## License

LanMac Pro 自己的代码使用 MIT License，见 [LICENSE](LICENSE)。

安装包内置 [EasyTier](https://github.com/EasyTier/EasyTier) v2.6.4 的官方程序，未经修改，作为独立程序运行。它按 [LGPL-3.0](licenses/LGPL-3.0.txt) 发布，版权归其作者所有。许可说明和源代码地址见 [licenses/EasyTier.txt](licenses/EasyTier.txt)，在 macOS 的菜单「LanMac Pro → 开源许可…」和 Windows 的「布局/设备 → 开源软件许可」里也能打开。

Windows 端另可选内置纯 C# Opus 编解码库 [Concentus](https://github.com/lostromb/concentus)（BSD-3-Clause / Opus License，见 [licenses/Concentus.txt](licenses/Concentus.txt)），完全内存加载、无额外 DLL 释放。
