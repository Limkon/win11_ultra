# ==============================================================================
#  Windows 10/11 Builder - [模块 1/11] 环境初始化与模式配置 (src/00-Header-Init.ps1)
#  [企业级重构]：全局交互五合一集中前置 + 倒计时防挂起 + 全流程静默流水线
#  [新增] 源文件获取方式增加 [3] 映像文件夹（已释放好的文件夹 → 原地精简，
#         不挂载、不导出 WIM、不打包 ISO，结果原地保留）
# ==============================================================================

# ----------------- 全局特性静态开关 (作为交互默认值来源) -----------------
# 是否移除全部现代 UWP/Inbox APP（含商店、终端、新版记事本等一个不留；默认 $false，交互中可选）
$global:removeAllAppx = $false
# 是否额外强制启用硬件虚拟化强隔离 (VBS + HVCI 内存完整性页表保护；默认 $false 采用零损耗标准内核加固)
$global:enableStrictHvci = $false
# 是否将最终映像转换为 ESD 极限压缩格式 (默认 $false 关闭，交互中可临时开启)
$global:enableEsdConversion = $false
# ------------------------------------------------------------------------

# 1. 确保正确的执行策略
if ((Get-ExecutionPolicy) -eq 'Restricted') {
    Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Confirm:$false
}

# 2. 锁定真实脚本目录
if ($PSScriptRoot) {
    $scriptDir = $PSScriptRoot
} else {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
}
Set-Location $scriptDir

# 3. 检查并强制以管理员身份运行
$adminSID = New-Object System.Security.Principal.SecurityIdentifier("S-1-5-32-544")
$adminGroup = $adminSID.Translate([System.Security.Principal.NTAccount])
$myWindowsID = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$myWindowsPrincipal = New-Object System.Security.Principal.WindowsPrincipal($myWindowsID)
$adminRole = [System.Security.Principal.WindowsBuiltInRole]::Administrator

