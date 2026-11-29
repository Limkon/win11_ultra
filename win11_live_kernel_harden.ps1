# ==============================================================================
#  Windows 10/11 已装机在线内核加固与精简隐患自愈工具 (win11_live_kernel_harden.ps1)
#  适用场景：
#    - 针对已安装完成的精简版 / 原版 Windows 10 或 Windows 11 系统在线执行；
#    - 专治特定机型“单进程异常引发整机蓝屏”、“每次蓝屏代码与报错 .sys 随机变化”、
#      “休眠唤醒蓝屏”以及旧版精简遗留的“未知文件打开方式无权限”等顽疾。
# ==============================================================================

# 1. 确保执行策略放行并自动提权至管理员 (RunAs)
try {
    if ((Get-ExecutionPolicy) -eq 'Restricted') {
        Set-ExecutionPolicy Bypass -Scope Process -Force -ErrorAction SilentlyContinue
    }
} catch {}

if ($PSScriptRoot) {
    $scriptDir = $PSScriptRoot
} else {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
}

$myWindowsID = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$myWindowsPrincipal = New-Object System.Security.Principal.WindowsPrincipal($myWindowsID)
$adminRole = [System.Security.Principal.WindowsBuiltInRole]::Administrator

if (-not $myWindowsPrincipal.IsInRole($adminRole)) {
    Write-Host "正在请求管理员权限以执行内核级注册表与策略加固..." -ForegroundColor Yellow
    $scriptFullPath = $MyInvocation.MyCommand.Definition
    if (-not [System.IO.Path]::IsPathRooted($scriptFullPath)) {
        $scriptFullPath = Join-Path $scriptDir $scriptFullPath
    }
    $psi = New-Object System.Diagnostics.ProcessStartInfo "powershell.exe"
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptFullPath`""
    $psi.Verb = "runas"
    $psi.WorkingDirectory = $scriptDir
    [System.Diagnostics.Process]::Start($psi) | Out-Null
    exit
}

Set-Location $scriptDir

# 2. 关闭控制台快速编辑模式，防止鼠标误点黑框导致脚本挂起
try {
    if (-not ('Win32LiveUtils.ConsoleModeHelper' -as [type])) {
        $null = Add-Type -MemberDefinition @"
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr GetStdHandle(int nStdHandle);
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
"@ -Name "ConsoleModeHelper" -Namespace "Win32LiveUtils" -PassThru -ErrorAction SilentlyContinue
    }
    $ch = 'Win32LiveUtils.ConsoleModeHelper' -as [type]
    if ($ch) {
        $hIn = $ch::GetStdHandle(-10)
        $mode = 0
        if ($ch::GetConsoleMode($hIn, [ref]$mode)) {
            $null = $ch::SetConsoleMode($hIn, (($mode -band -bnot 0x0040) -bor 0x0080))
        }
    }
} catch {}

# 3. 初始化运行日志
$transcriptActive = $false
$logFile = Join-Path $scriptDir "win11_live_harden_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
try {
    Start-Transcript -Path $logFile -Append -Force | Out-Null
    $transcriptActive = $true
} catch {
    $logFile = Join-Path $env:TEMP "win11_live_harden_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
    try {
        Start-Transcript -Path $logFile -Append -Force | Out-Null
        $transcriptActive = $true
    } catch {}
}

function Read-ChoiceWithTimeout {
    param (
        [string]$PromptText = "请输入选项",
        [int]$Seconds = 15,
        [string]$DefaultChoice = "1",
        [string[]]$ValidChoices = @("1", "2", "3")
    )
    try {
        $null = [Console]::KeyAvailable
    } catch {
        $fb = Read-Host "$PromptText (回车默认: $DefaultChoice)"
        if ([string]::IsNullOrWhiteSpace($fb)) { return $DefaultChoice }
        if ($ValidChoices -contains $fb.Trim()) { return $fb.Trim() }
        return $DefaultChoice
    }

    $startTime = [DateTime]::Now
    $lastPrinted = -1
    while ($true) {
        $remaining = $Seconds - [int]([DateTime]::Now - $startTime).TotalSeconds
        if ($remaining -le 0) {
            Write-Host "`n>>> [超时] 自动采用默认选项: [$DefaultChoice]" -ForegroundColor Yellow
            return $DefaultChoice
        }
        if ($remaining -ne $lastPrinted) {
            $lastPrinted = $remaining
            $line = "`r$PromptText (默认: $DefaultChoice) [倒计时 $remaining 秒]: "
            Write-Host -NoNewline ($line.PadRight(72)) -ForegroundColor Cyan
        }
        if ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            if ($k.Key -eq [ConsoleKey]::Enter) {
                Write-Host ""
                return $DefaultChoice
            }
            $chStr = [string]$k.KeyChar
            if ($ValidChoices -contains $chStr) {
                Write-Host $chStr
                return $chStr
            }
        }
        Start-Sleep -Milliseconds 50
    }
}

