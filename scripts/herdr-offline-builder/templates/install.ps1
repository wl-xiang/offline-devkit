param(
    [switch]$Force,
    [switch]$KeepUpdates,
    [switch]$NoCore,
    [switch]$SkipPreflight,
    [string]$AppDir = "",
    [string]$CoreDir = ""
)

# Herdr Desktop + herdr-core offline installer / upgrader (Windows amd64).
# Zero network access: reads only sibling manifest.json and packages/ archives.
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }

function Write-Log([string]$Message) { Write-Host "[herdr-install] $Message" }
function Write-Warn([string]$Message) { Write-Host "[herdr-install][警告] $Message" }
function Die([string]$Message) { throw $Message }

$Here = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($Here)) { Die "无法确定脚本所在目录，请使用 powershell -File .\install.ps1 运行。" }
$ManifestPath = Join-Path $Here "manifest.json"
if (-not (Test-Path -LiteralPath $ManifestPath)) {
    Die "找不到 manifest.json，请完整解压整个离线包后再运行，不要只单独拷贝 install.ps1。"
}
$Manifest = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

function Quote-WinArg([string]$a) {
    if ($null -eq $a) { return '""' }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $backslashes = 0
    foreach ($ch in $a.ToCharArray()) {
        if ($ch -eq '\') {
            $backslashes++
        } elseif ($ch -eq '"') {
            [void]$sb.Append(('\' * ($backslashes * 2 + 1)))
            [void]$sb.Append('"')
            $backslashes = 0
        } else {
            if ($backslashes -gt 0) { [void]$sb.Append(('\' * $backslashes)); $backslashes = 0 }
            [void]$sb.Append($ch)
        }
    }
    if ($backslashes -gt 0) { [void]$sb.Append(('\' * ($backslashes * 2))) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Invoke-Native([string]$FilePath, [string[]]$Arguments, [string]$WorkingDirectory = "") {
    if (-not (Test-Path -LiteralPath $FilePath)) { throw "可执行文件不存在: $FilePath" }
    $outFile = [System.IO.Path]::GetTempFileName()
    $errFile = [System.IO.Path]::GetTempFileName()
    try {
        $argLine = (@($Arguments | ForEach-Object { Quote-WinArg ([string]$_) }) -join ' ')
        $workDir = $WorkingDirectory
        if ([string]::IsNullOrWhiteSpace($workDir)) { $workDir = (Get-Location).Path }
        # Do NOT pass -Wait to Start-Process: on Windows PowerShell 5.1 -Wait also waits for child
        # daemons spawned by the target (e.g. herdr-core serve), which never exit. Instead hold the
        # process handle and call WaitForExit(timeout) on the direct child only.
        $proc = Start-Process -FilePath $FilePath -ArgumentList $argLine -WorkingDirectory $workDir `
            -NoNewWindow -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile
        $procHandle = $proc.Handle
        $exited = $proc.WaitForExit(90000)
        if (-not $exited) {
            try { $proc.Kill() } catch {}
            $errTail = ""
            try { $errTail = [System.IO.File]::ReadAllText($errFile) } catch {}
            throw "命令执行超时(90s)，已中止: $FilePath $argLine $errTail"
        }
        $code = $proc.ExitCode
        $stdout = [System.IO.File]::ReadAllText($outFile)
        $stderr = [System.IO.File]::ReadAllText($errFile)
        $proc.Dispose()
        return [pscustomobject]@{ ExitCode = [int]$code; StdOut = $stdout; StdErr = $stderr }
    } finally {
        Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $errFile -Force -ErrorAction SilentlyContinue
    }
}

function Get-Sha256Hex([string]$Path) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $bytes = $sha.ComputeHash($stream)
        return ([BitConverter]::ToString($bytes)).Replace("-", "").ToLowerInvariant()
    } finally {
        $stream.Dispose()
        $sha.Dispose()
    }
}

function Compare-SemVer([string]$a, [string]$b) {
    $x = ($a.Trim() -replace '^v', '') -replace '\+.*$', ''
    $y = ($b.Trim() -replace '^v', '') -replace '\+.*$', ''
    $xp = $x.Split('-', 2); $yp = $y.Split('-', 2)
    $xn = $xp[0].Split('.'); $yn = $yp[0].Split('.')
    for ($i = 0; $i -lt 3; $i++) {
        $xi = 0; $yi = 0
        if ($i -lt $xn.Count) { [void][int]::TryParse($xn[$i], [ref]$xi) }
        if ($i -lt $yn.Count) { [void][int]::TryParse($yn[$i], [ref]$yi) }
        if ($xi -lt $yi) { return -1 }
        if ($xi -gt $yi) { return 1 }
    }
    $hasXPre = ($xp.Count -gt 1); $hasYPre = ($yp.Count -gt 1)
    if (-not $hasXPre -and -not $hasYPre) { return 0 }
    if (-not $hasXPre) { return 1 }
    if (-not $hasYPre) { return -1 }
    $xs = $xp[1].Split('.'); $ys = $yp[1].Split('.')
    $n = [Math]::Min($xs.Count, $ys.Count)
    for ($j = 0; $j -lt $n; $j++) {
        if ($xs[$j] -eq $ys[$j]) { continue }
        $xNum = 0; $yNum = 0
        $xiOk = [int]::TryParse($xs[$j], [ref]$xNum)
        $yiOk = [int]::TryParse($ys[$j], [ref]$yNum)
        if ($xiOk -and $yiOk) { if ($xNum -lt $yNum) { return -1 } else { return 1 } }
        if ($xiOk) { return -1 }
        if ($yiOk) { return 1 }
        $cmp = [string]::CompareOrdinal($xs[$j], $ys[$j])
        if ($cmp -ne 0) { return $(if ($cmp -lt 0) { -1 } else { 1 }) }
    }
    if ($xs.Count -lt $ys.Count) { return -1 }
    if ($xs.Count -gt $ys.Count) { return 1 }
    return 0
}

function Get-AppVersion([string]$ExePath) {
    if (-not (Test-Path -LiteralPath $ExePath -PathType Leaf)) { return $null }
    try {
        $r = Invoke-Native $ExePath @("--version")
        if ($r.ExitCode -eq 0) {
            $m = [regex]::Match($r.StdOut, 'herdr-app\s+(\S+)')
            if ($m.Success) { return $m.Groups[1].Value }
        }
    } catch { }
    return $null
}

function Get-CoreVersion([string]$ExePath) {
    if (-not (Test-Path -LiteralPath $ExePath -PathType Leaf)) { return $null }
    try {
        $r = Invoke-Native $ExePath @("--version")
        if ($r.ExitCode -eq 0) {
            $line = ($r.StdOut -split "`n")[0]
            $m = [regex]::Match($line, '^\s*hc\s+([0-9][0-9A-Za-z.+-]*)')
            if ($m.Success) { return $m.Groups[1].Value }
        }
    } catch { }
    return $null
}

function Set-JsonStringProperty([string]$Content, [string]$Key, [string]$Value) {
    $esc = $Value.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n')
    $rep = '"' + $Key + '":"' + $esc + '"'
    $pattern = '"' + [regex]::Escape($Key) + '"\s*:\s*("[^"]*"|null|true|false|-?[0-9]+)'
    $m = [regex]::Match($Content, $pattern)
    if ($m.Success) {
        $out = $Content.Remove($m.Index, $m.Length).Insert($m.Index, $rep)
        return [pscustomobject]@{ Ok = $true; Text = $out }
    }
    $trimmed = $Content.TrimStart()
    if ($trimmed.Length -eq 0) {
        return [pscustomobject]@{ Ok = $true; Text = '{"' + $Key + '":"' + $esc + '"}' }
    }
    if ($trimmed[0] -ne '{') { return [pscustomobject]@{ Ok = $false; Text = $Content } }
    $braceIdx = $Content.IndexOf('{')
    $after = $Content.Substring($braceIdx + 1)
    if ($after -match '^\s*\}') {
        $closeIdx = $braceIdx + 1 + $after.IndexOf('}')
        $out = $Content.Substring(0, $braceIdx + 1) + $rep + $Content.Substring($closeIdx)
        return [pscustomobject]@{ Ok = $true; Text = $out }
    }
    $out = $Content.Substring(0, $braceIdx + 1) + $rep + ',' + $Content.Substring($braceIdx + 1)
    return [pscustomobject]@{ Ok = $true; Text = $out }
}

function Send-PathBroadcast {
    $signature = @"
using System;
using System.Runtime.InteropServices;
public static class HerdrEnvBroadcast {
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Auto)]
    public static extern IntPtr SendMessageTimeout(
        IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam,
        uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
}
"@
    try {
        if (-not ("HerdrEnvBroadcast" -as [type])) { Add-Type -TypeDefinition $signature -ErrorAction SilentlyContinue }
        $envType = [EnvironmentVariableTarget]::User
        $null = [Environment]::SetEnvironmentVariable("__HERDR_PATH_PING", [Guid]::NewGuid().ToString(), $envType)
        $null = [Environment]::SetEnvironmentVariable("__HERDR_PATH_PING", $null, $envType)
        $hWndBroadcast = [IntPtr]0xffff
        $WM_SETTINGCHANGE = 0x001A
        $result = [UIntPtr]::Zero
        $null = [HerdrEnvBroadcast]::SendMessageTimeout($hWndBroadcast, $WM_SETTINGCHANGE, [UIntPtr]::Zero, "Environment", 2, 5000, [ref]$result)
    } catch { }
}

function Add-ToUserPath([string]$Dir, [bool]$PrependCurrentSession = $true) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("Environment", $true)
    if ($null -eq $key) { $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("Environment") }
    try {
        $raw = [string]$key.GetValue("Path", "", [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        try { $kind = $key.GetValueKind("Path") } catch { $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString }
        $parts = @($raw -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $present = $false
        foreach ($p in $parts) {
            if ($p.Trim().TrimEnd('\') -ieq $Dir.TrimEnd('\')) { $present = $true; break }
        }
        if (-not $present) {
            $newRaw = if ([string]::IsNullOrWhiteSpace($raw)) { $Dir } else { $raw.TrimEnd(';') + ';' + $Dir }
            if ($kind -ne [Microsoft.Win32.RegistryValueKind]::ExpandString -and $newRaw -match '%[^%]+%') {
                $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
            }
            $key.SetValue("Path", $newRaw, $kind)
            Write-Log "已将 $Dir 加入当前用户 PATH（新开的终端生效）"
        }
    } finally {
        $key.Close()
    }
    $curParts = @($env:Path -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $inCur = $false
    foreach ($p in $curParts) { if ($p.TrimEnd('\') -ieq $Dir.TrimEnd('\')) { $inCur = $true; break } }
    if ($PrependCurrentSession -and -not $inCur) { $env:Path = "$Dir;$env:Path" }
}

function Resolve-AppConfigHome {
    if (-not [string]::IsNullOrWhiteSpace($env:HERDR_APP_HOME)) { return $env:HERDR_APP_HOME }
    if (-not [string]::IsNullOrWhiteSpace($env:XDG_CONFIG_HOME)) { return (Join-Path $env:XDG_CONFIG_HOME "herdr-app") }
    $homeDir = $env:HOME
    if ([string]::IsNullOrWhiteSpace($homeDir)) { $homeDir = $env:USERPROFILE }
    if ([string]::IsNullOrWhiteSpace($homeDir)) { $homeDir = [Environment]::GetFolderPath('UserProfile') }
    return (Join-Path $homeDir ".config\herdr-app")
}

function Save-OfflineSettings([string]$ConfigHome, [bool]$SetUpdatesOff, [string]$CorePinPath) {
    if (-not $SetUpdatesOff -and [string]::IsNullOrWhiteSpace($CorePinPath)) { return }
    $settingsFile = Join-Path $ConfigHome "settings.json"
    $raw = ""
    if (Test-Path -LiteralPath $settingsFile -PathType Leaf) {
        $raw = [System.IO.File]::ReadAllText($settingsFile)
    }
    $cur = $raw
    $ok = $true
    if ($SetUpdatesOff) {
        $r1 = Set-JsonStringProperty $cur "updates" "off"
        if ($r1.Ok) { $cur = $r1.Text } else { $ok = $false }
    }
    if ($ok -and -not [string]::IsNullOrWhiteSpace($CorePinPath)) {
        $r2 = Set-JsonStringProperty $cur "core" $CorePinPath
        if ($r2.Ok) { $cur = $r2.Text } else { $ok = $false }
    }
    if (-not $ok) {
        Write-Warn "settings.json 不是有效的 JSON 对象，为保护个人配置未修改它；建议手动设置 `"updates`": `"off`"。"
        return
    }
    if ($cur -ne $raw -or -not (Test-Path -LiteralPath $settingsFile -PathType Leaf)) {
        # Parse-check into a throwaway object; write back the exact string-preserving text.
        try { $null = ($cur | ConvertFrom-Json -ErrorAction Stop) } catch {
            Write-Warn "合并后的 settings.json 未通过 JSON 语法检查，已放弃写入（原配置未动）: $($_.Exception.Message)"
            return
        }
        New-Item -ItemType Directory -Force -Path $ConfigHome | Out-Null
        if ((Test-Path -LiteralPath $settingsFile -PathType Leaf) -and -not (Test-Path -LiteralPath "$settingsFile.offline-bak")) {
            Copy-Item -LiteralPath $settingsFile -Destination "$settingsFile.offline-bak" -Force -ErrorAction SilentlyContinue
        }
        $tmpFile = Join-Path $ConfigHome (".settings.offline." + [Guid]::NewGuid().ToString("N") + ".tmp")
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        try {
            [System.IO.File]::WriteAllText($tmpFile, ($cur + "`n"), $utf8NoBom)
            try {
                Move-Item -LiteralPath $tmpFile -Destination $settingsFile -Force -ErrorAction Stop
            } catch {
                [System.IO.File]::Copy($tmpFile, $settingsFile, $true)
                Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue
            }
        } finally {
            if (Test-Path -LiteralPath $tmpFile) { Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue }
        }
        Write-Log "已更新 settings.json（保留其他设置项，原配置首次备份为 settings.json.offline-bak）"
    }
}

function Get-InstalledVersionFallback([string]$Dir) {
    $metaPath = Join-Path $Dir ".herdr-offline-install.json"
    if (Test-Path -LiteralPath $metaPath -PathType Leaf) {
        try {
            $meta = Get-Content -LiteralPath $metaPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($meta.app_version) { return [string]$meta.app_version }
        } catch { }
    }
    return $null
}

function Assert-SafeDir([string]$Dir, [string]$Label) {
    $full = [System.IO.Path]::GetFullPath($Dir).TrimEnd('\')
    $root = [System.IO.Path]::GetPathRoot($full).TrimEnd('\')
    if ($full -eq $root) { Die "$Label 不能是盘符根目录: $Dir" }
    foreach ($sysDir in @($env:USERPROFILE, $env:LOCALAPPDATA, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not [string]::IsNullOrWhiteSpace($sysDir) -and $full -ieq ([System.IO.Path]::GetFullPath($sysDir).TrimEnd('\'))) {
            Die "$Label 不能指向系统/用户根目录 $sysDir，请使用其子目录。"
        }
    }
}

function Copy-CoreExtras([string]$StageCoreDir, [string]$DestCoreDir) {
    New-Item -ItemType Directory -Force -Path $DestCoreDir | Out-Null
    $srcConpty = Join-Path $StageCoreDir "conpty"
    if (Test-Path -LiteralPath $srcConpty) {
        $dstConpty = Join-Path $DestCoreDir "conpty"
        New-Item -ItemType Directory -Force -Path $dstConpty | Out-Null
        Copy-Item -Path (Join-Path $srcConpty "*") -Destination $dstConpty -Recurse -Force -ErrorAction Stop
    }
    $srcNotices = Join-Path $StageCoreDir "THIRD-PARTY-NOTICES"
    if (Test-Path -LiteralPath $srcNotices) {
        if ((Get-Item -LiteralPath $srcNotices).PSIsContainer) {
            $dstNotices = Join-Path $DestCoreDir "THIRD-PARTY-NOTICES"
            New-Item -ItemType Directory -Force -Path $dstNotices | Out-Null
            Copy-Item -Path (Join-Path $srcNotices "*") -Destination $dstNotices -Recurse -Force -ErrorAction SilentlyContinue
        } else {
            Copy-Item -LiteralPath $srcNotices -Destination (Join-Path $DestCoreDir "THIRD-PARTY-NOTICES") -Force -ErrorAction SilentlyContinue
        }
    }
    $srcLicense = Join-Path $StageCoreDir "LICENSE"
    if (Test-Path -LiteralPath $srcLicense -PathType Leaf) {
        Copy-Item -LiteralPath $srcLicense -Destination (Join-Path $DestCoreDir "LICENSE") -Force -ErrorAction SilentlyContinue
    }
}

function Ensure-HcHardlink([string]$CoreDir, [string]$CoreExePath) {
    $hcLink = Join-Path $CoreDir "hc.exe"
    $hcCmd = Get-Command hc -ErrorAction SilentlyContinue
    if ($null -eq $hcCmd -and -not (Test-Path -LiteralPath $hcLink)) {
        try {
            New-Item -ItemType HardLink -Path $hcLink -Target $CoreExePath -ErrorAction Stop | Out-Null
            Write-Log "已创建便捷命令硬链接: $hcLink -> herdr-core.exe"
        } catch {
            Copy-Item -LiteralPath $CoreExePath -Destination $hcLink -Force -ErrorAction SilentlyContinue
        }
    }
}

function Upgrade-CoreInPlace([string]$InstalledCoreExe, [bool]$ForceFlag, [string]$NewCoreExe) {
    $args = @("update", "--from", $NewCoreExe)
    $extra = ""
    if ($ForceFlag) { $args += "--force"; $extra = " --force" }
    Write-Log "调用官方无损升级: $InstalledCoreExe update --from <离线包 herdr-core>$extra（正在运行的终端保持不中断）"
    $r = Invoke-Native $InstalledCoreExe $args (Split-Path $InstalledCoreExe -Parent)
    if ($r.StdOut.Trim()) { Write-Host $r.StdOut.Trim() }
    if ($r.ExitCode -eq 0) { return $true }
    if ($r.StdErr.Trim()) { Write-Host $r.StdErr.Trim() }
    $nowVer = Get-CoreVersion $InstalledCoreExe
    $nowExpected = ([string]$Manifest.core.version)
    if ($nowVer -eq $nowExpected) {
        Write-Warn "herdr-core 二进制已替换为 $nowExpected，但后续重启/状态检查返回非零；下次启动 Herdr 或执行 server restart 后生效（终端不受影响）。"
        return $true
    }
    return $false
}

function Test-PkgManagedPath([string]$Path) {
    $p = $Path -replace '/', '\'
    return ($p -match '\\WindowsApps\\' -or $p -match '\\Microsoft\\WinGet\\' -or $p -match '\\Scoop\\' -or $p -match '\\Chocolatey\\' -or $p -match '\\ProgramData\\chocolatey\\')
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("herdr-offline-" + [Guid]::NewGuid().ToString("N"))
$exitCode = 0
try {
    if (-not $env:LOCALAPPDATA) { Die "当前环境缺少 LOCALAPPDATA 环境变量，无法定位用户安装目录。" }
    $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    if ($Manifest.platform -eq "windows-amd64" -and $arch -ne "AMD64") {
        Die "离线包平台为 $($Manifest.platform)，但当前机器架构为 $arch，请下载匹配的离线包。"
    }
    $tarExe = Join-Path $env:SystemRoot "System32\tar.exe"
    if (-not (Test-Path -LiteralPath $tarExe -PathType Leaf)) {
        if ($SkipPreflight) { $tarExe = (Get-Command tar.exe -ErrorAction Stop).Source }
        else { Die "找不到 Windows 自带解压工具 $tarExe（需 Windows 10 1803 及以上）。" }
    }

    $appVersion = [string]$Manifest.app.version
    $coreVersion = [string]$Manifest.core.version
    $coreMin = [string]$Manifest.core_min
    if (-not $coreMin) { $coreMin = [string]$Manifest.app.core_min }

    $dir = if ($AppDir) { [System.IO.Path]::GetFullPath($AppDir) } else { Join-Path $env:LOCALAPPDATA "Programs\herdr-app" }
    $coreDirDefault = if ($env:HC_INSTALL_DIR) { $env:HC_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA "Programs\herdr-core" }
    $coreDir = if ($CoreDir) { [System.IO.Path]::GetFullPath($CoreDir) } else { [System.IO.Path]::GetFullPath($coreDirDefault) }
    Assert-SafeDir $dir "App 安装目录"
    Assert-SafeDir $coreDir "herdr-core 安装目录"

    # 1. Verify archive SHA-256 before any modification.
    Write-Log "校验离线资源包 SHA-256 ..."
    $appArchivePath = Join-Path $Here ([string]$Manifest.app.archive -replace '/', '\')
    $coreArchivePath = Join-Path $Here ([string]$Manifest.core.archive -replace '/', '\')
    if (-not (Test-Path -LiteralPath $appArchivePath -PathType Leaf)) { Die "离线包缺少 App 资源: $appArchivePath" }
    if ((Get-Sha256Hex $appArchivePath) -ne ([string]$Manifest.app.sha256).ToLowerInvariant()) {
        Die "App 压缩包 SHA-256 校验失败，安装已中止，未修改现有安装。"
    }
    if (-not $NoCore) {
        if (-not (Test-Path -LiteralPath $coreArchivePath -PathType Leaf)) { Die "离线包缺少 Core 资源: $coreArchivePath" }
        if ((Get-Sha256Hex $coreArchivePath) -ne ([string]$Manifest.core.sha256).ToLowerInvariant()) {
            Die "herdr-core 压缩包 SHA-256 校验失败，安装已中止，未修改现有安装。"
        }
    }
    Write-Log "SHA-256 校验通过"

    # 2. Extract and verify staged binaries before replacing anything.
    New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot "app"), (Join-Path $tempRoot "core") | Out-Null
    $stageApp = Join-Path $tempRoot "app"
    $stageCore = Join-Path $tempRoot "core"
    Write-Log "解压离线包到临时目录 ..."
    $ta = Invoke-Native $tarExe @("-xzf", $appArchivePath, "-C", $stageApp) $tempRoot
    if ($ta.ExitCode -ne 0) { Die "解压 App 压缩包失败: $($ta.StdErr)" }
    $stagedAppExe = Join-Path $stageApp "herdr-app\herdr-app.exe"
    if (-not (Test-Path -LiteralPath $stagedAppExe -PathType Leaf)) { Die "App 压缩包缺少 herdr-app\herdr-app.exe" }

    if (-not $NoCore) {
        $tc = Invoke-Native $tarExe @("-xf", $coreArchivePath, "-C", $stageCore) $tempRoot
        if ($tc.ExitCode -ne 0) { Die "解压 Core 压缩包失败: $($tc.StdErr)" }
        $stagedCoreExe = Join-Path $stageCore "herdr-core.exe"
        if (-not (Test-Path -LiteralPath $stagedCoreExe -PathType Leaf)) { Die "Core 压缩包缺少 herdr-core.exe" }
        foreach ($rel in @("conpty\conpty.dll", "conpty\x64\OpenConsole.exe")) {
            if (-not (Test-Path -LiteralPath (Join-Path $stageCore $rel) -PathType Leaf)) {
                Die "Core 压缩包缺少运行必需文件: $rel"
            }
        }
        $stagedVer = Get-CoreVersion $stagedCoreExe
        if ($stagedVer -ne $coreVersion) {
            Die "离线包内 herdr-core 预检失败（期望 $coreVersion，实际 '$stagedVer'），未修改现有安装。"
        }
        Write-Log "herdr-core 预检通过（$stagedVer）"
    }

    # 3. App install / upgrade / keep.
    $existingAppVer = Get-AppVersion (Join-Path $dir "herdr-app.exe")
    $appInstallAction = $true
    if (-not (Test-Path -LiteralPath (Join-Path $dir "herdr-app.exe") -PathType Leaf)) {
        Write-Log "未检测到现有 Herdr App（或安装不完整），执行全新安装 -> $appVersion"
    } elseif (-not $existingAppVer) {
        $existingAppVer = Get-InstalledVersionFallback $dir
        $verLabel = if ($existingAppVer) { $existingAppVer } else { "未知" }
        Write-Log "现有 Herdr App 版本无法直接探测（$verLabel），执行覆盖修复 -> $appVersion"
    } else {
        $c = Compare-SemVer $existingAppVer $appVersion
        if ($Force) {
            Write-Log "按 -Force 强制覆盖 App：当前 $existingAppVer -> $appVersion"
        } elseif ($c -lt 0) {
            Write-Log "检测到旧版 Herdr App $existingAppVer，自动升级到 $appVersion"
        } elseif ($c -eq 0) {
            $appInstallAction = $false
            Write-Log "Herdr App 已是 $appVersion，跳过二进制替换（保留配置；加 -Force 可强制重装）"
        } else {
            $appInstallAction = $false
            Write-Warn "本机 Herdr App 版本 $existingAppVer 高于离线包版本 $appVersion，默认不降级（加 -Force 可强制覆盖）"
        }
    }

    $oldDir = "$dir.old"
    $newDir = "$dir.new"
    $parentDir = Split-Path $dir -Parent
    New-Item -ItemType Directory -Force -Path $parentDir | Out-Null

    if ($appInstallAction) {
        Remove-Item -Recurse -Force -LiteralPath $newDir -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force -Path $newDir | Out-Null
        Copy-Item -Path (Join-Path $stageApp "herdr-app\*") -Destination $newDir -Recurse -Force
        if (-not (Test-Path -LiteralPath (Join-Path $newDir "herdr-app.exe") -PathType Leaf)) {
            Die "暂存 App 目录缺少 herdr-app.exe"
        }
        $metaObj = @{ app_version = $appVersion; platform = [string]$Manifest.platform } | ConvertTo-Json -Compress
        [System.IO.File]::WriteAllText((Join-Path $newDir ".herdr-offline-install.json"), ($metaObj + "`n"), (New-Object System.Text.UTF8Encoding($false)))

        Remove-Item -Recurse -Force -LiteralPath $oldDir -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $dir) {
            try {
                Rename-Item -LiteralPath $dir -NewName ([System.IO.Path]::GetFileName($oldDir)) -ErrorAction Stop
            } catch {
                Remove-Item -Recurse -Force -LiteralPath $newDir -ErrorAction SilentlyContinue
                Die "无法重命名现有 App 目录（可能被占用或权限不足）: $($_.Exception.Message)"
            }
        }
        try {
            Move-Item -LiteralPath $newDir -Destination $dir -ErrorAction Stop
        } catch {
            if (-not (Test-Path -LiteralPath $dir) -and (Test-Path -LiteralPath $oldDir)) {
                Move-Item -LiteralPath $oldDir -Destination $dir -Force -ErrorAction SilentlyContinue
            }
            Remove-Item -Recurse -Force -LiteralPath $newDir -ErrorAction SilentlyContinue
            Die "替换 App 目录失败，已尝试恢复原目录: $($_.Exception.Message)"
        }
        # If old app is currently running, Windows locks files inside .old; next install cleans it.
        Remove-Item -Recurse -Force -LiteralPath $oldDir -ErrorAction SilentlyContinue
    }

    # Clean stale .old* leftovers from previous official/in-app upgrades best-effort.
    $dirLeaf = Split-Path $dir -Leaf
    Get-ChildItem -Path $parentDir -Directory -Filter ($dirLeaf + ".old*") -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_.FullName -ne $dir) { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
    }

    $appExePath = Join-Path $dir "herdr-app.exe"
    $uninstallPath = Join-Path $dir "uninstall.ps1"
    if (-not (Test-Path -LiteralPath $uninstallPath -PathType Leaf)) {
        $fallbackUninstall = Join-Path $Here "packages\uninstall.ps1"
        if (Test-Path -LiteralPath $fallbackUninstall -PathType Leaf) {
            Copy-Item -LiteralPath $fallbackUninstall -Destination $uninstallPath -Force
        }
    }

    # Register in Windows Settings -> Apps (matches official uninstall.ps1 -RegisterVersion contract).
    if (Test-Path -LiteralPath $uninstallPath -PathType Leaf) {
        $registeredVer = if ($existingAppVer -and -not $appInstallAction) { $existingAppVer } else { $appVersion }
        $psExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
        if (-not (Test-Path -LiteralPath $psExe)) { $psExe = (Get-Command powershell.exe -ErrorAction Stop).Source }
        $reg = Invoke-Native $psExe @("-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", $uninstallPath, "-RegisterVersion", $registeredVer)
        if ($reg.ExitCode -ne 0) {
            Write-Warn "已安装文件，但写入“设置 → 应用”卸载条目失败（不影响使用）: $($reg.StdErr)"
        }
    }

    # Start Menu shortcut.
    $startMenu = [Environment]::GetFolderPath("Programs")
    if ([string]::IsNullOrWhiteSpace($startMenu)) {
        $startMenu = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs"
    }
    New-Item -ItemType Directory -Force -Path $startMenu | Out-Null
    $lnkPath = Join-Path $startMenu "Herdr.lnk"
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut($lnkPath)
    $lnk.TargetPath = $appExePath
    $lnk.WorkingDirectory = $env:USERPROFILE
    $lnk.Description = "Terminals and coding agents that keep running"
    $lnk.IconLocation = "$appExePath,0"
    $lnk.Save()
    Write-Log "已创建/更新开始菜单快捷方式: $lnkPath"
    Add-ToUserPath $dir $true

    # 4. herdr-core install / upgrade / keep.
    $coreFinalVersion = $null
    $corePinPath = $null
    if ($NoCore) {
        Write-Log "按 -NoCore 跳过 herdr-core 安装/升级"
    } else {
        $targetCore = Join-Path $coreDir "herdr-core.exe"
        $targetCoreVer = Get-CoreVersion $targetCore
        $stagedCoreExe = Join-Path $stageCore "herdr-core.exe"

        if ((Test-Path -LiteralPath $targetCore -PathType Leaf) -and $targetCoreVer) {
            $cc = Compare-SemVer $targetCoreVer $coreVersion
            if ($cc -lt 0) {
                Write-Log "升级现有 herdr-core $targetCoreVer -> $coreVersion"
                $okUp = Upgrade-CoreInPlace $targetCore $false $stagedCoreExe
                if (-not $okUp) { Die "herdr-core 升级失败（当前版本: $(Get-CoreVersion $targetCore)），请查看上方输出" }
            } elseif ($cc -eq 0 -and $Force) {
                Write-Log "按 -Force 重新写入相同版本 herdr-core $coreVersion"
                if (-not (Upgrade-CoreInPlace $targetCore $true $stagedCoreExe)) { Die "herdr-core 强制覆盖失败" }
            } elseif ($cc -eq 0) {
                Write-Log "herdr-core 已是 $coreVersion，跳过替换且不重启后台服务（幂等）"
            } else {
                if ($Force) {
                    Write-Log "按 -Force 将较新的 herdr-core $targetCoreVer 覆盖为离线包版本 $coreVersion"
                    if (-not (Upgrade-CoreInPlace $targetCore $true $stagedCoreExe)) { Die "herdr-core 强制降级失败" }
                } else {
                    Write-Warn "本机 herdr-core 版本 $targetCoreVer 高于离线包版本 $coreVersion，默认保留更新版本不降级（加 -Force 可强制覆盖）"
                }
            }
            Copy-CoreExtras $stageCore $coreDir
            Ensure-HcHardlink $coreDir $targetCore
            Add-ToUserPath $coreDir $true
            $coreFinalVersion = Get-CoreVersion $targetCore
            if ($coreDir -ine (Join-Path $env:LOCALAPPDATA "Programs\herdr-core")) { $corePinPath = $targetCore }

            # Protect against an older herdr-core shadowing ours earlier on PATH.
            $firstCore = Get-Command herdr-core -ErrorAction SilentlyContinue | Where-Object { $_.CommandType -eq 'Application' -and $_.Source -match '\.exe$' } | Select-Object -First 1
            if ($firstCore -and ($firstCore.Source -ine $targetCore)) {
                $pathVer = Get-CoreVersion $firstCore.Source
                if ($pathVer -and (Compare-SemVer $pathVer $coreMin) -lt 0) {
                    $corePinPath = $targetCore
                    Write-Log "PATH 上存在过旧 herdr-core ($pathVer)，将在 settings.json 中固定 core 指向 $targetCore"
                }
            }
        } else {
            $extCoreExe = $null
            $extCandidates = @(Get-Command herdr-core -ErrorAction SilentlyContinue) + @(Get-Command hc -ErrorAction SilentlyContinue)
            foreach ($cand in $extCandidates) {
                if ($null -eq $cand) { continue }
                if ($cand.CommandType -ne 'Application') { continue }
                $srcPath = [string]$cand.Source
                if (-not $srcPath -or $srcPath -notmatch '\.exe$') { continue }
                if ([System.IO.Path]::GetFullPath($srcPath).StartsWith($coreDir, [StringComparison]::OrdinalIgnoreCase)) { continue }
                $cv = Get-CoreVersion $srcPath
                if ($cv) { $extCoreExe = $srcPath; break }
            }

            if ($extCoreExe -and -not $Force) {
                $extVer = Get-CoreVersion $extCoreExe
                if ((Compare-SemVer $extVer $coreVersion) -ge 0 -and (Compare-SemVer $extVer $coreMin) -ge 0) {
                    Write-Log "检测到系统已有 herdr-core $extVer（$extCoreExe），满足 App 要求，保留使用不重复安装"
                    $coreFinalVersion = $extVer
                } else {
                    Write-Log "PATH 上已有较旧 herdr-core $extVer（$extCoreExe），尝试原地升级 ..."
                    $extDir = Split-Path $extCoreExe -Parent
                    $extWritable = $true
                    try {
                        $probe = Join-Path $extDir (".herdr-wtest." + [Guid]::NewGuid().ToString("N"))
                        [IO.File]::WriteAllText($probe, "ok")
                        Remove-Item -LiteralPath $probe -Force
                    } catch { $extWritable = $false }
                    $upgradedExt = $false
                    if ($extWritable -and -not (Test-PkgManagedPath $extCoreExe)) {
                        $upgradedExt = (Upgrade-CoreInPlace $extCoreExe $false $stagedCoreExe)
                    }
                    if ($upgradedExt) {
                        $coreFinalVersion = Get-CoreVersion $extCoreExe
                    } else {
                        Write-Warn "无法原地升级 $extCoreExe，改为安装到默认核心目录 $coreDir"
                    }
                }
            }

            if (-not $coreFinalVersion) {
                Write-Log "安装 herdr-core $coreVersion 到 $coreDir ..."
                New-Item -ItemType Directory -Force -Path $coreDir | Out-Null
                Copy-CoreExtras $stageCore $coreDir
                if (Test-Path -LiteralPath $targetCore) {
                    $backupOld = Join-Path $coreDir (".herdr-core.old." + [Guid]::NewGuid().ToString("N") + ".exe")
                    Move-Item -LiteralPath $targetCore -Destination $backupOld -Force -ErrorAction SilentlyContinue
                }
                $tmpCoreNew = Join-Path $coreDir ".herdr-core.new.exe"
                Copy-Item -LiteralPath $stagedCoreExe -Destination $tmpCoreNew -Force
                try {
                    Move-Item -LiteralPath $tmpCoreNew -Destination $targetCore -Force -ErrorAction Stop
                } catch {
                    # Windows rename cannot overwrite; replace via backup-then-move.
                    if (Test-Path -LiteralPath $targetCore) {
                        Move-Item -LiteralPath $targetCore -Destination ($targetCore + ".bak") -Force -ErrorAction SilentlyContinue
                    }
                    Move-Item -LiteralPath $tmpCoreNew -Destination $targetCore -Force -ErrorAction Stop
                }
                Remove-Item -Force -LiteralPath ($targetCore + ".bak") -ErrorAction SilentlyContinue
                Get-ChildItem -Path $coreDir -File -Filter ".herdr-core.old.*.exe" -ErrorAction SilentlyContinue | ForEach-Object {
                    Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
                }
                Ensure-HcHardlink $coreDir $targetCore
                Add-ToUserPath $coreDir $true
                $coreFinalVersion = Get-CoreVersion $targetCore
                if ($coreFinalVersion -ne $coreVersion) { Die "安装后 herdr-core --version 校验失败: $coreFinalVersion" }

                $firstOnPath = Get-Command herdr-core -ErrorAction SilentlyContinue | Where-Object { $_.CommandType -eq 'Application' -and $_.Source -match '\.exe$' } | Select-Object -First 1
                if ($firstOnPath -and ($firstOnPath.Source -ine $targetCore) -and $extCoreExe) {
                    $corePinPath = $targetCore
                    Write-Log "PATH 上其他 herdr-core 优先级更高，将在 settings.json 中固定 core 指向 $targetCore"
                } elseif ($coreDir -ine (Join-Path $env:LOCALAPPDATA "Programs\herdr-core")) {
                    $corePinPath = $targetCore
                }
            }
        }
    }

    # 5. Offline update setting in settings.json (preserves existing keys byte-for-byte).
    $cfgHome = Resolve-AppConfigHome
    Save-OfflineSettings $cfgHome (-not $KeepUpdates) $corePinPath

    $finalAppVer = Get-AppVersion $appExePath
    Write-Host ""
    Write-Host "==================== Herdr 离线安装/升级结果 ===================="
    Write-Host "  Herdr App      : $(if ($finalAppVer) { $finalAppVer } else { '版本待确认' })（$dir）"
    Write-Host "  开始菜单       : $lnkPath"
    if ($NoCore) {
        Write-Host "  herdr-core     : 按 -NoCore 跳过"
    } else {
        Write-Host "  herdr-core     : $(if ($coreFinalVersion) { $coreFinalVersion } else { '保留现有核心' })"
    }
    Write-Host ""
    Write-Host "使用提示:"
    Write-Host "  - 从开始菜单启动 Herdr，或在【新打开的】终端中运行 herdr-app / herdr-core / hc。"
    Write-Host "  - 若升级前 Herdr 窗口正在运行，请手动关闭并重新打开窗口以运行新版界面。"
    Write-Host "  - 正在运行的终端与 coding agent 由 herdr-core 保持，升级过程不会中断它们。"
    Write-Host "  - 卸载入口：Windows 设置 → 应用 → 安装的应用 → Herdr。"
    exit 0
} catch {
    Write-Host ("[herdr-install][错误] " + $_.Exception.Message)
    exit 1
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