if (-not $myWindowsPrincipal.IsInRole($adminRole)) {
    Write-Host "正在提升管理员权限..." -ForegroundColor Yellow
    $scriptFullPath = $MyInvocation.MyCommand.Definition
    if (-not [System.IO.Path]::IsPathRooted($scriptFullPath)) {
        $scriptFullPath = Join-Path $scriptDir $scriptFullPath
    }
    $newProcess = New-Object System.Diagnostics.ProcessStartInfo "PowerShell"
    $newProcess.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptFullPath`""
    $newProcess.Verb = "runas"
    $newProcess.WorkingDirectory = $scriptDir
    [System.Diagnostics.Process]::Start($newProcess)
    exit
}

# 4. 内核级关闭控制台快速编辑模式 (防误触黑框导致线程挂起)
try {
    if (-not ('Win32Utils.Win32ConsoleHelper' -as [type])) {
        $null = Add-Type -MemberDefinition @"
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr GetStdHandle(int nStdHandle);
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
"@ -Name "Win32ConsoleHelper" -Namespace "Win32Utils" -PassThru -ErrorAction SilentlyContinue
    }
    $consoleHelper = 'Win32Utils.Win32ConsoleHelper' -as [type]
    if ($consoleHelper) {
        $stdInHandle = $consoleHelper::GetStdHandle(-10) # STD_INPUT_HANDLE
        $consoleMode = 0
        if ($consoleHelper::GetConsoleMode($stdInHandle, [ref]$consoleMode)) {
            $newMode = ($consoleMode -band -bnot 0x0040) -bor 0x0080
            $null = $consoleHelper::SetConsoleMode($stdInHandle, $newMode)
        }
    }
} catch {}

# 5. 开启全程双重日志 (失败时设状态标志并 fallback 到 TEMP)
$global:transcriptActive = $false
$logFile = Join-Path -Path $scriptDir -ChildPath "windows_ultra_build_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
try {
    Start-Transcript -Path $logFile -Append -Force
    $global:transcriptActive = $true
} catch {
    $fallbackLog = Join-Path $env:TEMP "windows_ultra_build_fallback_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
    Write-Host "日志初始化失败: $_" -ForegroundColor Red
    Write-Host "已回退到临时日志: $fallbackLog" -ForegroundColor Yellow
    $logFile = $fallbackLog
    try {
        Start-Transcript -Path $logFile -Append -Force
        $global:transcriptActive = $true
    } catch {
        Write-Host "[警告] 临时日志亦初始化失败，后续输出仅显示在控制台。" -ForegroundColor Red
    }
}

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Windows 10/11 Builder (自动识别·模块化精简) " -ForegroundColor Cyan
Write-Host " 日志文件: $logFile" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# ----------------- 6. 前置倒计时交互引擎函数 -----------------
function Read-ChoiceWithTimeout {
    param (
        [string]$PromptText = "请输入选项",
        [int]$Seconds = 15,
        [string]$DefaultChoice = "1"
    )

    try {
        $null = [Console]::KeyAvailable
    } catch {
        $fallback = Read-Host "$PromptText (回车默认: $DefaultChoice)"
        if ([string]::IsNullOrWhiteSpace($fallback)) { return $DefaultChoice }
        return $fallback.Trim()
    }

    $startTime = [DateTime]::Now
    $lastPrinted = -1

    while ($true) {
        $remaining = $Seconds - [int]([DateTime]::Now - $startTime).TotalSeconds
        if ($remaining -le 0) {
            Write-Host "`n>>> [超时] 倒计时结束，自动采用默认项: [$DefaultChoice]" -ForegroundColor Yellow
            return $DefaultChoice
        }

        if ($remaining -ne $lastPrinted) {
            $lastPrinted = $remaining
            $statusLine = "`r$PromptText (默认: $DefaultChoice) [倒计时 $remaining 秒]: "
            Write-Host -NoNewline ($statusLine.PadRight(70)) -ForegroundColor Cyan
        }

        if ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq [ConsoleKey]::Enter) {
                Write-Host ""
                return $DefaultChoice
            } elseif ($key.KeyChar -ge 49 -and $key.KeyChar -le 57) {
                Write-Host $key.KeyChar
                return ([string]$key.KeyChar)
            }
        }
        Start-Sleep -Milliseconds 50
    }
}

function Read-StringWithTimeout {
    param (
        [string]$Prompt = "请输入自定义用户名",
        [int]$Seconds = 15,
        [string]$Default = "Admin"
    )

    try {
        $null = [Console]::KeyAvailable
    } catch {
        $fallback = Read-Host "$Prompt (回车默认: $Default)"
        if ([string]::IsNullOrWhiteSpace($fallback)) { return @{ TimedOut = $false; Value = $Default } }
        return @{ TimedOut = $false; Value = $fallback.Trim() }
    }

    $inputStr = New-Object System.Text.StringBuilder
    $startTime = [DateTime]::Now
    $lastPrinted = -1

    while ($true) {
        $remaining = $Seconds - [int]([DateTime]::Now - $startTime).TotalSeconds
        if ($remaining -le 0 -and $inputStr.Length -eq 0) {
            Write-Host "`n>>> [超时] 未输入，已自动采用默认用户名: $Default (密码自动留空)" -ForegroundColor Yellow
            return @{ TimedOut = $true; Value = $Default }
        }

        if ($inputStr.Length -eq 0 -and $remaining -ne $lastPrinted) {
            $lastPrinted = $remaining
            $statusLine = "`r$Prompt (默认: $Default) [剩余 $remaining 秒]: "
            Write-Host -NoNewline ($statusLine.PadRight(70)) -ForegroundColor Cyan
        }

        if ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq [ConsoleKey]::Enter) {
                Write-Host ""
                $finalText = $inputStr.ToString().Trim()
                if ([string]::IsNullOrWhiteSpace($finalText)) {
                    return @{ TimedOut = $false; Value = $Default }
                }
                return @{ TimedOut = $false; Value = $finalText }
            }
            elseif ($key.Key -eq [ConsoleKey]::Backspace) {
                if ($inputStr.Length -gt 0) {
                    $inputStr.Remove($inputStr.Length - 1, 1) | Out-Null
                    Write-Host -NoNewline "`b `b"
                }
            }
            elseif ($key.KeyChar -ge 32) {
                if ($inputStr.Length -eq 0) {
                    Write-Host -NoNewline ("`r" + (" " * 75) + "`r")
                    Write-Host -NoNewline "${Prompt}: " -ForegroundColor Cyan
                }
                $inputStr.Append($key.KeyChar) | Out-Null
                Write-Host -NoNewline $key.KeyChar
            }
        }
        Start-Sleep -Milliseconds 50
    }
}