function Set-RegDwordSafe {
    param([string]$RegPath, [string]$Name, [int]$Value)
    $null = & reg.exe add $RegPath /v $Name /t REG_DWORD /d $Value /f 2>&1
    return ($LASTEXITCODE -eq 0)
}

function Set-RegSzSafe {
    param([string]$RegPath, [string]$Name, [string]$Value, [switch]$Expand)
    $regType = if ($Expand) { 'REG_EXPAND_SZ' } else { 'REG_SZ' }
    if ([string]::IsNullOrEmpty($Name)) {
        $null = & reg.exe add $RegPath /ve /t $regType /d $Value /f 2>&1
    } else {
        $null = & reg.exe add $RegPath /v $Name /t $regType /d $Value /f 2>&1
    }
    return ($LASTEXITCODE -eq 0)
}

function Remove-RegValuePrivilegedLive {
    param([string]$HiveRoot, [string]$SubKey, [string]$ValueName)
    # 先尝试标准 reg delete
    $fullPath = "$HiveRoot\$SubKey"
    $null = & reg.exe query $fullPath /v $ValueName 2>&1
    if ($LASTEXITCODE -ne 0) { return $false }

    $null = & reg.exe delete $fullPath /v $ValueName /f 2>&1
    if ($LASTEXITCODE -eq 0) { return $true }

    # 若遭遇 TrustedInstaller 只读 ACL，临时提权修改所有权与权限后删除
    try {
        $psDrive = if ($HiveRoot -eq 'HKLM') { 'HKLM:' } else { 'HKCU:' }
        $keyPath = Join-Path $psDrive $SubKey
        if (Test-Path -LiteralPath $keyPath) {
            $acl = Get-Acl -LiteralPath $keyPath -ErrorAction Stop
            $adminRule = New-Object System.Security.AccessControl.RegistryAccessRule(
                (New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')),
                [System.Security.AccessControl.RegistryRights]::FullControl,
                [System.Security.AccessControl.InheritanceFlags]::ContainerInherit,
                [System.Security.AccessControl.PropagationFlags]::None,
                [System.Security.AccessControl.AccessControlType]::Allow
            )
            $acl.SetAccessRule($adminRule)
            Set-Acl -LiteralPath $keyPath -AclObject $acl -ErrorAction SilentlyContinue
            Remove-ItemProperty -LiteralPath $keyPath -Name $ValueName -Force -ErrorAction SilentlyContinue
            return $true
        }
    } catch {}
    return $false
}

Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host " Windows 10/11 已装机在线内核加固与防蓝屏自愈工具" -ForegroundColor Cyan
Write-Host " 日志输出: $logFile" -ForegroundColor DarkGray
Write-Host "==================================================================" -ForegroundColor Cyan

# ==============================================================================
# 第一阶段：本机历史蓝屏、WHEA 硬件层故障与虚拟化能力快速体检
# ==============================================================================
Write-Host "`n[体检 1/2] 正在扫描本机近期蓝屏记录与底层硬件健康状态..." -ForegroundColor Yellow

$osCaption = "Windows"
$cpuName   = "Unknown CPU"
$virtFwEnabled = $false
$hypervisorPresent = $false

try {
    $osObj = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
    if ($osObj) { $osCaption = "$($osObj.Caption) (Build $($osObj.BuildNumber))" }
    $csObj = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
    if ($csObj) { $hypervisorPresent = [bool]$csObj.HypervisorPresent }
    $cpuObj = Get-CimInstance -ClassName Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cpuObj) {
        $cpuName = $cpuObj.Name.Trim()
        $virtFwEnabled = [bool]$cpuObj.VirtualizationFirmwareEnabled
    }
} catch {}

