# ==============================================================================
#  Windows 10/11 Builder - [模块 4/11] 预装应用与系统包精简 (src/03-RemovePackages.ps1)
#  [重构核心]：
#   1. 打印生态绝对保护：双模式下均不再移除 Printing-PMCPPC 打印管理包。
#   2. 普通模式 (健康精简)：
#      - 保留所有多媒体扩展解码器 (AV1, HEIF, HEVC, WebP)。
#      - 保留 Xbox 游戏服务架构与手柄联动组件。
#      - 保留 Windows Hello 生物识别 (人脸与指纹引导)。
#      - 保留 CJK (日韩繁) 输入法与基础 OCR 语言包。
#      - 保留 OpenSSH 客户端等开发调试组件。
#      - 仅通过官方 API 移除纯粹的无用推广及预装垃圾，不粉碎底层物理目录。
#   3. 极限模式 (极限压榨)：
#      - 保留原有激进粉碎逻辑与极窄组件库，但绝对豁免打印相关组件。
#   4. NTLite 预精简母盘深度兼容：
#      - 针对已被 NTLite 预先移除的推广 AppX，自动补齐 Deprovisioned 防重装标记
#        及残留关联清理清单，防止 OOBE 联网或累积更新死灰复燃。
#      - FOD 功能包采用“主包优先 + 动态重扫过滤附属子包”两阶段卸载，彻底消除
#        语言包/WOW64 附属包报 DISM 0x800F0805 (-2146498555) 无效警告与冗余耗时。
# ==============================================================================

Write-Host "`n[步骤 4/11] 正在识别 Windows 版本、探查映像主语言并执行预装应用与功能包精简..." -ForegroundColor Cyan