# ----------------- 7. 前置配置 1/7：选择精简制作模式 -----------------
Write-Host ""
Write-Host "==========================================================" -ForegroundColor Magenta
Write-Host " [配置 1/7] 请选择精简制作模式 (Trim Mode):" -ForegroundColor Magenta
Write-Host " [1] 普通精简 (推荐: 极速流畅、稳定平衡、保留组件服务架构)" -ForegroundColor Green
Write-Host " [2] 极限压榨 (全版本自适应 WinSxS 瘦身 + 注册表物理抹杀服务)" -ForegroundColor Red
Write-Host "==========================================================" -ForegroundColor Magenta

$trimChoice = Read-ChoiceWithTimeout -PromptText "请输入对应数字 [1 或 2]" -Seconds 15 -DefaultChoice "1"
if ($trimChoice -eq "2") {
    $global:trimMode = "2"
    Write-Host ">>> 已确认: [2] 极限压榨模式" -ForegroundColor Red
} else {
    $global:trimMode = "1"
    Write-Host ">>> 已确认: [1] 普通精简模式" -ForegroundColor Green
}

# ----------------- 7.5 前置配置 2/7：选择现代应用 (AppX/UWP) 清理范围 -----------------
Write-Host ""
Write-Host "==========================================================" -ForegroundColor Magenta
Write-Host " [配置 2/7] 请选择预装现代应用 (AppX/UWP) 清理策略:" -ForegroundColor Magenta
Write-Host " [1] 仅卸载推广与流氓应用 (保留商店 / 终端 / 计算器 / 照片 / 截图工具)" -ForegroundColor Green
Write-Host " [2] 清空全部现代 APP (移除商店、终端、新版记事本等新应用一个不留，自动启用经典记事本与照片查看器)" -ForegroundColor Yellow
Write-Host "==========================================================" -ForegroundColor Magenta

$appxDefaultChoice = if ($global:removeAllAppx) { "2" } else { "1" }
$appxChoice = Read-ChoiceWithTimeout -PromptText "请输入对应数字 [1 或 2]" -Seconds 15 -DefaultChoice $appxDefaultChoice
if ($appxChoice -eq "2") {
    $global:removeAllAppx = $true
    Write-Host ">>> 已确认: [2] 清空全部现代 APP (含应用商店、终端、新版记事本等全部移除)" -ForegroundColor Yellow
} else {
    $global:removeAllAppx = $false
    Write-Host ">>> 已确认: [1] 仅卸载推广与流氓应用 (保留实用工具与商店)" -ForegroundColor Green
}

# ----------------- 7.8 前置配置 3/7：内核防越界与防蓝屏保护等级 -----------------
Write-Host ""
Write-Host "==========================================================" -ForegroundColor Magenta
Write-Host " [配置 3/7] 请选择内核防越界与防蓝屏加固等级 (Kernel Protection):" -ForegroundColor Magenta
Write-Host " [1] 标准内核加固 (推荐: 漏洞驱动黑名单 + DMA/HMB 防越界 + PCIe 防掉包 + 进程崩溃隔离，零性能损耗全兼容)" -ForegroundColor Green
Write-Host " [2] 硬件虚拟化强隔离 (在标准加固基础上额外开启 VBS + HVCI 内存完整性硬件页表锁死 Ring0，适合特定易蓝屏新机型)" -ForegroundColor Yellow
Write-Host "==========================================================" -ForegroundColor Magenta