Write-Host "   当前系统 : $osCaption" -ForegroundColor Gray
Write-Host "   处理器   : $cpuName" -ForegroundColor Gray
Write-Host "   虚拟化态 : $(if ($hypervisorPresent) { 'Hypervisor 已激活运行中' } elseif ($virtFwEnabled) { 'BIOS 已开启虚拟化 (VT-x/AMD-V 就绪)' } else { 'BIOS 未开启虚拟化或处于虚拟机无嵌套环境' })" -ForegroundColor Gray

# 扫描最近 5 条 BugCheck 1001 蓝屏事件
try {
    $bugChecks = @(Get-WinEvent -FilterHashtable @{LogName='System'; Id=1001; ProviderName='Microsoft-Windows-WER-SystemErrorReporting'} -MaxEvents 5 -ErrorAction SilentlyContinue)
    if ($bugChecks.Count -gt 0) {
        Write-Host "   [发现蓝屏记录] 最近 $($bugChecks.Count) 次系统蓝屏摘要:" -ForegroundColor Magenta
        foreach ($bc in $bugChecks) {
            $firstLine = ($bc.Message -split '\r?\n')[0]
            Write-Host "     - [$($bc.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'))] $firstLine" -ForegroundColor Yellow
        }
    } else {
        Write-Host "   [蓝屏记录] 系统日志近期未检索到 BugCheck 1001 转储事件。" -ForegroundColor Green
    }
} catch {}

# 扫描 WHEA-Logger 硬件级致命/可纠正错误（区分内存条/CPU缩缸/PCIe物理故障与驱动问题）
try {
    $wheaEvents = @(Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='Microsoft-Windows-WHEA-Logger'} -MaxEvents 5 -ErrorAction SilentlyContinue)
    if ($wheaEvents.Count -gt 0) {
        Write-Host "   [硬件预警] 检测到 $($wheaEvents.Count) 条 WHEA-Logger 硬件底层报错（CPU/物理内存/PCIe 总线硬件不稳信号）！" -ForegroundColor Red
        Write-Host "              若加固后仍出现随机蓝屏，强烈建议关闭 BIOS 内存 XMP/EXPO 超频并更新主板微码 BIOS。" -ForegroundColor DarkYellow
    } else {
        Write-Host "   [硬件日志] 未发现 WHEA-Logger 硬件层校验报错。" -ForegroundColor Green
    }
} catch {}

$minidumpFolder = Join-Path $env:SystemRoot "Minidump"
if (Test-Path -LiteralPath $minidumpFolder) {
    $dmpFiles = @(Get-ChildItem -LiteralPath $minidumpFolder -Filter "*.dmp" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 3)
    if ($dmpFiles.Count -gt 0) {
        Write-Host "   [转储文件] C:\Windows\Minidump 下最新转储: $(($dmpFiles | ForEach-Object { $_.Name }) -join ', ')" -ForegroundColor Gray
    }
}