# ----------------- 0. Windows 版本探针（优先 DISM，回退离线注册表以兼容极限 NTLite 映像） -----------------
function Get-OfflineWindowsRelease {
    param([Parameter(Mandatory = $true)][string]$ImagePath)

    $kernelPath = Join-Path $ImagePath "Windows\System32\ntoskrnl.exe"
    if (-not (Test-Path -LiteralPath $kernelPath -PathType Leaf)) {
        throw "无法识别目标映像：缺少内核文件 ($kernelPath)。"
    }

    $kernelVersion = (Get-Item -LiteralPath $kernelPath -ErrorAction Stop).VersionInfo
    $build = [int]$kernelVersion.FileBuildPart
    if ($build -lt 10240) {
        $versionMatch = [regex]::Match([string]$kernelVersion.FileVersion, '^\d+\.\d+\.(\d+)')
        if ($versionMatch.Success) { $build = [int]$versionMatch.Groups[1].Value }
    }
    if ($build -lt 10240) {
        throw "无法从 ntoskrnl.exe 读取有效的 Windows build: $($kernelVersion.FileVersion)"
    }

    $edition = $null
    $editionOutput = & dism.exe /English "/Image:$ImagePath" /Get-CurrentEdition 2>&1
    $editionExitCode = $LASTEXITCODE
    if ($editionExitCode -eq 0) {
        $editionText = ($editionOutput -join "`n")
        $editionMatch = [regex]::Match($editionText, '(?m)^\s*Current Edition\s*:\s*(.+?)\s*$')
        if ($editionMatch.Success) {
            $edition = $editionMatch.Groups[1].Value.Trim()
        }
    }

    # 回退：若 NTLite 裁剪了 CBS Edition 元数据导致 DISM 读取失败，从离线 SOFTWARE 读取 EditionID
    if ([string]::IsNullOrWhiteSpace($edition)) {
        $softHivePath = Join-Path $ImagePath "Windows\System32\config\SOFTWARE"
        if (Test-Path -LiteralPath $softHivePath -PathType Leaf) {
            & reg.exe load HKLM\zSOFTPROBE "$softHivePath" 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                try {
                    $cvOut = & reg.exe query "HKLM\zSOFTPROBE\Microsoft\Windows NT\CurrentVersion" /v EditionID 2>&1
                    foreach ($line in ($cvOut -split '\r?\n')) {
                        if ($line -match 'EditionID\s+REG_SZ\s+(.+)$') {
                            $edition = $Matches[1].Trim()
                            break
                        }
                    }
                    $instOut = & reg.exe query "HKLM\zSOFTPROBE\Microsoft\Windows NT\CurrentVersion" /v InstallationType 2>&1
                    foreach ($line in ($instOut -split '\r?\n')) {
                        if ($line -match 'InstallationType\s+REG_SZ\s+(.+)$' -and $Matches[1].Trim() -match 'Server') {
                            $edition = "$edition (Server)"
                            break
                        }
                    }
                } finally {
                    Safely-UnloadHive -HiveName "HKLM\zSOFTPROBE" | Out-Null
                }
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($edition)) {
        $detail = ($editionOutput | Out-String).Trim()
        throw "无法识别目标映像 Edition (DISM 退出码 $editionExitCode): $detail"
    }
    if ($edition -match 'Server') {
        throw "检测到 Windows Server 映像 ($edition)；本工具仅支持 Windows 10/11 客户端映像。"
    }

    $family = if ($build -ge 22000) { 'Windows 11' } else { 'Windows 10' }
    return [pscustomobject]@{
        Family         = $family
        Build          = $build
        DisplayVersion = [string]$kernelVersion.ProductVersion
        ProductName    = [string]$kernelVersion.ProductName
        EditionID      = $edition
    }
}

$global:targetWindows = Get-OfflineWindowsRelease -ImagePath $scratchDir
$global:windowsFamily = $global:targetWindows.Family
$global:windowsBuild = $global:targetWindows.Build
$releaseLabel = if ($global:targetWindows.DisplayVersion) { "，版本 $($global:targetWindows.DisplayVersion)" } else { "" }
Write-Host "   [自动适配] 检测到 $($global:windowsFamily) build $($global:windowsBuild)$releaseLabel，Edition: $($global:targetWindows.EditionID)" -ForegroundColor Green

# ----------------- 1. 语言探针（DISM 离线操作，对文件夹模式有效） -----------------
$matchedLang = $false
try {
    $imageIntl = & dism.exe /English /Get-Intl "/Image:$scratchDir" 2>&1
    if ($LASTEXITCODE -eq 0) {
        foreach ($line in ($imageIntl -split '\r?\n')) {
            if ($line -match 'Default system UI language\s*:\s*([a-zA-Z]{2}-[a-zA-Z]{2})') {
                $global:languageCode = $Matches[1].Trim()
                $matchedLang = $true
                break
            }
        }
    }
} catch {}
if (-not $matchedLang) { $global:languageCode = "zh-CN" }

# ----------------- 1.1 架构探针（文件夹模式与通用自适应） -----------------
function Get-ArchitectureFromPe {
    param([string]$ExePath)
    try {
        if (-not (Test-Path -LiteralPath $ExePath)) { return $null }
        $fs = [System.IO.File]::Open($ExePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            if ($fs.Length -lt 0x40) { return $null }
            $buffer = New-Object byte[] 0x400
            $read = $fs.Read($buffer, 0, $buffer.Length)
            if ($read -lt 0x40) { return $null }
            if ($buffer[0] -ne 0x4D -or $buffer[1] -ne 0x5A) { return $null }
            $e_lfanew = [BitConverter]::ToInt32($buffer, 0x3C)
            if ($e_lfanew -lt 0 -or $e_lfanew -gt ($read - 6)) { return $null }
            if ($buffer[$e_lfanew] -ne 0x50 -or $buffer[$e_lfanew + 1] -ne 0x45 -or
                $buffer[$e_lfanew + 2] -ne 0x00 -or $buffer[$e_lfanew + 3] -ne 0x00) { return $null }
            $machine = [BitConverter]::ToUInt16($buffer, $e_lfanew + 4)
            switch ($machine) {
                0x8664 { return 'amd64' }
                0xAA64 { return 'arm64' }
                0x014C { return 'x86'   }
                0x0200 { return 'ia64'  }
                default { return $null }
            }
        } finally {
            $fs.Dispose()
        }
    } catch {
        return $null
    }
}

$matchedArch = $false
$global:architecture = $null

$destWimPath = Join-Path $sourcesDir "install.wim"
if (Test-Path -LiteralPath $destWimPath) {
    $imageInfo = & dism.exe /English /Get-WimInfo "/wimFile:$destWimPath" "/index:1"
    foreach ($line in ($imageInfo -split '\r?\n')) {
        if ($line -match 'Architecture\s*:\s*(.+)$') {
            $rawArch = $Matches[1].Trim().ToLower()
            if ($rawArch -eq 'x64' -or $rawArch -eq 'amd64') { $global:architecture = 'amd64' }
            elseif ($rawArch -eq 'arm64') { $global:architecture = 'arm64' }
            elseif ($rawArch -eq 'x86') { $global:architecture = 'x86' }
            else { $global:architecture = $rawArch }
            $matchedArch = $true
            break
        }
    }
}

if (-not $matchedArch) {
    $ntoskrnlPath = Join-Path $scratchDir "Windows\System32\ntoskrnl.exe"
    $peArch = Get-ArchitectureFromPe -ExePath $ntoskrnlPath
    if ($peArch) {
        $global:architecture = $peArch
        $matchedArch = $true
        Write-Host "   [架构探针] 通过 ntoskrnl.exe PE 头识别架构: $peArch" -ForegroundColor DarkGray
    }
}

if (-not $matchedArch -or [string]::IsNullOrWhiteSpace($global:architecture)) {
    $envArch = if ($env:PROCESSOR_ARCHITECTURE) { $env:PROCESSOR_ARCHITECTURE.ToLower() } else { "" }
    if ($envArch -eq 'arm64') { $global:architecture = 'arm64' }
    elseif ($envArch -eq 'x86') { $global:architecture = 'x86' }
    else { $global:architecture = 'amd64' }
    Write-Host "   [架构探针] 回退使用环境变量/默认值: $($global:architecture)" -ForegroundColor DarkYellow
}

# ----------------- 2. 区分模式构建预装 AppX 移除清单 -----------------
# 基础推广与无用流氓软件（双模式均移除）
$baseBloatAppxPatterns = @(
    '*Zune*', '*Bing*', '*Clipchamp*', '*People*',
    '*PowerAutomate*', '*Teams*', '*Todos*', '*YourPhone*',
    '*Solitaire*', '*FeedbackHub*', '*Maps*',
    '*OfficeHub*', '*Help*', '*Family*',
    '*PeopleExperienceHost*', '*PinningConfirmationDialog*',
    '*SecureAssessmentBrowser*', '*CommunicationsApps*', '*Copilot*',
    '*Cortana*', '*MicrosoftEdge.Stable*', '*MicrosoftEdge*', '*Microsoft.MicrosoftEdge*',
    '*549981C3F5F10*'
)

# 核心依赖框架白名单（坚决不触碰：无开始菜单图标，供桌面/输入法/打开方式底层调用）
$protectedFrameworkPatterns = @(
    '*Microsoft.UI.Xaml*', '*Microsoft.VCLibs*', '*Microsoft.WindowsAppRuntime*',
    '*Microsoft.NET.Native*', '*Microsoft.Services.Store*'
)

# 系统底层壳层依赖（无独立开始菜单应用图标）
$coreShellHostPatterns = @(
    '*OneSettings*', '*UniversalTelemetryClient*',
    '*Windows.ShellExperience*', '*Windows.CloudExperienceHost*'
)

if ($global:removeAllAppx) {
    # 清空全部现代 APP 模式：移除包括商店、终端、新版记事本、新版画图、照片、计算器、截图、安全中心界面、小组件、Xbox 等一切现代应用
    $targetAppxPatterns = @('*')
    # 仅保留无任何界面与图标的 HEIF 底层图像解码桩（约 1.5MB，AppListEntry=none），
    # 防止 DISM 在移除最后一个预装应用时连带垃圾回收 Microsoft.VCLibs.140.00 导致“打开方式”与输入法失效
    $protectedFrameworkPatterns += @('*HEIFImageExtension*')
    $installDependencyPatterns = $coreShellHostPatterns
} elseif ($global:trimMode -eq "2") {
    # 极限压榨模式：额外移除游戏核心组件、现代多媒体扩展、系统录音机与相机
    $targetAppxPatterns = $baseBloatAppxPatterns + @(
        '*Gaming*',
        '*SoundRecorder*',
        '*Camera*',
        '*Alarms*',
        '*QuickAssist*',
        '*AV1VideoExtension*',
        '*HEIFImageExtension*',
        '*HEVCVideoExtension*',
        '*WebpImageExtension*'
    )
    $installDependencyPatterns = $coreShellHostPatterns
} else {
    # 普通健康模式：严格保护游戏架构、影音解码、相机、录音机、快速助手
    $targetAppxPatterns = $baseBloatAppxPatterns
    $installDependencyPatterns = $coreShellHostPatterns + @(
        '*CrossDevice*', '*Client.WebExperience*', '*UEV*', '*WindowsFeedbackHub*'
    )
}

$provisionedPackages = @()
try {
    $provisionedPackages = @(Get-AppxProvisionedPackage -Path $scratchDir -ErrorAction Stop)
} catch {
    Write-Host "   [提示] AppX 预配接口未返回列表（目标映像可能已被 NTLite 深度裁剪 AppX 组件）。" -ForegroundColor DarkYellow
    $provisionedPackages = @()
}

$appxToRemove = @()
$appxToKeep = @()

foreach ($pkg in $provisionedPackages) {
    $isProtected = $false
    foreach ($prot in $protectedFrameworkPatterns) {
        if ($pkg.PackageName -like $prot) { $isProtected = $true; break }
    }
    if ($isProtected) { $appxToKeep += $pkg; continue }

    if ($global:trimMode -ne "2" -or $global:removeAllAppx) {
        $isInstallDep = $false
        foreach ($dep in $installDependencyPatterns) {
            if ($pkg.PackageName -like $dep) { $isInstallDep = $true; break }
        }
        if ($isInstallDep) { $appxToKeep += $pkg; continue }
    }

    $matchedTarget = $false
    foreach ($pattern in $targetAppxPatterns) {
        if ($pkg.PackageName -like $pattern) {
            $appxToRemove += $pkg
            $matchedTarget = $true
            break
        }
    }
    if (-not $matchedTarget) {
        $appxToKeep += $pkg
    }
}

Write-Host "   [框架保护] 映像内保留 $($appxToKeep.Count) 个核心底层运行库框架组件。" -ForegroundColor DarkGray
Write-Host "   [准备移除] 检测到 $($appxToRemove.Count) 个预装现代应用符合当前清理规则。" -ForegroundColor Yellow
if ($appxToRemove.Count -eq 0) {
    Write-Host "   [提示] 未发现待卸载现代应用（目标映像可能已经过 NTLite 等前置工具清空）。" -ForegroundColor DarkGray
}

$appxExeMap = @{
    'Microsoft.WindowsStore'         = @('WinStore.App.exe')
    'Microsoft.DesktopAppInstaller'  = @('AppInstaller.exe', 'winget.exe')
    'Microsoft.WindowsTerminal'      = @('wt.exe', 'WindowsTerminal.exe')
    'Microsoft.WindowsNotepad'       = @('Notepad.exe')
    'Microsoft.Paint'                = @('mspaint.exe')
    'Microsoft.WindowsCalculator'    = @('CalculatorApp.exe', 'Calculator.exe')
    'Microsoft.Windows.Photos'       = @('Photos.exe', 'Microsoft.Photos.exe')
    'Microsoft.ScreenSketch'         = @('SnippingTool.exe', 'ScreenSketch.exe')
    'Microsoft.People'               = @('People.exe')
    'Microsoft.WindowsMaps'          = @('Maps.exe')
    'Microsoft.MicrosoftStickyNotes' = @('Microsoft.MicrosoftStickyNotes.exe')
    'Microsoft.WindowsAlarms'        = @('WindowsAlarms.exe')
    'Microsoft.WindowsSoundRecorder' = @('WindowsSoundRecorder.exe')
    'Microsoft.ZuneMusic'            = @('Microsoft.ZuneMusic.exe', 'MediaPlayer.exe')
    'Microsoft.ZuneVideo'            = @('Microsoft.ZuneVideo.exe', 'Video.UI.exe')
    'Microsoft.BingNews'             = @('Microsoft.BingNews.exe')
    'Microsoft.BingWeather'          = @('Microsoft.BingWeather.exe')
    'Microsoft.WindowsCamera'        = @('WindowsCamera.exe')
    'Microsoft.GamingApp'            = @('XboxPcApp.exe')
    'Microsoft.XboxGamingOverlay'    = @('GameBar.exe')
    'Microsoft.MicrosoftEdge.Stable' = @('msedge.exe', 'MicrosoftEdge.exe')
    'Microsoft.MicrosoftEdge'        = @('MicrosoftEdge.exe')
    'Microsoft.549981C3F5F10'        = @('Cortana.exe')
}

$removedPackageNames = New-Object System.Collections.Generic.List[string]
$global:removedAppxExeNames = New-Object System.Collections.Generic.List[string]
$global:deprovisionedAppxFamilies = New-Object System.Collections.Generic.List[string]

foreach ($package in $appxToRemove) {
    Write-Host "   正在移除应用: $($package.DisplayName)" -ForegroundColor DarkGray
    $removeSucceeded = $false
    try {
        $null = Remove-AppxProvisionedPackage -Path $scratchDir -PackageName $package.PackageName -ErrorAction Stop
        $removeSucceeded = $true
    } catch {
        Write-Host "   [警告] 应用移除失败，跳过其残留清理和防重装标记: $($package.PackageName) ($_ )" -ForegroundColor DarkYellow
    }
    if (-not $removeSucceeded) { continue }
    $removedPackageNames.Add($package.PackageName)

    $familyName = $null
    $pkgParts = $package.PackageName -split '_'
    if ($pkgParts.Count -ge 2) {
        $firstPart = $pkgParts[0]
        $lastPart = $pkgParts[-1]
        if ($lastPart -match '^[a-z0-9]{13}$') {
            $familyName = "$($firstPart)_$($lastPart)"
        }
    }

    if ($familyName -and -not $global:deprovisionedAppxFamilies.Contains($familyName)) {
        $global:deprovisionedAppxFamilies.Add($familyName)
    }

    foreach ($mapKey in $appxExeMap.Keys) {
        if ($package.PackageName -like "*$mapKey*") {
            foreach ($exeName in $appxExeMap[$mapKey]) {
                if (-not $global:removedAppxExeNames.Contains($exeName)) {
                    $global:removedAppxExeNames.Add($exeName)
                }
            }
            break
        }
    }
}

# ----------------- 2.05 针对 NTLite 预精简母盘补齐防重装标记与孤立关联清理 -----------------
# 说明：若映像此前已由 NTLite 移除推广应用，Get-AppxProvisionedPackage 不会再返回它们；
# 此处核对当前存活应用列表，仅为“确实已不存在于映像中”的目标推广应用补写 Deprovisioned 标记，
# 严防系统装机联网或安装累积更新时自动重下已精简组件。
$survivingPkgNames = @(
    $provisionedPackages |
        Where-Object { -not $removedPackageNames.Contains($_.PackageName) } |
        ForEach-Object { $_.PackageName }
)
$windowsAppsCheckDir = Join-Path $scratchDir "Program Files\WindowsApps"
$survivingWinAppsDirs = @(
    if (Test-Path -LiteralPath $windowsAppsCheckDir) {
        Get-ChildItem -LiteralPath $windowsAppsCheckDir -Directory -ErrorAction SilentlyContinue |
            Where-Object { -not $removedPackageNames.Contains($_.Name) } |
            ForEach-Object { $_.Name }
    }
)

$baselineBloatFamilies = @(
    'Clipchamp.Clipchamp_yxz26nhyzhsrt',
    'Microsoft.549981C3F5F10_8wekyb3d8bbwe',
    'Microsoft.BingNews_8wekyb3d8bbwe',
    'Microsoft.BingSearch_8wekyb3d8bbwe',
    'Microsoft.BingWeather_8wekyb3d8bbwe',
    'Microsoft.Copilot_8wekyb3d8bbwe',
    'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe',
    'Microsoft.GamingApp_8wekyb3d8bbwe',
    'Microsoft.GetHelp_8wekyb3d8bbwe',
    'Microsoft.Getstarted_8wekyb3d8bbwe',
    'Microsoft.MicrosoftOfficeHub_8wekyb3d8bbwe',
    'Microsoft.MicrosoftSolitaireCollection_8wekyb3d8bbwe',
    'Microsoft.MicrosoftStickyNotes_8wekyb3d8bbwe',
    'Microsoft.OutlookForWindows_8wekyb3d8bbwe',
    'Microsoft.Paint_8wekyb3d8bbwe',
    'Microsoft.People_8wekyb3d8bbwe',
    'Microsoft.PowerAutomateDesktop_8wekyb3d8bbwe',
    'Microsoft.ScreenSketch_8wekyb3d8bbwe',
    'Microsoft.SecHealthUI_8wekyb3d8bbwe',
    'Microsoft.StorePurchaseApp_8wekyb3d8bbwe',
    'Microsoft.Todos_8wekyb3d8bbwe',
    'Microsoft.Windows.DevHome_8wekyb3d8bbwe',
    'Microsoft.Windows.Photos_8wekyb3d8bbwe',
    'Microsoft.WindowsAlarms_8wekyb3d8bbwe',
    'Microsoft.WindowsCalculator_8wekyb3d8bbwe',
    'Microsoft.WindowsCamera_8wekyb3d8bbwe',
    'Microsoft.WindowsCommunicationsApps_8wekyb3d8bbwe',
    'Microsoft.WindowsFeedbackHub_8wekyb3d8bbwe',
    'Microsoft.WindowsMaps_8wekyb3d8bbwe',
    'Microsoft.WindowsNotepad_8wekyb3d8bbwe',
    'Microsoft.WindowsSoundRecorder_8wekyb3d8bbwe',
    'Microsoft.WindowsStore_8wekyb3d8bbwe',
    'Microsoft.WindowsTerminal_8wekyb3d8bbwe',
    'Microsoft.Xbox.TCUI_8wekyb3d8bbwe',
    'Microsoft.XboxGameOverlay_8wekyb3d8bbwe',
    'Microsoft.XboxGamingOverlay_8wekyb3d8bbwe',
    'Microsoft.XboxIdentityProvider_8wekyb3d8bbwe',
    'Microsoft.XboxSpeechToTextOverlay_8wekyb3d8bbwe',
    'Microsoft.YourPhone_8wekyb3d8bbwe',
    'Microsoft.ZuneMusic_8wekyb3d8bbwe',
    'Microsoft.ZuneVideo_8wekyb3d8bbwe',
    'MicrosoftCorporationII.MicrosoftFamily_8wekyb3d8bbwe',
    'MicrosoftCorporationII.QuickAssist_8wekyb3d8bbwe',
    'MicrosoftWindows.Client.WebExperience_cw5n1h2txyewy',
    'MSTeams_8wekyb3d8bbwe',
    'MicrosoftTeams_8wekyb3d8bbwe'
)

$preTrimmedFamilyCount = 0
foreach ($bf in $baselineBloatFamilies) {
    $prefix = ($bf -split '_')[0]
    $stillExists = $false
    foreach ($sp in $survivingPkgNames) {
        if ($sp -like "$prefix_*") { $stillExists = $true; break }
    }
    if (-not $stillExists) {
        foreach ($wd in $survivingWinAppsDirs) {
            if ($wd -like "$prefix_*") { $stillExists = $true; break }
        }
    }
    if (-not $stillExists -and -not $global:deprovisionedAppxFamilies.Contains($bf)) {
        $global:deprovisionedAppxFamilies.Add($bf)
        $preTrimmedFamilyCount++
    }
}

# 补充检测已被本次或前置 NTLite 移除应用的孤立可执行关联项（仅当映像中确实已无该应用时清理，绝不误伤保留应用）
$edgeExeOnDisk  = Join-Path $scratchDir "Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
$paintExeOnDisk = Join-Path $scratchDir "Windows\System32\mspaint.exe"
foreach ($mapKey in $appxExeMap.Keys) {
    $pkgStillExists = $false
    foreach ($sp in $survivingPkgNames) {
        if ($sp -like "*$mapKey*") { $pkgStillExists = $true; break }
    }
    if (-not $pkgStillExists) {
        foreach ($wd in $survivingWinAppsDirs) {
            if ($wd -like "$mapKey_*") { $pkgStillExists = $true; break }
        }
    }
    if ($pkgStillExists) { continue }

    if ($mapKey -like '*MicrosoftEdge*' -and (Test-Path -LiteralPath $edgeExeOnDisk)) {
        continue
    }
    if ($mapKey -eq 'Microsoft.Paint' -and (Test-Path -LiteralPath $paintExeOnDisk)) {
        continue
    }

    foreach ($exeName in $appxExeMap[$mapKey]) {
        if (-not $global:removedAppxExeNames.Contains($exeName)) {
            $global:removedAppxExeNames.Add($exeName)
        }
    }
}

if ($preTrimmedFamilyCount -gt 0) {
    Write-Host "   [Deprovision] 已收集 $($global:deprovisionedAppxFamilies.Count) 个包家族名（含前置精简已移除的 $preTrimmedFamilyCount 项），将在注册表阶段写入防重装标记。" -ForegroundColor DarkGray
} else {
    Write-Host "   [Deprovision] 已收集 $($global:deprovisionedAppxFamilies.Count) 个包家族名，将在注册表阶段写入防重装标记。" -ForegroundColor DarkGray
}

# ----------------- 2.1 WindowsApps 物理残留清理（仅极限压榨模式） -----------------
if ($global:trimMode -eq "2") {
    $windowsAppsDir = Join-Path $scratchDir "Program Files\WindowsApps"
    if (Test-Path -LiteralPath $windowsAppsDir) {
        foreach ($pkgName in $removedPackageNames) {
            $candidateFolder = Join-Path $windowsAppsDir $pkgName
            if (Test-Path -LiteralPath $candidateFolder) {
                Write-Host "   粉碎残留资产目录: $pkgName" -ForegroundColor DarkGray
                & takeown.exe /F "$candidateFolder" /A /R /D Y 2>&1 | Out-Null
                & icacls.exe "$candidateFolder" /grant "*S-1-5-32-544:F" /T /C /Q 2>&1 | Out-Null
                Remove-Item -LiteralPath $candidateFolder -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
} else {
    Write-Host "   [普通健康模式] 跳过 WindowsApps 物理残留粉碎，保留组件注册表链一致性。" -ForegroundColor DarkGray
}

# ----------------- 3. SystemApps 物理粉碎（仅极限压榨模式） -----------------
if ($global:trimMode -eq "2") {
    $sysAppsPath = Join-Path $scratchDir "Windows\SystemApps"
    if (Test-Path -LiteralPath $sysAppsPath) {
        $sysAppsToDelete = @("*Cortana*", "*Edge*", "*PeopleExperienceHost*", "*SecureAssessmentBrowser*", "*549981C3F5F10*")
        foreach ($pattern in $sysAppsToDelete) {
            $items = Get-ChildItem -Path $sysAppsPath -Filter $pattern -Directory -ErrorAction SilentlyContinue
            foreach ($item in $items) {
                Write-Host "   删除 SystemApps 目录: $($item.Name)" -ForegroundColor DarkGray
                & takeown.exe /F "$($item.FullName)" /A /R /D Y 2>&1 | Out-Null
                & icacls.exe "$($item.FullName)" /grant "*S-1-5-32-544:F" /T /C /Q 2>&1 | Out-Null
                Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
} else {
    Write-Host "   [普通健康模式] 跳过 SystemApps 物理粉碎，仅依赖 AppX 官方通道卸载。" -ForegroundColor DarkGray
}

# 关键组件完整性校验
$openWithExe = Join-Path $scratchDir "Windows\System32\OpenWith.exe"
$shell32Dll  = Join-Path $scratchDir "Windows\System32\shell32.dll"
$shCoreDll   = Join-Path $scratchDir "Windows\System32\shcore.dll"
foreach ($critical in @($openWithExe, $shell32Dll, $shCoreDll)) {
    if (-not (Test-Path -LiteralPath $critical)) {
        Write-Host "[严重警告] 关键 Shell/OpenWith 组件缺失: $critical —— 目标映像可能已被前置工具过度精简！" -ForegroundColor Red
    }
}

# ----------------- 4. 移除系统底层功能包 Packages (FOD) -----------------
# 注意：双模式均已剔除 "Microsoft-Windows-Printing-PMCPPC-FoD-Package~"，确保打印管理可用！
$baseFodPatterns = @(
    "Microsoft-Windows-MediaPlayer-Package~",
    "Microsoft-Windows-WordPad-FoD-Package~",
    "Microsoft-Windows-StepsRecorder-Package~",
    "Microsoft-Windows-MSPaint-FoD-Package~",
    "Microsoft-Windows-SnippingTool-FoD-Package~",
    "Microsoft-Windows-TabletPCMath-Package~",
    "Microsoft-Windows-Xps-Xps-Viewer-Opt-Package~",
    "Microsoft-Windows-PowerShell-ISE-FOD-Package~",
    "Microsoft-Windows-Kernel-LA57-FoD-Package~",
    "Microsoft-Windows-Wallpaper-Content-Extended-FoD-Package~"
)

if ($global:trimMode -eq "2") {
    # 极限压榨模式：额外清除 Defender 客户端、生物识别、辅助工具、远程调试
    $packagePatterns = $baseFodPatterns + @(
        "OpenSSH-Client-Package~",
        "*IME-ja-jp*", "*IME-ko-kr*", "*IME-zh-tw*",
        "Windows-Defender-Client-Package~",
        "Microsoft-Windows-Hello-Face-Package~",
        "Microsoft-Windows-Hello-BioEnrollment-Package~",
        "Microsoft-Windows-BitLocker-DriveEncryption-FVE-Package~",
        "Microsoft-Windows-TPM-WMI-Provider-Package~",
        "Microsoft-Windows-Narrator-App-Package~",
        "Microsoft-Windows-Magnifier-App-Package~",
        "Microsoft-Windows-WebcamExperience-Package~",
        "Microsoft-Media-MPEG2-Decoder-Package~"
    )

    if ($global:languageCode -ne "zh-CN") {
        $packagePatterns += "Microsoft-Windows-LanguageFeatures-Handwriting-$($global:languageCode)-Package~"
        $packagePatterns += "Microsoft-Windows-LanguageFeatures-OCR-$($global:languageCode)-Package~"
    }
} else {
    # 普通健康模式：完整保留 Hello人脸/指纹、OpenSSH、日韩繁输入法、MPEG2解码等基础功能
    $packagePatterns = $baseFodPatterns
}

function Get-ActiveOfflinePackageIdentities {
    param([string]$ImageDir)
    $result = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $rawOut = & dism.exe /English "/Image:$ImageDir" /Get-Packages /Format:Table 2>&1
    if ($LASTEXITCODE -ne 0) { return $result }

    foreach ($line in ($rawOut -split '\r?\n')) {
        if ($line -notmatch '\|') { continue }
        $cols = $line -split '\|'
        if ($cols.Count -lt 2) { continue }
        $pkgId = $cols[0].Trim()
        $state = $cols[1].Trim()
        if ([string]::IsNullOrWhiteSpace($pkgId) -or $pkgId -eq 'Package Identity' -or $pkgId -match '^-+$') {
            continue
        }
        # 仅采集确实处于已安装/暂存态的包，跳过 NTLite 已移除或 Superseded 历史残影
        if ($state -in @('Installed', 'Staged', 'Install Pending')) {
            $null = $result.Add($pkgId)
        }
    }
    return $result
}

$installedPkgSet = Get-ActiveOfflinePackageIdentities -ImageDir $scratchDir
$matchedFodSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

foreach ($pkgId in $installedPkgSet) {
    foreach ($pattern in $packagePatterns) {
        if ($pkgId -like "$pattern*") {
            $null = $matchedFodSet.Add($pkgId)
            break
        }
    }
}

# 区分主功能包（无语言标签且非 wow64/arm 附属层）与附属资源子包（~zh-CN~ / ~wow64~ 等）
# 先卸载主功能包，CBS 会自动联动清理其语言包和 WOW64 子包，根治 DISM 0x800F0805 报错
$primaryFods   = New-Object System.Collections.Generic.List[string]
$satelliteFods = New-Object System.Collections.Generic.List[string]

foreach ($pkgId in ($matchedFodSet | Sort-Object)) {
    $parts = $pkgId -split '~'
    if ($parts.Count -ge 5) {
        $pArch = $parts[2].ToLower()
        $pLang = $parts[3]
        $isSubArch = ($pArch -in @('wow64', 'arm')) -and ($global:architecture -ne $pArch)
        if ([string]::IsNullOrEmpty($pLang) -and -not $isSubArch) {
            $primaryFods.Add($pkgId)
        } else {
            $satelliteFods.Add($pkgId)
        }
    } else {
        $primaryFods.Add($pkgId)
    }
}

$fodRemovedCount = 0

foreach ($packageIdentity in $primaryFods) {
    Write-Host "   正在移除 FOD 主包: $packageIdentity" -ForegroundColor DarkGray
    & dism.exe /English "/Image:$scratchDir" /Remove-Package "/PackageName:$packageIdentity" /NoRestart 2>&1 | Out-Null
    $dismRc = $LASTEXITCODE
    if ($dismRc -eq 0 -or $dismRc -eq 3010) {
        $fodRemovedCount++
    } else {
        $hexRc = ('0x{0:X8}' -f ($dismRc -band 0xFFFFFFFFL))
        if ($hexRc -eq '0x800F0805') {
            Write-Host "   [跳过] 包受前置精简或父组件约束无需独立移除 ($hexRc): $packageIdentity" -ForegroundColor DarkGray
        } else {
            Write-Host "   [警告] FOD 移除失败 (DISM $hexRc): $packageIdentity" -ForegroundColor DarkYellow
        }
    }
}

if ($satelliteFods.Count -gt 0) {
    # 主包移除后重新快照存活包列表，过滤掉已被主包自动连带卸载的语言包/WOW64 子包
    $remainingPkgSet = if ($primaryFods.Count -gt 0) { Get-ActiveOfflinePackageIdentities -ImageDir $scratchDir } else { $installedPkgSet }
    foreach ($packageIdentity in $satelliteFods) {
        if (-not $remainingPkgSet.Contains($packageIdentity)) {
            continue
        }
        Write-Host "   正在移除 FOD 附属包: $packageIdentity" -ForegroundColor DarkGray
        & dism.exe /English "/Image:$scratchDir" /Remove-Package "/PackageName:$packageIdentity" /NoRestart 2>&1 | Out-Null
        $dismRc = $LASTEXITCODE
        if ($dismRc -eq 0 -or $dismRc -eq 3010) {
            $fodRemovedCount++
        } else {
            $hexRc = ('0x{0:X8}' -f ($dismRc -band 0xFFFFFFFFL))
            if ($hexRc -in @('0x800F0805', '0x800F0806')) {
                Write-Host "   [跳过] 附属资源子包随主包联动处理或无需独立移除 ($hexRc): $packageIdentity" -ForegroundColor DarkGray
            } else {
                Write-Host "   [警告] FOD 附属包移除未完成 (DISM $hexRc): $packageIdentity" -ForegroundColor DarkYellow
            }
        }
    }
}

Write-Host "   [执行完毕] 共清理 $fodRemovedCount 个底层功能包。" -ForegroundColor Yellow
Write-Host "[完成] 应用与系统组件包移除完毕。" -ForegroundColor Green