$hvciDefaultChoice = if ($global:enableStrictHvci) { "2" } else { "1" }
$hvciChoice = Read-ChoiceWithTimeout -PromptText "请输入对应数字 [1 或 2]" -Seconds 15 -DefaultChoice $hvciDefaultChoice
if ($hvciChoice -eq "2") {
    $global:enableStrictHvci = $true
    Write-Host ">>> 已确认: [2] 硬件虚拟化强隔离 (标准加固 + VBS/HVCI 内存完整性)" -ForegroundColor Yellow
} else {
    $global:enableStrictHvci = $false
    Write-Host ">>> 已确认: [1] 标准内核加固 (零损耗全兼容防护已激活)" -ForegroundColor Green
}

# ----------------- 8. 前置配置 4/7：选择无人值守引导模式 -----------------
Write-Host ""
Write-Host "==========================================================" -ForegroundColor Magenta
Write-Host " [配置 4/7] 请选择 Windows 安装引导模式 (Unattend Mode):" -ForegroundColor Magenta
Write-Host " [1] 全无人值守 (全自动安装、自动创建指定账户并自动登录)" -ForegroundColor Yellow
Write-Host " [2] 半无人值守 (跳过硬件检测限制，在 OOBE 阶段手动输入用户名/密码) [推荐]" -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Magenta

$unattendChoice = Read-ChoiceWithTimeout -PromptText "请输入对应数字 [1 或 2]" -Seconds 15 -DefaultChoice "2"
if ($unattendChoice -eq "2") {
    $global:unattendMode = "2"
    $global:customUser   = ""
    $global:customPass   = ""
    Write-Host ">>> 已确认: [2] 半无人值守模式 (保留原生手动设置用户名/密码向导)" -ForegroundColor Yellow
} else {
    $global:unattendMode = "1"
    Write-Host ">>> 已确认: [1] 全无人值守模式" -ForegroundColor Green

    $userResult = Read-StringWithTimeout -Prompt "请输入自动登录用户名" -Seconds 15 -Default "Admin"
    $inputUser = $userResult.Value
    if ($inputUser -match "^(Administrator|Guest)$") {
        Write-Host "[警告] 输入了系统保留账户名 $inputUser，自动重置为 Admin！" -ForegroundColor Yellow
        $inputUser = "Admin"
    }

    if ($userResult.TimedOut) {
        $inputPass = ""
    } else {
        $inputPass = Read-Host "请输入登录密码 (直接回车表示留空无密码)"
    }

    $global:customUser = $inputUser
    $global:customPass = $inputPass
    Write-Host ">>> [账户锁定] 用户名: $global:customUser | 密码: $(if ([string]::IsNullOrEmpty($global:customPass)) { '(留空)' } else { '******' })" -ForegroundColor DarkGray
}

# ----------------- 9. 前置配置 5/7：ESD 极限高压转换开关 -----------------
Write-Host ""
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " [配置 5/7] 最终映像格式 (ESD 极限高压转换):" -ForegroundColor Cyan
Write-Host " [1] 是 (输出 install.esd, 体积更小, 压缩耗时更长)" -ForegroundColor Yellow
Write-Host " [2] 否 (输出 install.wim, 速度快, 兼容性最佳) [推荐]" -ForegroundColor Green
Write-Host "      注: 映像文件夹模式下本项不影响流程（不产出 WIM/ESD）。" -ForegroundColor DarkGray
Write-Host "==========================================================" -ForegroundColor Cyan

