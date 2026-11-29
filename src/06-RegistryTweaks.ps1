# ==============================================================================
#  Windows 10/11 Builder - [模块 7/11] 离线注册表配置与服务精炼 (src/06-RegistryTweaks.ps1)
#  [重构核心]：
#   1. 打印体系绝对保护（双模式通用）：
#      - 彻底剔除针对 Spooler 和 PrintNotify 的删除指令！
#      - 仅当映像内存在打印服务时锁定 Spooler (Start=2) 与 PrintNotify (Start=3)。
#   2. 普通模式 (健康精简)：
#      - 蓝牙生态保护：保留 BthAvctpSvc 与 BluetoothUserService。
#      - Windows Update 策略优化：采用“策略防打扰 + 按需启动 (Start=3)”方案，
#        确保微软商店正常下载、新插外设自动拉取官方驱动、功能包按需启用。
#   3. NTLite 预精简母盘深度兼容与修复：
#      - 移除无实际用途的 zCOMPONENTS 挂载，避免脏化 CBS 组件库或因缺失 COMPONENTS 中断。
#      - 解除并自愈清理 Shell Extensions\Blocked 中被误封禁的 {e44e9428-bdbc-4987-a099-40dc8fd255e7}
#        (CLSID_ExecuteUnknown)，根治打开未知类型文件时弹出“Windows 无法访问指定设备、路径或文件”。
#      - 所有服务 Start 修改均通过 Set-OfflineServiceStart 前置校验存在性，绝不为已被
#        NTLite 移除的服务（如 Defender、遥测、更新、打印等）误创建残缺幽灵服务项。
#      - 所有删除项改为幂等探测删除，消除离线 CurrentControlSet 误调用及刷屏警告。
#      - 内置旧版引号转义缺陷自愈逻辑，若目标目录曾运行旧版产生尾引号脏键可自动清除。
# ==============================================================================

Write-Host "`n[步骤 7/11] 正在配置离线注册表并优化系统核心参数..." -ForegroundColor Cyan

# ==============================================================================
# 1. 挂载基础注册表配置单元 (DEFAULT / NTUSER / SYSTEM)
# ==============================================================================
$hiveLoads = @(
    @{ Name = "HKLM\zDEFAULT"; Path = "$scratchDir\Windows\System32\config\default" },
    @{ Name = "HKLM\zNTUSER";  Path = "$scratchDir\Users\Default\ntuser.dat" },
    @{ Name = "HKLM\zSYSTEM";  Path = "$scratchDir\Windows\System32\config\SYSTEM" }
)
foreach ($h in $hiveLoads) {
    & reg.exe load $h.Name $h.Path 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[严重错误] 注册表配置单元加载失败: $($h.Name) <- $($h.Path)，退出码 $LASTEXITCODE" -ForegroundColor Red
        if ($global:transcriptActive) { Stop-Transcript }
        pause
        exit 1
    }
}

# ==============================================================================
# 1.2 [方案C-第一轮] 挂载 zSOFTWARE → 自愈检查 + 写入 Appx Deprovisioned → 立即卸载
# ==============================================================================
Write-Host "[方案C-第一轮] 加载 zSOFTWARE 用于写入 Appx Deprovisioned 标记..." -ForegroundColor Yellow
& reg.exe load HKLM\zSOFTWARE "$scratchDir\Windows\System32\config\SOFTWARE" 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "[严重错误] zSOFTWARE 配置单元加载失败，退出码 $LASTEXITCODE，Appx 防重装标记无法写入。" -ForegroundColor Red
    if ($global:transcriptActive) { Stop-Transcript }
    pause
    exit 1
}

# ---- 自愈修复：若目标文件夹曾运行旧版脚本产生末尾带 `"` 的脏键，毫秒级自动清除 ----
$regHelperType = 'Win32Utils.OfflineRegHelper' -as [type]
if ($regHelperType) {
    $hasDirtyQuotes = (
        $regHelperType::KeyExists('zSYSTEM\Setup\LabConfig"') -or
        $regHelperType::KeyExists('zSOFTWARE\Classes\.txt"') -or
        $regHelperType::KeyExists('zSOFTWARE\Microsoft\Windows\CurrentVersion\OOBE"')
    )
    if ($hasDirtyQuotes) {
        $dirtyParents = @(
            'zSYSTEM\Setup',
            'zDEFAULT\Control Panel',
            'zDEFAULT\Software\Policies\Microsoft\Windows',
            'zNTUSER\Control Panel',
            'zNTUSER\Software\Policies\Microsoft\Windows',
            'zNTUSER\Software\Microsoft\Windows\CurrentVersion',
            'zNTUSER\Software\Microsoft\Windows\CurrentVersion\Explorer',
            'zNTUSER\Software\Microsoft\Speech_OneCore\Settings',
            'zNTUSER\Software\Microsoft\Input',
            'zNTUSER\Software\Microsoft',
            'zNTUSER\Software\Microsoft\InputPersonalization',
            'zNTUSER\Software\Microsoft\Personalization',
            'zSOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\Deprovisioned',
            'zSOFTWARE\Policies\Microsoft\Windows',
            'zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate',
            'zSOFTWARE\Policies\Microsoft',
            'zSOFTWARE\Policies\Microsoft\Windows Defender',
            'zSOFTWARE\Microsoft\Windows\CurrentVersion\Policies',
            'zSOFTWARE\Microsoft\PolicyManager\current\device',
            'zSOFTWARE\Microsoft\Windows\CurrentVersion',
            'zSOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Orchestrator\UScheduler',
            'zSOFTWARE\Microsoft',
            'zSOFTWARE\Microsoft\Windows Defender',
            'zSOFTWARE\Microsoft\Windows Photo Viewer',
            'zSOFTWARE\Microsoft\Windows Photo Viewer\Capabilities',
            'zSOFTWARE\Classes',
            'zSOFTWARE\Classes\Applications',
            'zSOFTWARE\Classes\Applications\OpenWith.exe\shell',
            'zSOFTWARE\Classes\Applications\OpenWith.exe\shell\open',
            'zSOFTWARE\Classes\Applications\notepad.exe',
            'zSOFTWARE\Classes\Applications\notepad.exe\shell\open',
            'zSOFTWARE\Classes\Applications\photoviewer.dll\shell\open',
            'zSOFTWARE\Classes\.txt',
            'zSOFTWARE\Classes\.txt\OpenWithList',
            'zSOFTWARE\Classes\txtfile',
            'zSOFTWARE\Classes\txtfile\shell\open',
            'zSOFTWARE\Classes\txtfilelegacy',
            'zSOFTWARE\Classes\txtfilelegacy\shell\open',
            'zSOFTWARE\WOW6432Node\Classes',
            'zSOFTWARE\WOW6432Node\Classes\Applications',
            'zSOFTWARE\WOW6432Node\Classes\Applications\OpenWith.exe\shell',
            'zSOFTWARE\WOW6432Node\Classes\Applications\OpenWith.exe\shell\open',
            'zSOFTWARE\WOW6432Node\Classes\Applications\notepad.exe',
            'zSOFTWARE\WOW6432Node\Classes\Applications\notepad.exe\shell\open',
            'zSOFTWARE\WOW6432Node\Classes\.txt',
            'zSOFTWARE\WOW6432Node\Classes\.txt\OpenWithList',
            'zSOFTWARE\WOW6432Node\Classes\txtfile',
            'zSOFTWARE\WOW6432Node\Classes\txtfile\shell\open',
            'zSOFTWARE\WOW6432Node\Classes\txtfilelegacy',
            'zSOFTWARE\WOW6432Node\Classes\txtfilelegacy\shell\open'
        )
        foreach ($cs in (Get-OfflineControlSets -SystemHiveMount 'zSYSTEM')) {
            $dirtyParents += "zSYSTEM\$cs\Control"
            $dirtyParents += "zSYSTEM\$cs\Services"
        }
        $cleanedDirtyCount = 0
        foreach ($dp in $dirtyParents) {
            $cleanedDirtyCount += $regHelperType::CleanTrailingQuoteChildren($dp)
        }
        if ($cleanedDirtyCount -gt 0) {
            Write-Host "   [自愈修复] 已自动清理旧版转义异常遗留的尾部引号脏键: $cleanedDirtyCount 项。" -ForegroundColor Cyan
        }
    }
}

