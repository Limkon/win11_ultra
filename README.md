# Windows 10/11 Ultra Builder

一个以 DISM 为核心的离线 Windows 映像精简脚本，支持 Windows 10 与 Windows 11 客户端映像。脚本会读取目标映像 `SOFTWARE` 注册表中的 build，自动判断系统版本并选择对应设置；无需手动切换 Win10/Win11 配置。

## 使用方法

1. 在 Windows 10/11 上以管理员身份运行 **Windows PowerShell 5.1**。
2. 进入仓库目录，执行：

   ```powershell
   Set-ExecutionPolicy Bypass -Scope Process
   .\win11_ultra_builder.ps1
   ```

3. 按提示选择精简模式、源 ISO/WIM/ESD 或已释放映像目录，以及目标映像 Index。

目标映像支持 Windows 10 build 10240 及以上、Windows 11 build 22000 及以上。Windows Server 和其他系统会在修改前被拒绝。请先备份原始映像；“极限压榨”会移除更多组件并缩减恢复/更新能力，推荐先用普通精简模式验证。

## 配套 NTLite 安全精简预设

仓库根目录提供两份基于 NTLite `pn.v1` 规范的安全预设配置（适配 Windows 11 23H2 及通用客户端母盘）：

- **`ntlite_safe_preset.xml`（全兼容标准版）**：完整保留 `Client.CBS` / `Client.Core`（现代桌面、打开方式窗口与中文输入法候选框宿主）、`Edge WebView2` 运行时、32 位 MSHTML/JScript 安装器引擎、多媒体编解码器（`MediaFoundation` / `qWave`）、`W32Time` 时间同步、原生 Zip 解压、蓝牙/摄像头/打印/远程桌面客户端（`mstsc`）、中日韩繁字体库、应用商店、`winget`、基础工具及 `SFC` / `WinRE` 故障恢复能力，并关闭 `OptimizeAppX` 以保护 `Microsoft.VCLibs` / `UI.Xaml` 共享运行库。
- **`ntlite_safe_preset2.xml`（零现代 APP 终极纯净版）**：在完整保留全部底层运行库、输入法候选框、休眠/电源驱动链路与 `AppxSupport` 框架依赖的基础上，**100% 移除所有现代 UWP/Inbox 应用（含应用商店、Windows 终端、新版记事本、新版画图、照片、计算器、截图工具、安全中心现代界面、小组件、Xbox 等一个不留）**；配合 `win11_ultra_builder.ps1` 自动将文本、图片与命令行默认接管至系统内置经典 Win32 `notepad.exe`、经典 `Windows 照片查看器` 与经典 `conhost.exe` 控制台，并彻底屏蔽游戏 `ms-gamingoverlay` 弹窗。
- **使用方法**：在 NTLite 中加载原版映像后，通过 **预设 -> 导入** 载入对应 `.xml` 执行前置精简；随后运行 `win11_ultra_builder.ps1`（亦支持直接基于官方原版 ISO 在 `[配置 2/7]` 中选择 `[2] 清空全部现代 APP`，以及在 `[配置 3/7]` 中选择 `[1] 标准内核加固` 或 `[2] 硬件虚拟化强隔离 VBS+HVCI`），自动完成无人值守注入、内核防越界加固（漏洞驱动黑名单、IOMMU-DMA 隔离、无缓固态 HMB 防掉盘、PCIe 防掉包、进程异常沙箱隔离）、硬件限制绕过、防重装锁定与经典 Win32 关联接管。

## 已装机在线内核加固与隐患自愈脚本

针对**已经安装完成**的精简版或原版 Windows 10/11 系统，仓库根目录提供独立在线加固脚本 **`win11_live_kernel_harden.ps1`**：

```powershell
Set-ExecutionPolicy Bypass -Scope Process
.\win11_live_kernel_harden.ps1
```

- **本机蓝屏与硬件体检**：自动扫描近期 `BugCheck 1001` 蓝屏记录、`WHEA-Logger` 底层硬件错误、`Minidump` 转储文件与 BIOS 虚拟化状态；
- **三档在线切换**：支持 `[1] 标准内核加固 + 旧版精简隐患全修复`（驱动黑名单拦截、IOMMU-DMA 隔离、无缓固态 HMB 安全锁、插电 PCIe 防掉包、服务进程拆分与本地崩溃沙箱、休眠/ELAM/打开方式自愈，零性能损耗）、`[2] 硬件虚拟化强隔离 (VBS + HVCI 内存完整性)` 与 `[3] 一键关闭/回退 HVCI 强隔离`。

## 源码与发布脚本

可维护模块位于 `src/`。根目录 `win11_ultra_builder.ps1` 是可直接运行的合并版，模块顺序由 `.github/workflows/` 中的工作流维护。修改模块后应同步更新合并版。