# 静态开关作为交互默认值：$true -> 默认1(是)，$false -> 默认2(否)
$esdDefaultChoice = if ($global:enableEsdConversion) { "1" } else { "2" }
$esdChoice = Read-ChoiceWithTimeout -PromptText "请输入对应数字 [1 或 2] (倒计时结束默认: 否)" -Seconds 15 -DefaultChoice $esdDefaultChoice

if ($esdChoice -eq "1") {
    $global:enableEsdConversion = $true
    Write-Host ">>> 已确认: [是] 启用 ESD 极限高压转换" -ForegroundColor Yellow
} else {
    $global:enableEsdConversion = $false
    Write-Host ">>> 已确认: [否] 直接输出 install.wim" -ForegroundColor Green
}

# ----------------- 10. 前置配置 6/7：工作目录盘符选择 -----------------
Write-Host ""
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " [配置 6/7] 请选择工作目录所在磁盘 (工作目录 = <盘符>\windows):" -ForegroundColor Cyan

# 自动枚举本机可用固定磁盘盘符 (排除系统保留/A/B/光驱/网络/可移动)
$availableDrives = @()
try {
    $availableDrives = @(
        Get-CimInstance -ClassName Win32_LogicalDisk -ErrorAction Stop |
            Where-Object {
                $_.DriveType -eq 3 -and
                $_.DeviceID -match '^[A-Z]:$' -and
                $_.DeviceID -notin @('A:', 'B:') -and
                $_.Size -gt 0
            } |
            ForEach-Object { $_.DeviceID.TrimEnd(':') } |
            Sort-Object
    )
} catch {
    Write-Host "[警告] 盘符枚举失败，回退到 C/D 探测: $_" -ForegroundColor Yellow
    $availableDrives = @('C', 'D') | Where-Object { Test-Path "${_}:\" }
}

if ($availableDrives.Count -eq 0) {
    Write-Host "[警告] 未检测到任何可用固定磁盘，回退到系统盘 $($env:SystemDrive)" -ForegroundColor Yellow
    $global:targetDriveLetter = $env:SystemDrive.TrimEnd('\').TrimEnd(':')
} else {
    # 排序后：第 1 个为“首选”，第 2 个为“倒计时默认”；不足 2 个则回退第 1 个
    $defaultDrive = if ($availableDrives.Count -ge 2) { $availableDrives[1] } else { $availableDrives[0] }

    Write-Host " 检测到以下可用磁盘盘符 (按字母升序):" -ForegroundColor Gray
    for ($i = 0; $i -lt $availableDrives.Count; $i++) {
        $d = $availableDrives[$i]
        $marker = if ($d -eq $defaultDrive) { " [倒计时默认]" } else { "" }
        $sizeInfo = ""
        try {
            $vol = Get-Volume -DriveLetter $d -ErrorAction SilentlyContinue
            if ($vol -and $vol.Size) {
                $sizeGB = [math]::Round($vol.Size / 1GB, 1)
                $freeGB = [math]::Round($vol.SizeRemaining / 1GB, 1)
                $sizeInfo = " (总 $sizeGB GB / 空闲 $freeGB GB)"
            }
        } catch {}
        Write-Host (" [{0}] {1}:{2}{3}" -f ($i + 1), $d, $sizeInfo, $marker) -ForegroundColor White
    }
    Write-Host "==========================================================" -ForegroundColor Cyan

    $driveChoicePrompt = "请输入盘符前的序号 [1-$($availableDrives.Count)]"
    $driveChoice = Read-ChoiceWithTimeout -PromptText $driveChoicePrompt -Seconds 15 -DefaultChoice "0"

    # 超时/回车: 直接选 $defaultDrive (即排序第二)；手动输入则按序号取
    if ($driveChoice -eq "0") {
        $global:targetDriveLetter = $defaultDrive
        Write-Host ">>> [超时] 已自动选择排序第 2 的盘符: $($global:targetDriveLetter):" -ForegroundColor Yellow
    } else {
        $idx = [int]$driveChoice - 1
        if ($idx -ge 0 -and $idx -lt $availableDrives.Count) {
            $global:targetDriveLetter = $availableDrives[$idx]
            Write-Host ">>> 已确认工作磁盘: $($global:targetDriveLetter):" -ForegroundColor Green
        } else {
            $global:targetDriveLetter = $defaultDrive
            Write-Host ">>> [非法序号] 已回退到排序第 2 的盘符: $($global:targetDriveLetter):" -ForegroundColor Yellow
        }
    }
}

$targetDisk = "$($global:targetDriveLetter):\"
$scratchDir  = Join-Path $targetDisk "scratchdir"
$workDir     = Join-Path $targetDisk "windows"
$sourcesDir  = Join-Path $workDir "sources"

# 注意：sourceMode 在第 11 节才确定，此处 $global:sourceMode 可能为 $null；
# 映像文件夹模式的路径重定向放在第 11 节之后（第 11.5 节）。
Write-Host "工作目录锁定在: $workDir" -ForegroundColor Green
Write-Host "映像挂载点锁定在: $scratchDir" -ForegroundColor Green

# ----------------- 11. 前置配置 7/7：源文件获取方式 -----------------
Write-Host ""
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " [配置 7/7] 请选择 Windows 10/11 源文件获取方式:" -ForegroundColor Cyan
Write-Host " [1] 光驱盘符     (已挂载 ISO → 完整打包生成新 ISO)" -ForegroundColor Green
Write-Host " [2] 映像文件     (指定 .iso / .wim / .esd → 完整打包生成新 ISO)" -ForegroundColor Green
Write-Host " [3] 映像文件夹   (已释放好的文件夹 → 原地精简, 不挂载、不打包) [新增]" -ForegroundColor Magenta
Write-Host "==========================================================" -ForegroundColor Cyan

$sourceChoice = Read-ChoiceWithTimeout -PromptText "请输入对应数字 [1 / 2 / 3]" -Seconds 15 -DefaultChoice "1"

# 全局初始化，防止下游 $null 判空异常
$global:driveLetter  = ""
$global:sourceFile   = ""
$global:imageFolder  = ""
$global:isFolderMode = $false

if ($sourceChoice -eq "3") {
    # ---------- 模式 3：映像文件夹（已释放，原地精简） ----------
    $global:sourceMode   = "3"
    $global:isFolderMode = $true

    Write-Host "`n[映像文件夹模式] 请将已释放好 Windows 文件结构的文件夹拖拽到此处，或手动输入完整路径:" -ForegroundColor Magenta
    Write-Host "      (文件夹内应直接包含 Windows\、Program Files\、Users\、ProgramData\ 等目录)" -ForegroundColor DarkGray
    $inputFolder = Read-Host
    $inputFolder = $inputFolder.Trim('"', ' ').Trim()

    if ([string]::IsNullOrWhiteSpace($inputFolder)) {
        Write-Host "[严重错误] 未输入任何路径，流程中止。" -ForegroundColor Red
        if ($global:transcriptActive) { Stop-Transcript }
        pause
        exit 1
    }
    if (-not (Test-Path -LiteralPath $inputFolder -PathType Container)) {
        Write-Host "[严重错误] 文件夹不存在或不是目录: $inputFolder" -ForegroundColor Red
        if ($global:transcriptActive) { Stop-Transcript }
        pause
        exit 1
    }

    # ---- 结构完整性前置校验（兼容 NTLite 深度精简映像：COMPONENTS 非必需）----
    $requiredPaths = @(
        "Windows\System32",
        "Windows\System32\config\SOFTWARE",
        "Windows\System32\config\SYSTEM",
        "Windows\System32\config\DEFAULT",
        "Users\Default\ntuser.dat"
    )
    $missingItems = @()
    foreach ($rp in $requiredPaths) {
        $fullRp = Join-Path $inputFolder $rp
        if (-not (Test-Path -LiteralPath $fullRp)) { $missingItems += $rp }
    }
    if ($missingItems.Count -gt 0) {
        Write-Host "[严重错误] 目标文件夹不是完整的 Windows 映像结构，缺失以下关键项：" -ForegroundColor Red
        foreach ($m in $missingItems) { Write-Host "   - $m" -ForegroundColor Red }
        Write-Host "请确认该文件夹由 DISM /Apply-Image 或 Expand-WindowsImage 释放得到。" -ForegroundColor Yellow
        if ($global:transcriptActive) { Stop-Transcript }
        pause
        exit 1
    }

    # ---- 拒绝系统盘路径（防止对在线系统目录误操作）----
    $inputRoot = [System.IO.Path]::GetPathRoot($inputFolder)
    $systemRoot = $env:SystemDrive.TrimEnd('\') + '\'
    if ($inputRoot -and $inputRoot.TrimEnd('\') -eq $systemRoot.TrimEnd('\')) {
        Write-Host "[严重错误] 目标文件夹位于当前运行的系统盘 ($inputRoot)：无法对在线系统目录执行离线精简！" -ForegroundColor Red
        Write-Host "请将映像释放到非系统盘（如 D:\ 或 E:\）后再重试。" -ForegroundColor Yellow
        if ($global:transcriptActive) { Stop-Transcript }
        pause
        exit 1
    }

    $global:imageFolder = $inputFolder.TrimEnd('\')
    Write-Host ">>> 已锁定映像文件夹: $($global:imageFolder)" -ForegroundColor Green
    Write-Host ">>> [行为] 跳过挂载与 ISO 打包，直接对文件夹内容执行精简，结果原地保留。" -ForegroundColor Magenta

} elseif ($sourceChoice -eq "2") {
    # ---------- 模式 2：映像文件（完整打包） ----------
    $global:sourceMode = "2"
    Write-Host "`n请将 .iso / .wim / .esd 文件拖拽到此处，或手动输入完整路径:" -ForegroundColor Yellow
    $inputPath = Read-Host
    $inputPath = $inputPath.Trim('"', ' ').Trim()
    if (-not (Test-Path -LiteralPath $inputPath)) {
        Write-Host "[严重错误] 文件不存在: $inputPath" -ForegroundColor Red
        if ($global:transcriptActive) { Stop-Transcript }
        pause
        exit 1
    }
    $ext = [System.IO.Path]::GetExtension($inputPath).ToLower()
    if ($ext -notin '.iso', '.wim', '.esd') {
        Write-Host "[严重错误] 不支持的文件格式 ($ext)，仅限 .iso / .wim / .esd。" -ForegroundColor Red
        if ($global:transcriptActive) { Stop-Transcript }
        pause
        exit 1
    }
    $global:sourceFile = $inputPath
    Write-Host ">>> 已锁定源文件: $($global:sourceFile)" -ForegroundColor Green
} else {
    # ---------- 模式 1：光驱盘符（完整打包） ----------
    $global:sourceMode = "1"
    Write-Host "`n请输入 ISO 虚拟光驱盘符 (例如 E):" -ForegroundColor Yellow
    $inputDrive = Read-Host
    $normalized = $inputDrive.Trim().TrimEnd('\').TrimEnd(':').ToUpper()
    if ($normalized -notmatch '^[A-Z]$') {
        Write-Host "[严重错误] 盘符格式非法，请输入单个字母（如 E）！" -ForegroundColor Red
        if ($global:transcriptActive) { Stop-Transcript }
        pause
        exit 1
    }
    $global:driveLetter = "$normalized`:"
    Write-Host ">>> 已锁定挂载盘符: $($global:driveLetter)" -ForegroundColor Green
}

# ----------------- 11.5 映像文件夹模式：路径重定向（关键） -----------------
if ($global:sourceMode -eq "3") {
    # $scratchDir 直接指向用户文件夹：下游所有 $scratchDir\Windows\... 路径天然正确
    $scratchDir = $global:imageFolder

    # $workDir / $sourcesDir 在文件夹模式下不使用；给一个临时空目录兜底，
    # 避免下游 New-Item / Test-Path 因 $null 崩溃（07 模块会写 $workDir\autounattend.xml）
    $workDir    = Join-Path $targetDisk "windows_folder_mode_tmp"
    $sourcesDir = Join-Path $workDir "sources"

    Write-Host ">>> [映像文件夹模式] 离线操作目标已重定向为: $scratchDir" -ForegroundColor Magenta
    Write-Host ">>> [映像文件夹模式] 不会创建挂载点，也不会导出 install.wim。" -ForegroundColor Magenta
}

# ----------------- 12. 配置汇总输出 -----------------
Write-Host ""
if ($global:isFolderMode) {
    Write-Host ">>> [配置状态] 运行模式: 映像文件夹原地精简 (不挂载、不导出 WIM、不打包 ISO)" -ForegroundColor Magenta
    Write-Host ">>> [配置状态] 目标文件夹: $($global:imageFolder)" -ForegroundColor Magenta
    Write-Host ">>> [配置状态] ESD 高压转换: 本模式下不生效（不产出 WIM/ESD 文件）" -ForegroundColor DarkGray
} else {
    if ($global:enableEsdConversion) {
        Write-Host ">>> [配置状态] ESD 高压转换: 开启 (打包前转换为 install.esd)" -ForegroundColor Yellow
    } else {
        Write-Host ">>> [配置状态] ESD 高压转换: 关闭 (直接使用 install.wim 打包)" -ForegroundColor DarkGray
    }
}
Write-Host ">>> [配置状态] 工作磁盘: $($global:targetDriveLetter):" -ForegroundColor DarkGray
Write-Host "`n[就绪] 前置配置已全部锁定，后续构建流程将完全静默自动化运行！`n" -ForegroundColor Green

# ----------------- 13. 初始化环境清理 -----------------
Write-Host "[初始化] 正在深度清理历史挂载残留与注册表死锁..." -ForegroundColor DarkGray

# 卸载可能残留的离线注册表（仅影响本机 HKLM 挂载点，与目标文件夹无关）
foreach ($hive in @("zCOMPONENTS", "zDEFAULT", "zNTUSER", "zSOFTWARE", "zSYSTEM")) {
    if (Test-Path "HKLM:\$hive") {
        cmd.exe /c "reg.exe unload HKLM\$hive 2>nul" | Out-Null
    }
}

# 强制终结卡死的 DISM 进程
Get-Process -Name "dism", "dismhost" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

# 强制清理注册表中的 WIM 幽灵挂载记录
try {
    $wimMountKey = "HKLM:\SOFTWARE\Microsoft\WIMMount\Mounted Images"
    if (Test-Path $wimMountKey) {
        Get-ChildItem -Path $wimMountKey -ErrorAction SilentlyContinue | ForEach-Object {
            Remove-Item -Path $_.PSPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
} catch {}

# 执行官方清理
& dism.exe /English /Cleanup-Wim 2>&1 | Out-Null

if ($global:sourceMode -eq "3") {
    # 映像文件夹模式：绝不允许删除 $scratchDir（即用户目标文件夹）
    Write-Host "[初始化] 映像文件夹模式：跳过挂载点清理与目录删除，保护用户目标文件夹。" -ForegroundColor Magenta

    # 仅清理可能残留的临时工作区（$workDir 已是临时目录，安全）
    if (Test-Path $workDir) {
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    New-Item -ItemType Directory -Force -Path $sourcesDir | Out-Null
} else {
    cmd.exe /c "dism.exe /English /Unmount-Image /MountDir:`"$scratchDir`" /Discard 2>nul" | Out-Null

    if (Test-Path $scratchDir) {
        Remove-Item -LiteralPath $scratchDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    if (Test-Path $workDir) {
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    New-Item -ItemType Directory -Force -Path $sourcesDir | Out-Null
}

Write-Host "[初始化] 环境清理完毕，准备开始构建。" -ForegroundColor Green