Write-Host "Writing Appx Deprovisioned markers to prevent bloatware re-provisioning..." -ForegroundColor Yellow

$deprovisionedBase = "HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\Deprovisioned"
if ($global:deprovisionedAppxFamilies -and $global:deprovisionedAppxFamilies.Count -gt 0) {
    $deprovSuccess = 0
    foreach ($familyName in $global:deprovisionedAppxFamilies) {
        $rc = Invoke-RegSilent @('add', "$deprovisionedBase\$familyName", '/f')
        if ($rc -eq 0) {
            $deprovSuccess++
        } else {
            Write-Host "   [警告] 标记失败: $familyName (退出码 $rc)" -ForegroundColor DarkYellow
        }
    }
    Write-Host "   [完成] 共写入 $deprovSuccess / $($global:deprovisionedAppxFamilies.Count) 个 Appx 防重装标记。" -ForegroundColor Green
} else {
    Write-Host "   [跳过] 未收集到任何 PackageFamilyName，未写入 Deprovisioned 标记。" -ForegroundColor DarkGray
}

Write-Host "[方案C-第一轮] 写入完毕，强制卸载 zSOFTWARE（阻断半挂载态）..." -ForegroundColor Yellow
Safely-UnloadHive -HiveName "HKLM\zSOFTWARE" -AbortOnFailure $true | Out-Null

[System.GC]::Collect()
[System.GC]::WaitForPendingFinalizers()
Start-Sleep -Seconds 2

# ==============================================================================
# 1.5 [方案C-第二轮] 重新挂载 zSOFTWARE → OpenWith 修复 + Notepad + Photo Viewer
# ==============================================================================
Write-Host "[方案C-第二轮] 干净重挂 zSOFTWARE 用于 OpenWith / Notepad / Photo Viewer 修复..." -ForegroundColor Yellow
& reg.exe load HKLM\zSOFTWARE "$scratchDir\Windows\System32\config\SOFTWARE" 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "[严重错误] zSOFTWARE 第二轮重挂失败，退出码 $LASTEXITCODE，关联链修复无法执行。" -ForegroundColor Red
    if ($global:transcriptActive) { Stop-Transcript }
    pause
    exit 1
}

# ----------------- 步骤 A: 保护未知文件类型“打开方式”链路并阻断商店死锁 -----------------
Write-Host "Ensuring healthy 'Open With' (ExecuteUnknown) chain and bypassing Store lookup..." -ForegroundColor Green

# 关键修正：{e44e9428-bdbc-4987-a099-40dc8fd255e7} 是 HKCR\Unknown\shell\openas\command 的
# DelegateExecute 处理器 (CLSID_ExecuteUnknown -> OpenWith.exe -Embedding)。
# 在 Windows 10 及 Windows 11 (尤其 22H2.1344+ / 23H2 / 24H2) 中将其写入 Shell Extensions\Blocked
# 会导致 SHExtCoCreateInstance 直接返回 0x80070005 (ERROR_ACCESS_DENIED)，双击任何未知扩展名文件均弹出：
# “Windows 无法访问指定设备、路径或文件。你可能没有适当的权限访问该项目。”
# 此处不仅不再封禁，还主动执行特权清理以自愈此前已写入该项的映像目录。
$executeUnknownClsid = '{e44e9428-bdbc-4987-a099-40dc8fd255e7}'
$blockedRoots = @(
    'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked',
    'HKLM\zSOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked',
    'HKLM\zDEFAULT\Software\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked',
    'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked'
)
foreach ($br in $blockedRoots) {
    $null = Remove-OfflineRegValuePrivileged -SubKey $br -ValueName $executeUnknownClsid
}