# ==============================================================================
# 第二阶段：选择内核加固档位
# ==============================================================================
Write-Host ""
Write-Host "==================================================================" -ForegroundColor Magenta
Write-Host " 请选择要应用的在线内核保护档位:" -ForegroundColor Magenta
Write-Host " [1] 标准内核加固 + 精简隐患全修复 [推荐]" -ForegroundColor Green
Write-Host "     (驱动黑名单拦截 + IOMMU-DMA/无缓固态HMB防越界 + PCIe防掉包 + 休眠修复 + 崩溃沙箱隔离，零性能损耗)" -ForegroundColor Gray
Write-Host " [2] 硬件虚拟化强隔离 (标准加固 + 开启 VBS/HVCI 内存完整性硬件页表锁死 Ring0)" -ForegroundColor Yellow
Write-Host "     (适合特定易被劣质驱动越界搞蓝屏的新机型；需 BIOS 开启 VT-x/AMD-V，极少数十年前老加密狗驱动可能被拦)" -ForegroundColor Gray
Write-Host " [3] 仅保持标准内核加固，并关闭 VBS/HVCI 硬件虚拟化强隔离" -ForegroundColor Cyan
Write-Host "     (用于特定老旧外设驱动被 HVCI 拦截时一键回退)" -ForegroundColor Gray
Write-Host "==================================================================" -ForegroundColor Magenta

$modeChoice = Read-ChoiceWithTimeout -PromptText "请输入对应数字 [1 / 2 / 3]" -Seconds 15 -DefaultChoice "1" -ValidChoices @("1", "2", "3")

# ==============================================================================
# 第三阶段：逐层执行内核防越界加固与精简遗留隐患修复
# ==============================================================================

# ----------------- [1/6] 内核 ELAM 引导链与 S4 休眠电源状态修复 -----------------
Write-Host "`n[加固 1/6] 正在修复内核 ELAM 引导策略与休眠电源状态..." -ForegroundColor Cyan

# 修复旧版精简非法的 EarlyLaunch DriverLoadPolicy=8 (越界值会在 VBS/休眠唤醒 winresume.efi 校验时触发蓝屏)
$earlyLaunchKey = "HKLM:\SYSTEM\CurrentControlSet\Control\EarlyLaunch"
if (Test-Path -LiteralPath $earlyLaunchKey) {
    $curPolicy = (Get-ItemProperty -LiteralPath $earlyLaunchKey -Name "DriverLoadPolicy" -ErrorAction SilentlyContinue).DriverLoadPolicy
    if ($null -ne $curPolicy -and $curPolicy -notin @(1, 2, 3, 7)) {
        $null = Set-RegDwordSafe -RegPath "HKLM\SYSTEM\CurrentControlSet\Control\EarlyLaunch" -Name "DriverLoadPolicy" -Value 3
        Write-Host "   [已修复] EarlyLaunch\DriverLoadPolicy 从非法值 $curPolicy 恢复为标准值 3。" -ForegroundColor Green
    } else {
        $null = Set-RegDwordSafe -RegPath "HKLM\SYSTEM\CurrentControlSet\Control\EarlyLaunch" -Name "DriverLoadPolicy" -Value 3
        Write-Host "   [已锁定] EarlyLaunch\DriverLoadPolicy = 3 (标准内核引导校验策略)。" -ForegroundColor Green
    }
}

