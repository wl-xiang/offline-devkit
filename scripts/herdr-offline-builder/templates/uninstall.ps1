param(
    [string]$RegisterVersion = "",
    [string]$InstallDir = "",
    [switch]$Quiet
)

# Uninstaller for Herdr App on Windows (compatible with upstream `uninstall.ps1 -RegisterVersion` contract).
# Keeps settings, mods, herdr-core and running terminal processes by default.
$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }

$RegKeyPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Herdr"

function Send-UninstallPathChange {
    try {
        $sig = @"
using System;
using System.Runtime.InteropServices;
public static class HerdrUninstallBroadcast {
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Auto)]
    public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
}
"@
        if (-not ("HerdrUninstallBroadcast" -as [type])) { Add-Type -TypeDefinition $sig -ErrorAction SilentlyContinue }
        $res = [UIntPtr]::Zero
        $null = [HerdrUninstallBroadcast]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, "Environment", 2, 5000, [ref]$res)
    } catch { }
}

function Resolve-TargetDir {
    if (-not [string]::IsNullOrWhiteSpace($InstallDir)) { return [System.IO.Path]::GetFullPath($InstallDir) }
    if (Test-Path -LiteralPath $RegKeyPath) {
        try {
            $loc = (Get-ItemProperty -LiteralPath $RegKeyPath -ErrorAction Stop).InstallLocation
            if ($loc -and (Test-Path -LiteralPath $loc)) { return [System.IO.Path]::GetFullPath([string]$loc) }
        } catch { }
    }
    if ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot "herdr-app.exe"))) {
        return [System.IO.Path]::GetFullPath($PSScriptRoot)
    }
    if ($env:LOCALAPPDATA) { return (Join-Path $env:LOCALAPPDATA "Programs\herdr-app") }
    throw "无法确定 Herdr 安装目录"
}

if ($RegisterVersion) {
    $dir = Resolve-TargetDir
    $exe = Join-Path $dir "herdr-app.exe"
    if (-not (Test-Path -LiteralPath $exe)) { exit 0 }
    New-Item -Path $RegKeyPath -Force | Out-Null
    $psExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    if (-not (Test-Path -LiteralPath $psExe)) { $psExe = "powershell.exe" }
    $selfPath = $PSCommandPath
    if (-not $selfPath) { $selfPath = Join-Path $dir "uninstall.ps1" }
    if (-not (Test-Path -LiteralPath $selfPath)) { $selfPath = Join-Path $dir "uninstall.ps1" }
    $uninstallStr = '"' + $psExe + '" -NoProfile -ExecutionPolicy Bypass -File "' + $selfPath + '"'
    $quietUninstallStr = '"' + $psExe + '" -NoProfile -ExecutionPolicy Bypass -File "' + $selfPath + '" -Quiet'
    $props = @{
        DisplayName          = "Herdr"
        DisplayVersion       = $RegisterVersion
        DisplayIcon          = "$exe,0"
        InstallLocation      = $dir
        Publisher            = "Herdr (offline installer)"
        UninstallString      = $uninstallStr
        QuietUninstallString = $quietUninstallStr
        InstallDate          = (Get-Date -Format "yyyyMMdd")
        NoModify             = 1
        NoRepair             = 1
    }
    foreach ($k in $props.Keys) {
        $type = if ($k -eq "NoModify" -or $k -eq "NoRepair") { "DWord" } else { "String" }
        New-ItemProperty -Path $RegKeyPath -Name $k -Value $props[$k] -PropertyType $type -Force | Out-Null
    }
    exit 0
}

# Uninstall flow.
try {
    $dir = Resolve-TargetDir
    $appExeName = "herdr-app.exe"

    # Gracefully close Herdr windows launched from this install dir; never kill herdr-core.
    $procs = Get-CimInstance Win32_Process -Filter "Name = '$appExeName'" -ErrorAction SilentlyContinue
    foreach ($p in @($procs)) {
        try {
            $exePath = [string]$p.ExecutablePath
            if ($exePath -and $dir -and $exePath.StartsWith($dir, [StringComparison]::OrdinalIgnoreCase)) {
                $wp = Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
                if ($wp) { $null = $wp.CloseMainWindow() }
            }
        } catch { }
    }
    if (-not $Quiet) { Start-Sleep -Milliseconds 1500 }
    foreach ($p in @($procs)) {
        try {
            $exePath = [string]$p.ExecutablePath
            if ($exePath -and $dir -and $exePath.StartsWith($dir, [StringComparison]::OrdinalIgnoreCase)) {
                $still = Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
                if ($still -and -not $still.HasExited) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
            }
        } catch { }
    }

    $startMenu = [Environment]::GetFolderPath("Programs")
    if ([string]::IsNullOrWhiteSpace($startMenu) -and $env:APPDATA) {
        $startMenu = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs"
    }
    if ($startMenu) {
        Remove-Item -LiteralPath (Join-Path $startMenu "Herdr.lnk") -Force -ErrorAction SilentlyContinue
    }

    # Remove app dir from user PATH preserving REG_EXPAND_SZ kind and unexpanded variables.
    $envKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("Environment", $true)
    if ($null -ne $envKey) {
        try {
            $raw = [string]$envKey.GetValue("Path", "", [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            try { $kind = $envKey.GetValueKind("Path") } catch { $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString }
            $kept = @($raw -split ';' | Where-Object {
                $s = $_.Trim()
                $s -and ($s.TrimEnd('\') -ine $dir.TrimEnd('\'))
            })
            $newRaw = ($kept -join ';')
            if ($newRaw -ne $raw.TrimEnd(';')) {
                if ($kind -ne [Microsoft.Win32.RegistryValueKind]::ExpandString) { $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString }
                $envKey.SetValue("Path", $newRaw, $kind)
                Send-UninstallPathChange
            }
        } finally { $envKey.Close() }
    }

    $parent = Split-Path $dir -Parent
    $leaf = Split-Path $dir -Leaf
    if ($leaf -and $parent -and $leaf -ne 'Programs') {
        if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
        Get-ChildItem -Path $parent -Directory -Filter ($leaf + ".old*") -ErrorAction SilentlyContinue | ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    Remove-Item -LiteralPath $RegKeyPath -Force -ErrorAction SilentlyContinue
    Write-Host "[herdr-uninstall] Herdr 已卸载。个人配置 (settings.json / mods)、herdr-core 及正在运行的终端均已保留。"
    exit 0
} catch {
    Write-Error $_.Exception.Message
    exit 1
}