# 策略级阻断 OpenWith 联网查询应用商店（避免移除商店后跳转超时或空白报错）
$explorerPolicies = @(
    'HKLM\zSOFTWARE\Policies\Microsoft\Windows\Explorer',
    'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'
)
foreach ($ep in $explorerPolicies) {
    $null = Invoke-RegSilent @('add', $ep, '/v', 'NoUseStoreOpenWith', '/t', 'REG_DWORD', '/d', '1', '/f')
}
$null = Invoke-RegSilent @('add', 'HKLM\zDEFAULT\Software\Policies\Microsoft\Windows\Explorer', '/v', 'NoUseStoreOpenWith', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Policies\Microsoft\Windows\Explorer', '/v', 'NoUseStoreOpenWith', '/t', 'REG_DWORD', '/d', '1', '/f')

$openWithBin = Join-Path $scratchDir "Windows\System32\OpenWith.exe"
if (Test-Path -LiteralPath $openWithBin -PathType Leaf) {
    # 仅标记 NoOpenWith 防止 OpenWith.exe 出现在自身的候选应用列表中，并清理旧版遗留的自指派 shell 子项
    $openWithRoots = @('HKLM\zSOFTWARE\Classes\Applications\OpenWith.exe', 'HKLM\zSOFTWARE\WOW6432Node\Classes\Applications\OpenWith.exe')
    foreach ($ow in $openWithRoots) {
        $null = Invoke-RegSilent @('add', $ow, '/v', 'NoOpenWith', '/t', 'REG_SZ', '/d', '', '/f')
        $null = Remove-OfflineRegKey -SubKey "$ow\shell"
    }

    # 若未知类型关联被外部工具意外破坏，则按官方标准兜底恢复 Unknown\shell\openas
    if (-not (Test-OfflineRegKey -SubKey 'zSOFTWARE\Classes\Unknown\shell\openas\command')) {
        $null = Set-OfflineRegSzPrivileged -SubKey 'HKLM\zSOFTWARE\Classes\Unknown\shell' -ValueName '' -ValueData 'openas'
        $null = Set-OfflineRegSzPrivileged -SubKey 'HKLM\zSOFTWARE\Classes\Unknown\shell\openas' -ValueName 'MultiSelectModel' -ValueData 'Single'
        $null = Set-OfflineRegSzPrivileged -SubKey 'HKLM\zSOFTWARE\Classes\Unknown\shell\openas\command' -ValueName '' -ValueData '%SystemRoot%\system32\OpenWith.exe "%1"' -ExpandString
        $null = Set-OfflineRegSzPrivileged -SubKey 'HKLM\zSOFTWARE\Classes\Unknown\shell\openas\command' -ValueName 'DelegateExecute' -ValueData $executeUnknownClsid
    }
}

if ($global:removedAppxExeNames -and $global:removedAppxExeNames.Count -gt 0) {
    $commonExtensions = @(
        '.jpg', '.jpeg', '.png', '.gif', '.bmp', '.tif', '.tiff', '.webp', '.heic', '.heif',
        '.txt', '.log', '.ini', '.md', '.csv', '.mp3', '.mp4', '.wav', '.avi', '.mkv', '.mov'
    )
    $classesRoots = @('HKLM\zSOFTWARE\Classes', 'HKLM\zSOFTWARE\WOW6432Node\Classes')

    foreach ($exe in $global:removedAppxExeNames) {
        foreach ($croot in $classesRoots) {
            $null = Remove-OfflineRegKey -SubKey "$croot\Applications\$exe"
            foreach ($ext in $commonExtensions) {
                $null = Remove-OfflineRegKey -SubKey "$croot\$ext\OpenWithList\$exe"
                $null = Remove-OfflineRegValue -SubKey "$croot\$ext\OpenWithProgids" -ValueName $exe
            }
        }
    }
}

# 辅助探测：检测目标映像中现代版 Notepad / Paint / Photos / Terminal / XboxGameBar 是否已被移除
$winAppsOfflineRoot = Join-Path $scratchDir "Program Files\WindowsApps"
function Test-OfflineModernAppPresent {
    param([string]$PackagePrefix)
    if (-not (Test-Path -LiteralPath $winAppsOfflineRoot)) { return $false }
    $hit = Get-ChildItem -LiteralPath $winAppsOfflineRoot -Filter "$PackagePrefix*" -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
    return ($null -ne $hit)
}

$hasUwpNotepad  = Test-OfflineModernAppPresent -PackagePrefix 'Microsoft.WindowsNotepad_'
$hasUwpPaint    = Test-OfflineModernAppPresent -PackagePrefix 'Microsoft.Paint_'
$hasUwpPhotos   = Test-OfflineModernAppPresent -PackagePrefix 'Microsoft.Windows.Photos_'
$hasUwpTerminal = Test-OfflineModernAppPresent -PackagePrefix 'Microsoft.WindowsTerminal_'
$hasXboxOverlay = Test-OfflineModernAppPresent -PackagePrefix 'Microsoft.XboxGamingOverlay_'

if (-not $hasUwpPaint) {
    # 移除新版画图后关闭 mspaint.exe 的 UWP 执行别名过滤重定向，防止指向死链报错
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\mspaint.exe', '/v', 'UseFilter', '/t', 'REG_DWORD', '/d', '0', '/f')
}

# ----------------- 步骤 B: 完整重建 Notepad 与 txtfile 关联链（仅当映像存在经典 notepad.exe） -----------------
$notepadSys32 = Join-Path $scratchDir "Windows\System32\notepad.exe"
$notepadWin   = Join-Path $scratchDir "Windows\notepad.exe"
if ((Test-Path -LiteralPath $notepadSys32 -PathType Leaf) -or (Test-Path -LiteralPath $notepadWin -PathType Leaf)) {
    Write-Host "Rebuilding Notepad and txtfile association chain..." -ForegroundColor Yellow

    if (-not $hasUwpNotepad) {
        # 关键修复：移除新版 UWP 记事本后，必须关闭 Image File Execution Options\notepad.exe 的 UseFilter 重定向，
        # 否则双击 txt 或运行 notepad.exe 仍会强行寻找已被删除的 UWP AppExecutionAlias 桩并弹出权限/路径错误！
        $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\notepad.exe', '/v', 'UseFilter', '/t', 'REG_DWORD', '/d', '0', '/f')
    }

    $classesRoots = @('HKLM\zSOFTWARE\Classes', 'HKLM\zSOFTWARE\WOW6432Node\Classes')
    $notepadCmd   = '%SystemRoot%\System32\notepad.exe %1'
    $uwpNotepadProgIds = @('AppX4ztfk9wxr86nxmzzq47px0nh0e58b8fw', 'AppX7rm9drdg8sk7vqndwj3sdjw11x96jc0y')
    $textExts = @('.txt', '.log', '.ini', '.inf', '.ps1', '.bat', '.cmd', '.reg')

    foreach ($croot in $classesRoots) {
        $null = Invoke-RegSilent @('add', "$croot\Applications\notepad.exe", '/v', 'FriendlyAppName', '/t', 'REG_SZ', '/d', 'Notepad', '/f')
        $null = Invoke-RegSilent @('add', "$croot\Applications\notepad.exe\shell\open\command", '/ve', '/t', 'REG_EXPAND_SZ', '/d', $notepadCmd, '/f')
        $null = Invoke-RegSilent @('add', "$croot\Applications\notepad.exe\DefaultIcon", '/ve', '/t', 'REG_EXPAND_SZ', '/d', '%SystemRoot%\System32\notepad.exe,0', '/f')

        $null = Invoke-RegSilent @('add', "$croot\.txt", '/ve', '/t', 'REG_SZ', '/d', 'txtfile', '/f')
        $null = Invoke-RegSilent @('add', "$croot\.txt", '/v', 'Content Type', '/t', 'REG_SZ', '/d', 'text/plain', '/f')
        $null = Invoke-RegSilent @('add', "$croot\.txt", '/v', 'PerceivedType', '/t', 'REG_SZ', '/d', 'text', '/f')
        $null = Invoke-RegSilent @('add', "$croot\.log", '/ve', '/t', 'REG_SZ', '/d', 'txtfile', '/f')
        $null = Invoke-RegSilent @('add', "$croot\.ini", '/ve', '/t', 'REG_SZ', '/d', 'inifile', '/f')

        $null = Invoke-RegSilent @('add', "$croot\.txt\ShellNew", '/v', 'NullFile', '/t', 'REG_SZ', '/d', '', '/f')
        $null = Invoke-RegSilent @('add', "$croot\.txt\ShellNew", '/v', 'ItemName', '/t', 'REG_EXPAND_SZ', '/d', '@%SystemRoot%\System32\notepad.exe,-470', '/f')

        $null = Invoke-RegSilent @('add', "$croot\txtfile", '/ve', '/t', 'REG_SZ', '/d', '文本文档', '/f')
        $null = Invoke-RegSilent @('add', "$croot\txtfile", '/v', 'AlwaysShowExt', '/t', 'REG_SZ', '/d', '', '/f')
        $null = Invoke-RegSilent @('add', "$croot\txtfile", '/v', 'PerceivedType', '/t', 'REG_SZ', '/d', 'text', '/f')
        $null = Invoke-RegSilent @('add', "$croot\txtfile\DefaultIcon", '/ve', '/t', 'REG_EXPAND_SZ', '/d', '%SystemRoot%\System32\notepad.exe,0', '/f')
        $null = Invoke-RegSilent @('add', "$croot\txtfile\shell\open\command", '/ve', '/t', 'REG_EXPAND_SZ', '/d', $notepadCmd, '/f')
        $null = Invoke-RegSilent @('add', "$croot\txtfile\ShellNew", '/v', 'NullFile', '/t', 'REG_SZ', '/d', '', '/f')

        $null = Invoke-RegSilent @('add', "$croot\txtfilelegacy", '/ve', '/t', 'REG_SZ', '/d', '文本文档', '/f')
        $null = Invoke-RegSilent @('add', "$croot\txtfilelegacy\DefaultIcon", '/ve', '/t', 'REG_EXPAND_SZ', '/d', '%SystemRoot%\System32\notepad.exe,0', '/f')
        $null = Invoke-RegSilent @('add', "$croot\txtfilelegacy\shell\open\command", '/ve', '/t', 'REG_EXPAND_SZ', '/d', $notepadCmd, '/f')
        $null = Invoke-RegSilent @('add', "$croot\txtfilelegacy\ShellNew", '/v', 'NullFile', '/t', 'REG_SZ', '/d', '', '/f')

        $null = Invoke-RegSilent @('add', "$croot\.txt\OpenWithList\notepad.exe", '/ve', '/t', 'REG_SZ', '/d', '', '/f')

        if (-not $hasUwpNotepad) {
            foreach ($tex in $textExts) {
                foreach ($deadPid in $uwpNotepadProgIds) {
                    $null = Remove-OfflineRegValuePrivileged -SubKey "$croot\$tex\OpenWithProgids" -ValueName $deadPid
                }
            }
        }
    }
    Write-Host "[完成] Notepad 与 txtfile 关联链重建完毕（经典 Win32 记事本已就绪）。" -ForegroundColor Green
} else {
    Write-Host "[跳过] 映像中未检测到经典 notepad.exe（可能已由 NTLite 移除），保留现有文本关联。" -ForegroundColor DarkGray
}

# ----------------- 步骤 C: 注册经典 Windows 照片查看器（仅当映像包含 PhotoViewer.dll） -----------------
$photoViewerDll = Join-Path $scratchDir "Program Files\Windows Photo Viewer\PhotoViewer.dll"
if (Test-Path -LiteralPath $photoViewerDll -PathType Leaf) {
    $photoViewerCroot = 'HKLM\zSOFTWARE\Microsoft\Windows Photo Viewer\Capabilities'
    $photoViewerResource = '@%ProgramFiles%\Windows Photo Viewer\PhotoViewer.dll,-3053'
    $photoViewerCommand  = '%SystemRoot%\System32\rundll32.exe "%ProgramFiles%\Windows Photo Viewer\PhotoViewer.dll", ImageView_Fullscreen %1'
    $photoViewerExts     = @('.bmp', '.dib', '.gif', '.jpe', '.jpeg', '.jpg', '.jfif', '.png', '.tif', '.tiff', '.ico', '.wdp')

    # 统一绑定到 Win10/11 原生内置完整 ProgID：PhotoViewer.FileAssoc.Tiff（自带 ImageView_Fullscreen 与 DropTarget）
    $null = Invoke-RegSilent @('add', $photoViewerCroot, '/v', 'ApplicationName', '/t', 'REG_EXPAND_SZ', '/d', $photoViewerResource, '/f')
    foreach ($pext in $photoViewerExts) {
        $null = Invoke-RegSilent @('add', "$photoViewerCroot\FileAssociations", '/v', $pext, '/t', 'REG_SZ', '/d', 'PhotoViewer.FileAssoc.Tiff', '/f')
    }

    # 同时补全 PhotoViewer.FileAssoc.Tiff / Jpeg / Png 的打开命令兜底，确保任何调用路径均秒开无错
    foreach ($pvProg in @('PhotoViewer.FileAssoc.Tiff', 'PhotoViewer.FileAssoc.Jpeg', 'PhotoViewer.FileAssoc.Png')) {
        $null = Invoke-RegSilent @('add', "HKLM\zSOFTWARE\Classes\$pvProg\shell\open\command", '/ve', '/t', 'REG_EXPAND_SZ', '/d', $photoViewerCommand, '/f')
        $null = Invoke-RegSilent @('add', "HKLM\zSOFTWARE\Classes\$pvProg\shell\open\DropTarget", '/v', 'Clsid', '/t', 'REG_SZ', '/d', '{FFE2A43C-56B9-4bf5-9A79-CC6D4285608A}', '/f')
    }

    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Classes\Applications\photoviewer.dll', '/v', 'FriendlyAppName', '/t', 'REG_EXPAND_SZ', '/d', $photoViewerResource, '/f')
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Classes\Applications\photoviewer.dll\shell\open\command', '/ve', '/t', 'REG_EXPAND_SZ', '/d', $photoViewerCommand, '/f')

    if (-not $hasUwpPhotos) {
        # 当现代“照片”应用已被移除时，自动将主流图片格式默认关联至经典 Windows 照片查看器，双击图片直接秒开
        foreach ($imgExt in @('.jpg', '.jpeg', '.jpe', '.jfif', '.png', '.bmp', '.dib', '.gif', '.tif', '.tiff')) {
            $null = Set-OfflineRegSzPrivileged -SubKey "HKLM\zSOFTWARE\Classes\$imgExt" -ValueName '' -ValueData 'PhotoViewer.FileAssoc.Tiff'
            $null = Invoke-RegSilent @('add', "HKLM\zSOFTWARE\Classes\$imgExt\OpenWithProgids", '/v', 'PhotoViewer.FileAssoc.Tiff', '/t', 'REG_NONE', '/f')
        }
        Write-Host "[完成] 检测到现代‘照片’已移除，已自动将图片默认关联接管至经典 Windows 照片查看器。" -ForegroundColor Green
    } else {
        Write-Host "[完成] 已注册经典 Windows 照片查看器；可在‘打开方式’中自由选择。" -ForegroundColor Green
    }
} else {
    Write-Host "[跳过] 映像中不存在 Windows Photo Viewer DLL；不写入无效关联。" -ForegroundColor DarkGray
}

# ----------------- 步骤 D: 终端与 Xbox 游戏录制组件移除后的无感兜底 -----------------
if (-not $hasUwpTerminal) {
    # 移除 Windows Terminal 后，强制将控制台默认宿主锁定回系统原生经典 conhost.exe，并屏蔽失效的右键“在终端中打开”扩展
    $conhostClsid = '{B23D10C0-E52E-411E-9D5B-C09FDF709C7D}'
    foreach ($userRoot in @('HKLM\zDEFAULT', 'HKLM\zNTUSER')) {
        $null = Invoke-RegSilent @('add', "$userRoot\Console\%%Startup", '/v', 'DelegationConsole', '/t', 'REG_SZ', '/d', $conhostClsid, '/f')
        $null = Invoke-RegSilent @('add', "$userRoot\Console\%%Startup", '/v', 'DelegationTerminal', '/t', 'REG_SZ', '/d', $conhostClsid, '/f')
    }
    $wtShellExtClsid = '{9F156763-7844-4DC4-B2B1-901F640F5155}'
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked', '/v', $wtShellExtClsid, '/t', 'REG_SZ', '/d', '', '/f')
    Write-Host "[完成] 检测到 Windows 终端已移除，已无缝切换默认控制台宿主至经典 conhost.exe。" -ForegroundColor Green
}

if (-not $hasXboxOverlay) {
    # 移除 Xbox Game Bar 后关闭 GameDVR 捕获触发器，彻底杜绝启动全屏游戏时弹出“你需要新应用才能打开此 ms-gamingoverlay 链接”
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\GameDVR', '/v', 'AllowGameDVR', '/t', 'REG_DWORD', '/d', '0', '/f')
    foreach ($userRoot in @('HKLM\zDEFAULT', 'HKLM\zNTUSER')) {
        $null = Invoke-RegSilent @('add', "$userRoot\System\GameConfigStore", '/v', 'GameDVR_Enabled', '/t', 'REG_DWORD', '/d', '0', '/f')
        $null = Invoke-RegSilent @('add', "$userRoot\SOFTWARE\Microsoft\Windows\CurrentVersion\GameDVR", '/v', 'AppCaptureEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
    }
    Write-Host "[完成] 检测到 Xbox Game Bar 已移除，已禁用 GameDVR 拦截弹窗 (无 ms-gamingoverlay 报错)。" -ForegroundColor Green
}

Write-Host "[方案C-第二轮] 关联链修复完毕，卸载 zSOFTWARE..." -ForegroundColor Yellow
Safely-UnloadHive -HiveName "HKLM\zSOFTWARE" -AbortOnFailure $false | Out-Null

# ==============================================================================
# 2. 常规注册表精简与优化策略
# ==============================================================================
Write-Host "[方案C-第三轮] 重新挂载 zSOFTWARE 以承载 2/2.5/3 节的策略与服务写入..." -ForegroundColor Yellow
& reg.exe load HKLM\zSOFTWARE "$scratchDir\Windows\System32\config\SOFTWARE" 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "[严重错误] zSOFTWARE 第三轮重挂失败，退出码 $LASTEXITCODE，后续策略写入无法执行。" -ForegroundColor Red
    if ($global:transcriptActive) { Stop-Transcript }
    pause
    exit 1
}

$offlineControlSets = Get-OfflineControlSets -SystemHiveMount 'zSYSTEM'

Write-Host "Ensuring healthy Kernel ELAM, S4 Hibernation & Ring-0 Pool/DMA Hardening..." -ForegroundColor Yellow
foreach ($cs in $offlineControlSets) {
    # 1. 恢复官方标准 ELAM 策略值 3（修正旧版越界值 8，防止开启 VBS/HVCI 时从休眠 winresume.efi 唤醒触发内核校验蓝屏）
    if (Test-OfflineRegValue -SubKey "zSYSTEM\$cs\Control\EarlyLaunch" -ValueName 'DriverLoadPolicy') {
        $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\EarlyLaunch", '/v', 'DriverLoadPolicy', '/t', 'REG_DWORD', '/d', '3', '/f')
    }
    # 2. 关闭混合快速启动 (HiberbootEnabled=0)，避免长期伪关机累积驱动脏态引发 0x9F/0xA0 休眠蓝屏（不影响手动执行真休眠）
    if (Test-OfflineRegKey -SubKey "zSYSTEM\$cs\Control\Session Manager\Power") {
        $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\Session Manager\Power", '/v', 'HiberbootEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
    }

    # 3. 开启微软易受攻击/劣质内核驱动黑名单拦截 (VulnerableDriverBlocklistEnable=1)
    # 在 NtLoadDriver 阶段直接拒绝已知内存越界漏洞驱动进入 Ring 0，仅让问题进程在用户态报错，杜绝污染其他系统 .sys 引发随机蓝屏
    $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\CI\Config", '/v', 'VulnerableDriverBlocklistEnable', '/t', 'REG_DWORD', '/d', '1', '/f')

    # 4. 确保内核驱动加载地址随机化 (KASLR: MoveImages=1) 处于激活态
    $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\Session Manager\Memory Management", '/v', 'MoveImages', '/t', 'REG_DWORD', '/d', '1', '/f')

    # 5. 无缓 NVMe 固态 HMB（主机内存缓冲）防越界策略 (HmbAllocationPolicy=2: 官方 64MB 安全上限)
    # 根治特定机型无独立缓存 NVMe 固态在高并发下因过大 HMB 缓冲区触发 DMA 越界踩踏内核内存或瞬时掉盘 (0xEF/0x7A/随机 .sys 蓝屏)
    $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\StorPort", '/v', 'HmbAllocationPolicy', '/t', 'REG_DWORD', '/d', '2', '/f')

    # 6. 强制关键系统服务进程独立拆分隔离 (SvcHostSplitThresholdInKB=380000)，严防单一外围服务崩溃连坐拖死关键宿主引发 0xEF 蓝屏
    $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control", '/v', 'SvcHostSplitThresholdInKB', '/t', 'REG_DWORD', '/d', '380000', '/f')

    # 7. 确保蓝屏小内存转储保底开启（若原被置 0 则恢复为 3 = 256KB Minidump，不占磁盘空间且保证偶发硬件故障有据可查）
    $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\CrashControl", '/v', 'MinidumpDir', '/t', 'REG_EXPAND_SZ', '/d', '%SystemRoot%\Minidump', '/f')
    if (-not (Test-OfflineRegValue -SubKey "zSYSTEM\$cs\Control\CrashControl" -ValueName 'CrashDumpEnabled')) {
        $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\CrashControl", '/v', 'CrashDumpEnabled', '/t', 'REG_DWORD', '/d', '3', '/f')
    }

    # 8. [可选] 硬件虚拟化强隔离模式：激活 VBS + HVCI 内存完整性硬件页表保护（用 CPU 二级页表强制锁死 Ring 0 代码页与可执行池）
    if ($global:enableStrictHvci) {
        $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\DeviceGuard", '/v', 'EnableVirtualizationBasedSecurity', '/t', 'REG_DWORD', '/d', '1', '/f')
        $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\DeviceGuard", '/v', 'RequirePlatformSecurityFeatures', '/t', 'REG_DWORD', '/d', '1', '/f')
        $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\DeviceGuard", '/v', 'Locked', '/t', 'REG_DWORD', '/d', '0', '/f')
        $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity", '/v', 'Enabled', '/t', 'REG_DWORD', '/d', '1', '/f')
        $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity", '/v', 'Locked', '/t', 'REG_DWORD', '/d', '0', '/f')
        $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity", '/v', 'WasEnabledBy', '/t', 'REG_DWORD', '/d', '2', '/f')
    }
}

# 启用 IOMMU 硬件级内核 DMA 保护策略（支持并开启 VT-d / AMD IOMMU 的主板自动隔离 PCIe 外设 DMA 物理内存读写，老主板自动无感忽略）
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\Kernel DMA Protection', '/v', 'DeviceEnumerationPolicy', '/t', 'REG_DWORD', '/d', '0', '/f')

# 配置本地进程崩溃异常沙箱隔离：禁止向微软上传错误报告遥测，但完整保留本地异常接管机制以防单进程崩溃失控扩散
$werPolicyKey = 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting'
$null = Invoke-RegSilent @('add', $werPolicyKey, '/v', 'DontSendAdditionalData', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', $werPolicyKey, '/v', 'DisableArchive', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', $werPolicyKey, '/v', 'ConfigureArchive', '/t', 'REG_DWORD', '/d', '0', '/f')

if ($global:enableStrictHvci) {
    Write-Host "[完成] 内核标准防越界加固 + VBS/HVCI 硬件虚拟化强隔离已部署完毕。" -ForegroundColor Green
} else {
    Write-Host "[完成] 内核标准防越界加固（漏洞驱动黑名单 / IOMMU-DMA / NVMe-HMB / 服务拆分隔离）已部署完毕。" -ForegroundColor Green
}

Write-Host "Bypassing system requirements(on the system image):"
$null = Invoke-RegSilent @('add', 'HKLM\zDEFAULT\Control Panel\UnsupportedHardwareNotificationCache', '/v', 'SV1', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zDEFAULT\Control Panel\UnsupportedHardwareNotificationCache', '/v', 'SV2', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Control Panel\UnsupportedHardwareNotificationCache', '/v', 'SV1', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Control Panel\UnsupportedHardwareNotificationCache', '/v', 'SV2', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSYSTEM\Setup\LabConfig', '/v', 'BypassCPUCheck', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSYSTEM\Setup\LabConfig', '/v', 'BypassRAMCheck', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSYSTEM\Setup\LabConfig', '/v', 'BypassSecureBootCheck', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSYSTEM\Setup\LabConfig', '/v', 'BypassStorageCheck', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSYSTEM\Setup\LabConfig', '/v', 'BypassTPMCheck', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSYSTEM\Setup\MoSetup', '/v', 'AllowUpgradesWithUnsupportedTPMOrCPU', '/t', 'REG_DWORD', '/d', '1', '/f')

Write-Host "Disabling Sponsored Apps:"
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'OemPreInstalledAppsEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'PreInstalledAppsEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'SilentInstalledAppsEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\CloudContent', '/v', 'DisableWindowsConsumerFeatures', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'ContentDeliveryAllowed', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\PolicyManager\current\device\Start', '/v', 'ConfigureStartPins', '/t', 'REG_SZ', '/d', '{"pinnedList": [{}]}', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'FeatureManagementEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'PreInstalledAppsEverEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'SoftLandingEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'SubscribedContentEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'SubscribedContent-310093Enabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'SubscribedContent-338388Enabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'SubscribedContent-338389Enabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'SubscribedContent-338393Enabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'SubscribedContent-353694Enabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'SubscribedContent-353696Enabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', '/v', 'SystemPaneSuggestionsEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\PushToInstall', '/v', 'DisablePushToInstall', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\MRT', '/v', 'DontOfferThroughWUAU', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Remove-OfflineRegKey -SubKey 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager\Subscriptions'
$null = Remove-OfflineRegKey -SubKey 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager\SuggestedApps'
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\CloudContent', '/v', 'DisableConsumerAccountStateContent', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\CloudContent', '/v', 'DisableCloudOptimizedContent', '/t', 'REG_DWORD', '/d', '1', '/f')

if ($global:windowsFamily -eq 'Windows 11') {
    Write-Host "Enabling local-account OOBE path (Windows 11):"
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\OOBE', '/v', 'BypassNRO', '/t', 'REG_DWORD', '/d', '1', '/f')
}

Write-Host "Disabling Reserved Storage:"
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\ReserveManager', '/v', 'ShippedWithReserves', '/t', 'REG_DWORD', '/d', '0', '/f')
Write-Host "Disabling BitLocker Device Encryption"
foreach ($cs in $offlineControlSets) {
    $null = Invoke-RegSilent @('add', "HKLM\zSYSTEM\$cs\Control\BitLocker", '/v', 'PreventDeviceEncryption', '/t', 'REG_DWORD', '/d', '1', '/f')
}

if ($global:windowsFamily -eq 'Windows 11') {
    Write-Host "Disabling Windows 11 Chat/Widgets taskbar entry points:"
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\Windows Chat', '/v', 'ChatIcon', '/t', 'REG_DWORD', '/d', '3', '/f')
    $null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced', '/v', 'TaskbarMn', '/t', 'REG_DWORD', '/d', '0', '/f')
}

Write-Host "Disabling OneDrive folder backup"
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\OneDrive', '/v', 'DisableFileSyncNGSC', '/t', 'REG_DWORD', '/d', '1', '/f')

Write-Host "Disabling Telemetry:"
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo', '/v', 'Enabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\Privacy', '/v', 'TailoredExperiencesWithDiagnosticDataEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy', '/v', 'HasAccepted', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Input\TIPC', '/v', 'Enabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\InputPersonalization', '/v', 'RestrictImplicitInkCollection', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\InputPersonalization', '/v', 'RestrictImplicitTextCollection', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\InputPersonalization\TrainedDataStore', '/v', 'HarvestContacts', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zNTUSER\Software\Microsoft\Personalization\Settings', '/v', 'AcceptedPrivacyPolicy', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\DataCollection', '/v', 'AllowTelemetry', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Set-OfflineServiceStart -ServiceName 'dmwappushservice' -StartType 4

if ($global:windowsFamily -eq 'Windows 11') {
    Write-Host "Disabling Windows 11 Dev Home/Outlook provisioning and Copilot:"
    foreach ($appName in @('OutlookUpdate', 'DevHomeUpdate')) {
        $null = Invoke-RegSilent @('add', "HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Orchestrator\UScheduler\$appName", '/v', 'workCompleted', '/t', 'REG_DWORD', '/d', '1', '/f')
        $null = Remove-OfflineRegKey -SubKey "HKLM\zSOFTWARE\Microsoft\WindowsUpdate\Orchestrator\UScheduler_Oobe\$appName"
    }
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsCopilot', '/v', 'TurnOffWindowsCopilot', '/t', 'REG_DWORD', '/d', '1', '/f')
}
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Edge', '/v', 'HubsSidebarEnabled', '/t', 'REG_DWORD', '/d', '0', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\Explorer', '/v', 'DisableSearchBoxSuggestions', '/t', 'REG_DWORD', '/d', '1', '/f')
Write-Host "Prevents installation of Teams:"
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Teams', '/v', 'DisableInstallation', '/t', 'REG_DWORD', '/d', '1', '/f')
Write-Host "Prevent installation of New Outlook:"
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\Windows Mail', '/v', 'PreventRun', '/t', 'REG_DWORD', '/d', '1', '/f')