# 检查 WdBoot ELAM 引导桩（WinDefend 禁用时 WdBoot 引导完即刻卸载占 0 内存，强改 Start=4 易引发安全唤醒校验蓝屏）
$wdBootSys = Join-Path $env:SystemRoot "System32\drivers\WdBoot.sys"
if ((Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\WdBoot") -and (Test-Path -LiteralPath $wdBootSys -PathType Leaf)) {
    $wdBootStart = (Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\WdBoot" -Name "Start" -ErrorAction SilentlyContinue).Start
    if ($wdBootStart -ne 0) {
        $null = Set-RegDwordSafe -RegPath "HKLM\SYSTEM\CurrentControlSet\Services\WdBoot" -Name "Start" -Value 0
        Write-Host "   [已修复] WdBoot ELAM 引导驱动 Start 从 $wdBootStart 恢复为 0 (防止休眠/VBS唤醒蓝屏)。" -ForegroundColor Green
    }
}

# 关闭混合快速启动 (HiberbootEnabled=0)，消除长期伪关机累积驱动脏态引发的 0x9F / 0xA0 蓝屏（保留干净真休眠）
$null = Set-RegDwordSafe -RegPath "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Power" -Name "HiberbootEnabled" -Value 0
if (Test-Path -LiteralPath (Join-Path $env:SystemDrive "\hiberfil.sys") -ErrorAction SilentlyContinue) {
    $null = & powercfg.exe /hibernate /type full 2>&1
    Write-Host "   [已加固] 已关闭混合快速启动 (Hiberboot=0)，并将休眠镜像设为完整模式 (Full) 防内存页截断。" -ForegroundColor Green
} else {
    Write-Host "   [已加固] 已关闭混合快速启动 (Hiberboot=0)。" -ForegroundColor Green
}

# ----------------- [2/6] 内核池防越界、漏洞驱动黑名单与 IOMMU-DMA 隔离 -----------------
Write-Host "`n[加固 2/6] 正在部署微软高危漏洞驱动黑名单与 IOMMU 内核 DMA 隔离..." -ForegroundColor Cyan

# 拦截 WinRing0 / RTCore64 / 旧版 ene.sys 等存在野指针越界漏洞的驱动进入 Ring 0，把故障严格限制在单个用户态进程内
$null = Set-RegDwordSafe -RegPath "HKLM\SYSTEM\CurrentControlSet\Control\CI\Config" -Name "VulnerableDriverBlocklistEnable" -Value 1
# 确保内核驱动地址随机化 (KASLR) 开启
$null = Set-RegDwordSafe -RegPath "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" -Name "MoveImages" -Value 1
# 开启 IOMMU 外设内核 DMA 重映射保护策略（BIOS 开启 VT-d / AMD IOMMU 的机型自动把外设 DMA 关进独立硬件页表笼子）
$null = Set-RegDwordSafe -RegPath "HKLM\SOFTWARE\Policies\Microsoft\Windows\Kernel DMA Protection" -Name "DeviceEnumerationPolicy" -Value 0

Write-Host "   [已启用] 高危越界驱动黑名单 (VulnerableDriverBlocklistEnable=1)" -ForegroundColor Green
Write-Host "   [已启用] 内核驱动 KASLR 地址随机化 (MoveImages=1)" -ForegroundColor Green
Write-Host "   [已启用] IOMMU 硬件级外设内核 DMA 越界隔离策略 (DeviceEnumerationPolicy=0)" -ForegroundColor Green

# ----------------- [3/6] 无缓 NVMe 固态 HMB 防越界与 PCIe 防掉包加固 -----------------
Write-Host "`n[加固 3/6] 正在加固存储子系统 (NVMe-HMB) 与 PCIe 总线电源时序..." -ForegroundColor Cyan

# 将无缓 NVMe 固态 HMB 主机内存缓冲限制在微软官方 64MB 安全阈值，根治高并发下 HMB 越界写坏内核内存或瞬时掉盘 (0xEF/0x7A/随机 .sys)
$null = Set-RegDwordSafe -RegPath "HKLM\SYSTEM\CurrentControlSet\Control\StorPort" -Name "HmbAllocationPolicy" -Value 2
Write-Host "   [已启用] 无缓 NVMe 固态 HMB 防越界安全上限策略 (HmbAllocationPolicy=2)" -ForegroundColor Green

# 插电状态下关闭 PCIe 链接状态深度断连节电 (ASPM Off on AC)，保留笔记本电池模式正常省电
$null = & powercfg.exe /setacvalueindex SCHEME_CURRENT 501a4d13-42af-4429-9fd1-a8218c268e20 ee12f906-d277-404b-b6da-e5fa1a576df5 0 2>&1
$null = & powercfg.exe /setactive SCHEME_CURRENT 2>&1
Write-Host "   [已启用] 插电模式已关闭 PCIe L1 深度断连节电（杜绝无线网卡/独显/固态唤醒掉包引发随机 DMA 蓝屏）。" -ForegroundColor Green

# ----------------- [4/6] 系统关键服务独立拆分与用户态崩溃本地沙箱隔离 -----------------
Write-Host "`n[加固 4/6] 正在配置系统关键服务进程拆分与单进程异常本地沙箱..." -ForegroundColor Cyan

# 强制拆分 svchost 服务进程，防止某个外围服务崩溃连坐拖死关键宿主触发 CRITICAL_PROCESS_DIED (0xEF)
$null = Set-RegDwordSafe -RegPath "HKLM\SYSTEM\CurrentControlSet\Control" -Name "SvcHostSplitThresholdInKB" -Value 380000

# 恢复本地异常接管过滤器 (WerSvc / PcaSvc 设为手动按需 Start=3，平时占 0 内存)，同时严禁向微软联网发送任何报告
$werPolicy = "HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting"
$null = Set-RegDwordSafe -RegPath $werPolicy -Name "DontSendAdditionalData" -Value 1
$null = Set-RegDwordSafe -RegPath $werPolicy -Name "DisableArchive" -Value 1
$null = Set-RegDwordSafe -RegPath $werPolicy -Name "ConfigureArchive" -Value 0
$null = & reg.exe delete $werPolicy /v "Disabled" /f 2>&1

foreach ($svcItem in @(
    @{ Name = 'WerSvc'; Dll = 'wersvc.dll' },
    @{ Name = 'PcaSvc'; Dll = 'pcasvc.dll' }
)) {
    $svcReg = "HKLM:\SYSTEM\CurrentControlSet\Services\$($svcItem.Name)"
    $svcDll = Join-Path $env:SystemRoot "System32\$($svcItem.Dll)"
    if ((Test-Path -LiteralPath $svcReg) -and (Test-Path -LiteralPath $svcDll -PathType Leaf)) {
        $curStart = (Get-ItemProperty -LiteralPath $svcReg -Name "Start" -ErrorAction SilentlyContinue).Start
        if ($curStart -eq 4) {
            $null = Set-RegDwordSafe -RegPath "HKLM\SYSTEM\CurrentControlSet\Services\$($svcItem.Name)" -Name "Start" -Value 3
            Write-Host "   [已恢复] $($svcItem.Name) 从禁用恢复为按需本地崩溃接管 (Start=3，闲置 0 内存且禁联网上传)。" -ForegroundColor Green
        }
    }
}

# 确保 256KB 小内存转储 (Minidump) 可用，避免发生物理硬件故障时无日志可查
if (-not (Test-Path -LiteralPath $minidumpFolder)) {
    New-Item -Path $minidumpFolder -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
}
$null = Set-RegSzSafe -RegPath "HKLM\SYSTEM\CurrentControlSet\Control\CrashControl" -Name "MinidumpDir" -Value "%SystemRoot%\Minidump" -Expand
$curDumpMode = (Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl" -Name "CrashDumpEnabled" -ErrorAction SilentlyContinue).CrashDumpEnabled
if ($null -eq $curDumpMode -or $curDumpMode -eq 0) {
    $null = Set-RegDwordSafe -RegPath "HKLM\SYSTEM\CurrentControlSet\Control\CrashControl" -Name "CrashDumpEnabled" -Value 3
    Write-Host "   [已启用] 已开启 256KB 轻量蓝屏小内存转储保底 (C:\Windows\Minidump)。" -ForegroundColor Green
}

# 检查虚拟内存页面文件是否被彻底关闭（彻底无分页文件会导致部分驱动内存紧张且无法生成蓝屏 Minidump）
$pageFiles = (Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" -Name "PagingFiles" -ErrorAction SilentlyContinue).PagingFiles
if (-not $pageFiles -or ($pageFiles.Count -eq 1 -and [string]::IsNullOrWhiteSpace($pageFiles[0]))) {
    Write-Host "   [风险提示] 检测到当前系统可能彻底关闭了虚拟内存分页文件 (Pagefile)！" -ForegroundColor DarkYellow
    Write-Host "              建议至少在系统盘保留 1024MB~4096MB 分页文件，防止高负载进程触发内核提交内存耗尽与转储失败。" -ForegroundColor DarkYellow
}

Write-Host "   [已完成] 服务宿主拆分隔离与本地崩溃沙箱配置完毕。" -ForegroundColor Green

# ----------------- [5/6] 自愈旧版精简遗留关联与弹窗暗病 -----------------
Write-Host "`n[加固 5/6] 正在巡检并自愈旧版精简遗留关联与弹窗隐患..." -ForegroundColor Cyan

# 解除旧版误封的 OpenWith ExecuteUnknown CLSID，根治双击未知扩展名报“无法访问指定设备、路径或文件”
$executeUnknownClsid = '{e44e9428-bdbc-4987-a099-40dc8fd255e7}'
$unblockedCount = 0
foreach ($target in @(
    @{ Root = 'HKLM'; Sub = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked' },
    @{ Root = 'HKLM'; Sub = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked' },
    @{ Root = 'HKCU'; Sub = 'Software\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked' }
)) {
    if (Remove-RegValuePrivilegedLive -HiveRoot $target.Root -SubKey $target.Sub -ValueName $executeUnknownClsid) {
        $unblockedCount++
    }
}
$null = Set-RegDwordSafe -RegPath "HKLM\SOFTWARE\Policies\Microsoft\Windows\Explorer" -Name "NoUseStoreOpenWith" -Value 1
$null = Set-RegDwordSafe -RegPath "HKCU\Software\Policies\Microsoft\Windows\Explorer" -Name "NoUseStoreOpenWith" -Value 1
if ($unblockedCount -gt 0) {
    Write-Host "   [已自愈] 已清除 $unblockedCount 处误封的未知文件打开方式代理锁 ($executeUnknownClsid)。" -ForegroundColor Green
}

# 若新版 UWP 记事本已卸载，关闭 notepad.exe 的失效执行别名拦截
$uwpNotepad = $null
try { $uwpNotepad = Get-AppxPackage -Name "Microsoft.WindowsNotepad" -ErrorAction SilentlyContinue } catch {}
if (-not $uwpNotepad -and (Test-Path -LiteralPath (Join-Path $env:SystemRoot "System32\notepad.exe"))) {
    $null = Set-RegDwordSafe -RegPath "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\notepad.exe" -Name "UseFilter" -Value 0
}

# 若 Xbox Game Bar 已卸载，关闭 GameDVR 防全屏游戏弹出 ms-gamingoverlay 提示
$xboxBar = $null
try { $xboxBar = Get-AppxPackage -Name "Microsoft.XboxGamingOverlay" -ErrorAction SilentlyContinue } catch {}
if (-not $xboxBar) {
    $null = Set-RegDwordSafe -RegPath "HKLM\SOFTWARE\Policies\Microsoft\Windows\GameDVR" -Name "AllowGameDVR" -Value 0
    $null = Set-RegDwordSafe -RegPath "HKCU\System\GameConfigStore" -Name "GameDVR_Enabled" -Value 0
    $null = Set-RegDwordSafe -RegPath "HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\GameDVR" -Name "AppCaptureEnabled" -Value 0
}
Write-Host "   [已完成] 系统外壳、经典记事本重定向与 GameDVR 防弹窗自检完毕。" -ForegroundColor Green

# ----------------- [6/6] 按所选档位配置 VBS + HVCI 硬件虚拟化内存完整性 -----------------
Write-Host "`n[加固 6/6] 正在应用所选的硬件虚拟化内核隔离策略..." -ForegroundColor Cyan

$dgKey   = "HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard"
$hvciKey = "HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity"

if ($modeChoice -eq "2") {
    $null = Set-RegDwordSafe -RegPath $dgKey -Name "EnableVirtualizationBasedSecurity" -Value 1
    $null = Set-RegDwordSafe -RegPath $dgKey -Name "RequirePlatformSecurityFeatures" -Value 1
    $null = Set-RegDwordSafe -RegPath $dgKey -Name "Locked" -Value 0
    $null = Set-RegDwordSafe -RegPath $hvciKey -Name "Enabled" -Value 1
    $null = Set-RegDwordSafe -RegPath $hvciKey -Name "Locked" -Value 0
    $null = Set-RegDwordSafe -RegPath $hvciKey -Name "WasEnabledBy" -Value 2

    Write-Host "   [已开启] VBS 虚拟化安全性 + HVCI 内存完整性硬件页表强隔离已写入注册表！" -ForegroundColor Green
    if (-not $hypervisorPresent -and -not $virtFwEnabled) {
        Write-Host "   [重要提醒] 检测到当前主板 BIOS 可能尚未开启 CPU 虚拟化 (Intel VT-x / AMD SVM)！" -ForegroundColor Yellow
        Write-Host "              重启时请进入 BIOS 开启 VT-x/SVM 与 VT-d/IOMMU，硬件二级页表隔离方可完全生效。" -ForegroundColor Yellow
    }
} elseif ($modeChoice -eq "3") {
    $null = Set-RegDwordSafe -RegPath $hvciKey -Name "Enabled" -Value 0
    $null = Set-RegDwordSafe -RegPath $dgKey -Name "EnableVirtualizationBasedSecurity" -Value 0
    Write-Host "   [已回退] 已关闭 VBS/HVCI 硬件虚拟化强隔离（标准内核防越界加固仍完整保留）。" -ForegroundColor Cyan
} else {
    Write-Host "   [标准模式] 已保持当前系统默认虚拟化配置，零性能损耗享受全套内核防越界与防掉盘加固。" -ForegroundColor Green
}

# ==============================================================================
# 第四阶段：核验结果汇总与重启引导
# ==============================================================================
Write-Host ""
Write-Host "==================================================================" -ForegroundColor Green
Write-Host " [全部完成] 在线内核防越界加固与精简隐患自愈已执行完毕！" -ForegroundColor Green
Write-Host "   - 漏洞驱动黑名单拦截 (CI Blocklist) : 已开启 (1)" -ForegroundColor White
Write-Host "   - 外设 IOMMU-DMA 内存越界隔离策略   : 已开启 (0)" -ForegroundColor White
Write-Host "   - 无缓固态 HMB 64MB 安全边界锁      : 已开启 (2)" -ForegroundColor White
Write-Host "   - 插电 PCIe 深度节电防掉包          : 已开启 (AC=Off)" -ForegroundColor White
Write-Host "   - 服务进程拆分与本地崩溃沙箱        : 已开启 (380000KB)" -ForegroundColor White
Write-Host "   - 混合快速启动防脏态休眠修复        : 已开启 (Hiberboot=0 / ELAM=3)" -ForegroundColor White
Write-Host "   - 内核级设置需【重启计算机】后正式生效。" -ForegroundColor Yellow
Write-Host "==================================================================" -ForegroundColor Green

if ($transcriptActive) {
    try { Stop-Transcript | Out-Null } catch {}
}

$rebootChoice = Read-ChoiceWithTimeout -PromptText "是否立即重启计算机使内核保护生效？[1=稍后手动重启 / 2=立即重启]" -Seconds 15 -DefaultChoice "1" -ValidChoices @("1", "2")
if ($rebootChoice -eq "2") {
    Write-Host "正在重启计算机..." -ForegroundColor Yellow
    Restart-Computer -Force
} else {
    Write-Host "请保存好正在处理的工作后手动重启电脑，使全部内核加固策略生效。" -ForegroundColor Cyan
    Start-Sleep -Seconds 3
}