# ----------------- 2.5 Edge 策略拦截与 Defender 禁用 -----------------
Write-Host "Disabling Edge at policy level (Defender: disable-only)..." -ForegroundColor Yellow

$null = Remove-OfflineRegKey -SubKey 'HKLM\zSOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge'
$null = Remove-OfflineRegKey -SubKey 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge'
$edgeServices = @('edgeupdate', 'edgeupdatem', 'MicrosoftEdgeElevationService')
foreach ($svc in $edgeServices) {
    foreach ($cs in $offlineControlSets) {
        $null = Remove-OfflineRegKey -SubKey "HKLM\zSYSTEM\$cs\Services\$svc"
    }
}
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\EdgeUpdate', '/v', 'DoNotUpdateToEdgeWithChromium', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\EdgeUpdate', '/v', 'UpdateDefault', '/t', 'REG_DWORD', '/d', '0', '/f')

$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows Defender', '/v', 'DisableAntiSpyware', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows Defender', '/v', 'DisableAntiVirus', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection', '/v', 'DisableBehaviorMonitoring', '/t', 'REG_DWORD', '/d', '1', '/f')
$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows Defender\Features', '/v', 'TamperProtection', '/t', 'REG_DWORD', '/d', '0', '/f')
# 仅禁用用户态服务与网络检查驱动；保留 Start=0 的内核 ELAM 引导桩 WdBoot（WinDefend 禁用后其引导完即刻卸载占 0 内存，强改 4 易在 VBS/休眠唤醒时触发蓝屏）
$defenderServices = @("SecurityHealthService", "WinDefend", "WdNisSvc", "WdNisDrv", "WdFilter", "Sense")
foreach ($svc in $defenderServices) {
    $null = Set-OfflineServiceStart -ServiceName $svc -StartType 4
}
if (Test-OfflineRegKey -SubKey 'zSYSTEM\ControlSet001\Services\WdBoot') {
    $wdBootSys = Join-Path $scratchDir "Windows\System32\drivers\WdBoot.sys"
    if (Test-Path -LiteralPath $wdBootSys -PathType Leaf) {
        $null = Set-OfflineServiceStart -ServiceName 'WdBoot' -StartType 0
    }
}

$null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer', '/v', 'SettingsPageVisibility', '/t', 'REG_SZ', '/d', 'hide:virus;windowsupdate', '/f')

# ----------------- 计划任务定义删除（兼容 NTLite 已删除任务） -----------------
Write-Host "Deleting scheduled task definition files..."
$tasksPath = "$scratchDir\Windows\System32\Tasks"
$targetTaskPaths = @(
    "$tasksPath\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser",
    "$tasksPath\Microsoft\Windows\Customer Experience Improvement Program",
    "$tasksPath\Microsoft\Windows\Application Experience\ProgramDataUpdater",
    "$tasksPath\Microsoft\Windows\Chkdsk\Proxy",
    "$tasksPath\Microsoft\Windows\Windows Error Reporting\QueueReporting"
)
foreach ($tp in $targetTaskPaths) {
    if (Test-Path -LiteralPath $tp) {
        Remove-Item -LiteralPath $tp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
Write-Host "Task files have been deleted."

# ----------------- Windows Update 策略差异化处理 -----------------
if ($global:trimMode -eq "2") {
    # --------------------------------------------------------------------------
    # 极限模式：保留原有极限彻底断网阻断策略 (仅当服务存在时修改服务项)
    # --------------------------------------------------------------------------
    Write-Host ">>> [极限压榨模式] 彻底物理截断 Windows Update (服务设为4 + 伪造本地服务器)..." -ForegroundColor Yellow
    if (Test-OfflineRegKey -SubKey 'zSYSTEM\ControlSet001\Services\wuauserv') {
        $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce', '/v', 'StopWUPostOOBE1', '/t', 'REG_SZ', '/d', 'net stop wuauserv', '/f')
        $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce', '/v', 'StopWUPostOOBE2', '/t', 'REG_SZ', '/d', 'sc stop wuauserv', '/f')
        $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce', '/v', 'StopWUPostOOBE3', '/t', 'REG_SZ', '/d', 'sc config wuauserv start= disabled', '/f')
        $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce', '/v', 'DisbaleWUPostOOBE1', '/t', 'REG_SZ', '/d', 'reg add HKLM\SYSTEM\CurrentControlSet\Services\wuauserv /v Start /t REG_DWORD /d 4 /f', '/f')
        $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce', '/v', 'DisbaleWUPostOOBE2', '/t', 'REG_SZ', '/d', 'reg add HKLM\SYSTEM\ControlSet001\Services\wuauserv /v Start /t REG_DWORD /d 4 /f', '/f')
    }
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate', '/v', 'DoNotConnectToWindowsUpdateInternetLocations', '/t', 'REG_DWORD', '/d', '1', '/f')
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate', '/v', 'DisableWindowsUpdateAccess', '/t', 'REG_DWORD', '/d', '1', '/f')
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate', '/v', 'WUServer', '/t', 'REG_SZ', '/d', 'localhost', '/f')
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate', '/v', 'WUStatusServer', '/t', 'REG_SZ', '/d', 'localhost', '/f')
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate', '/v', 'UpdateServiceUrlAlternate', '/t', 'REG_SZ', '/d', 'localhost', '/f')
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU', '/v', 'UseWUServer', '/t', 'REG_DWORD', '/d', '1', '/f')
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\OOBE', '/v', 'DisableOnline', '/t', 'REG_DWORD', '/d', '1', '/f')
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU', '/v', 'NoAutoUpdate', '/t', 'REG_DWORD', '/d', '1', '/f')

    $null = Set-OfflineServiceStart -ServiceName 'wuauserv' -StartType 4
    $null = Set-OfflineServiceStart -ServiceName 'UsoSvc' -StartType 4
    $null = Set-OfflineServiceStart -ServiceName 'WaaSMedicSVC' -StartType 4
} else {
    # --------------------------------------------------------------------------
    # 普通健康模式：静默防打扰 + 按需触发 (Start=3 手动)
    # --------------------------------------------------------------------------
    Write-Host "   [普通健康模式] 配置 Windows Update 为防打扰按需模式（保留应用商店与外设自动拉取驱动链路）..." -ForegroundColor Green

    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU', '/v', 'NoAutoUpdate', '/t', 'REG_DWORD', '/d', '0', '/f')
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU', '/v', 'AUOptions', '/t', 'REG_DWORD', '/d', '2', '/f')
    $null = Invoke-RegSilent @('add', 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU', '/v', 'NoAutoRebootWithLoggedOnUsers', '/t', 'REG_DWORD', '/d', '1', '/f')

    $null = Set-OfflineServiceStart -ServiceName 'wuauserv' -StartType 3
    $null = Set-OfflineServiceStart -ServiceName 'UsoSvc' -StartType 3
    $null = Set-OfflineServiceStart -ServiceName 'WaaSMedicSVC' -StartType 3
}

# ==============================================================================
# 3. 卸载并释放离线配置单元
# ==============================================================================
Write-Host "Unmounting Registry..."
foreach ($h in @("HKLM\zSOFTWARE", "HKLM\zNTUSER", "HKLM\zDEFAULT", "HKLM\zSYSTEM")) {
    Safely-UnloadHive -HiveName $h | Out-Null
}

# ==============================================================================
# 4. 重新装载 SYSTEM 单元以精炼多余服务实体 (打印与核心蓝牙绝对豁免)
# ==============================================================================
Write-Host "Loading registry hives to clean services..."
& reg.exe load HKLM\zSYSTEM "$scratchDir\Windows\System32\config\SYSTEM" 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "[严重错误] 重新装载 SYSTEM 配置单元失败，退出码 $LASTEXITCODE，服务精炼阶段中止。" -ForegroundColor Red
    if ($global:transcriptActive) { Stop-Transcript }
    pause
    exit 1
}

$serviceControlSets = Get-OfflineControlSets -SystemHiveMount 'zSYSTEM'

# ----------------- 核心关键保障：确保存在的 Spooler 服务配置健康 -----------------
$spoolerUpdated = Set-OfflineServiceStart -ServiceName 'Spooler' -StartType 2
$null = Set-OfflineServiceStart -ServiceName 'PrintNotify' -StartType 3
if ($spoolerUpdated) {
    Write-Host ">>> [打印保障] 已锁定 Print Spooler 服务为自动启动 (Start=2)。" -ForegroundColor Green
} else {
    Write-Host ">>> [提示] 目标映像中未检测到 Print Spooler 服务（可能已由 NTLite 移除），跳过启动项设置。" -ForegroundColor DarkYellow
}

# ----------------- 服务移除/精简差异化处理 -----------------
# 关键保护：双模式均不再物理强删 WerSvc 与 PcaSvc 服务注册表实体，改为保持按需手动 (Start=3，闲置 0 内存)，
# 确保任意用户态进程或 WUDFHost 驱动宿主发生异常崩溃时可由本地异常过滤器安全接管回收，防止演变为连锁蓝屏！
$null = Set-OfflineServiceStart -ServiceName 'WerSvc' -StartType 3
$null = Set-OfflineServiceStart -ServiceName 'PcaSvc' -StartType 3

if ($global:trimMode -eq "2") {
    $servicesToRemove = @(
        'Fax', 'RemoteRegistry', 'diagsvc',
        'MapsBroker', 'WalletService', 'BthAvctpSvc',
        'BluetoothUserService', 'edgeupdate', 'edgeupdatem', 'MicrosoftEdgeElevationService'
    )
    $removedSvcCount = 0
    foreach ($service in $servicesToRemove) {
        $svcDeleted = $false
        foreach ($cs in $serviceControlSets) {
            if (Remove-OfflineRegKey -SubKey "HKLM\zSYSTEM\$cs\Services\$service") {
                $svcDeleted = $true
            }
        }
        if ($svcDeleted) {
            $removedSvcCount++
            Write-Host "   [极限瘦身] 已移除多余服务实体: $service" -ForegroundColor DarkGray
        }
    }
    Write-Host "   [极限瘦身] 服务精炼完成（本次清理 $removedSvcCount 个，其余已由前置精简移除）。" -ForegroundColor DarkGray
} else {
    Write-Host "   [普通健康模式] 保留蓝牙核心服务 (BthAvctpSvc, BluetoothUserService) 与打印核心服务。" -ForegroundColor Green

    $null = Set-OfflineServiceStart -ServiceName 'BthAvctpSvc' -StartType 3

    $safeToRemoveServices = @('RemoteRegistry', 'edgeupdate', 'edgeupdatem', 'MicrosoftEdgeElevationService')
    $removedSvcCount = 0
    foreach ($service in $safeToRemoveServices) {
        $svcDeleted = $false
        foreach ($cs in $serviceControlSets) {
            if (Remove-OfflineRegKey -SubKey "HKLM\zSYSTEM\$cs\Services\$service") {
                $svcDeleted = $true
            }
        }
        if ($svcDeleted) {
            $removedSvcCount++
            Write-Host "   [健康清理] 已移除无用服务: $service" -ForegroundColor DarkGray
        }
    }
    if ($removedSvcCount -eq 0) {
        Write-Host "   [健康清理] 目标无用服务此前已由 NTLite 等前置工具清理完毕。" -ForegroundColor DarkGray
    }
}

Safely-UnloadHive -HiveName "HKLM\zSYSTEM" | Out-Null

Write-Host "[完成] 离线注册表配置与服务配置精炼全部就绪。" -ForegroundColor Green
