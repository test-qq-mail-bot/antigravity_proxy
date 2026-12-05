@echo off
setlocal
chcp 65001 >nul

set "BAT_SELF=%~f0"
set "PS_FILE=%~dp0_antigravity_proxy_tmp.ps1"

if exist "%PS_FILE%" del /f /q "%PS_FILE%" >nul 2>&1

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$lines = [System.IO.File]::ReadAllLines($env:BAT_SELF, [System.Text.Encoding]::UTF8); $idx = [Array]::IndexOf($lines, '#__PS_START__'); if ($idx -lt 0 -or $idx -ge ($lines.Length - 1)) { exit 1 }; $code = ($lines[($idx + 1)..($lines.Length - 1)]) -join [Environment]::NewLine; [System.IO.File]::WriteAllText($env:PS_FILE, $code, (New-Object System.Text.UTF8Encoding($true)))"
if errorlevel 1 (
    echo [错误] 无法生成临时 PowerShell 脚本。
    if exist "%PS_FILE%" del /f /q "%PS_FILE%" >nul 2>&1
    pause
    exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_FILE%"
set "PS_EXIT=%ERRORLEVEL%"

if exist "%PS_FILE%" del /f /q "%PS_FILE%" >nul 2>&1
exit /b %PS_EXIT%

#__PS_START__
#Requires -Version 5.1
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::InputEncoding = [System.Text.Encoding]::UTF8

$ErrorActionPreference = 'Stop'

$DefaultProxy = '127.0.0.1:10808'
$DefaultNoProxy = 'localhost,127.0.0.1,::1'
$ProxyVars = @('HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY')
$BackupDir = Join-Path $env:LOCALAPPDATA 'AntigravityNetworkConfig'
$BackupFile = Join-Path $BackupDir 'proxy_backup.json'
$DefaultExePath = Join-Path $env:LOCALAPPDATA 'Programs\antigravity\Antigravity.exe'

function Get-UserEnv([string]$Name) {
    return [Environment]::GetEnvironmentVariable($Name, 'User')
}

function Set-UserAndProcessEnv([string]$Name, $Value) {
    if ([string]::IsNullOrEmpty($Value)) {
        [Environment]::SetEnvironmentVariable($Name, $null, 'User')
        Remove-Item -Path "Env:$Name" -ErrorAction SilentlyContinue
    } else {
        [Environment]::SetEnvironmentVariable($Name, $Value, 'User')
        Set-Item -Path "Env:$Name" -Value $Value
    }
}

function Test-ValidIpPort([string]$InputText) {
    $trimmed = $InputText.Trim()
    if ($trimmed -notmatch '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3}):(\d{1,5})$') {
        return $null
    }
    for ($i = 1; $i -le 4; $i++) {
        $octet = [int]$Matches[$i]
        if ($octet -lt 0 -or $octet -gt 255) {
            return $null
        }
    }
    $port = [int]$Matches[5]
    if ($port -lt 1 -or $port -gt 65535) {
        return $null
    }
    $normalizedIp = "{0}.{1}.{2}.{3}" -f [int]$Matches[1], [int]$Matches[2], [int]$Matches[3], [int]$Matches[4]
    return "${normalizedIp}:${port}"
}

function Save-EnvBackupIfNeeded {
    if (Test-Path $BackupFile) {
        return
    }
    if (-not (Test-Path $BackupDir)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }
    $backup = [ordered]@{}
    foreach ($name in $ProxyVars) {
        $val = Get-UserEnv $name
        if ($name -in @('HTTP_PROXY', 'HTTPS_PROXY') -and $val -eq "http://$DefaultProxy") {
            $backup[$name] = $null
        } elseif ($name -eq 'NO_PROXY' -and $val -eq $DefaultNoProxy) {
            $backup[$name] = $null
        } else {
            $backup[$name] = $val
        }
    }
    $json = $backup | ConvertTo-Json
    [System.IO.File]::WriteAllText($BackupFile, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Restore-EnvFromBackup {
    if (Test-Path $BackupFile) {
        try {
            $raw = [System.IO.File]::ReadAllText($BackupFile, [System.Text.Encoding]::UTF8)
            $backup = $raw | ConvertFrom-Json
            foreach ($name in $ProxyVars) {
                $val = $backup.$name
                Set-UserAndProcessEnv $name $val
            }
            return
        } catch {
            Write-Host "[警告] 读取备份文件失败，将直接清除代理环境变量。" -ForegroundColor Yellow
        }
    }
    foreach ($name in $ProxyVars) {
        Set-UserAndProcessEnv $name $null
    }
}

function Get-AntigravityProcesses {
    return Get-Process -ErrorAction SilentlyContinue | Where-Object {
        ($_.ProcessName -eq 'Antigravity') -or
        ($_.ProcessName -eq 'language_server' -and $_.Path -like '*\antigravity\*')
    }
}

function Ensure-DetachedLauncherType {
    if ('AgyDetachedLauncher' -as [type]) {
        return
    }
    $cs = @'
using System;
using System.Runtime.InteropServices;

public static class AgyDetachedLauncher {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct STARTUPINFO {
        public int cb;
        public string lpReserved;
        public string lpDesktop;
        public string lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2;
        public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_INFORMATION {
        public IntPtr hProcess;
        public IntPtr hThread;
        public int dwProcessId;
        public int dwThreadId;
    }
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern bool CreateProcess(
        string lpApplicationName,
        string lpCommandLine,
        IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes,
        bool bInheritHandles,
        uint dwCreationFlags,
        IntPtr lpEnvironment,
        string lpCurrentDirectory,
        ref STARTUPINFO lpStartupInfo,
        out PROCESS_INFORMATION lpProcessInformation);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern uint WaitForSingleObject(IntPtr hHandle, uint dwMilliseconds);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetExitCodeProcess(IntPtr hProcess, out uint lpExitCode);

    public static int LaunchAndWait(string exePath, string args, string workDir, uint creationFlags, short showWindow, int waitMs) {
        STARTUPINFO si = new STARTUPINFO();
        si.cb = Marshal.SizeOf(si);
        si.dwFlags = 0x00000001; // STARTF_USESHOWWINDOW
        si.wShowWindow = showWindow;
        PROCESS_INFORMATION pi;
        uint breakawayFlags = creationFlags | 0x01000000; // + CREATE_BREAKAWAY_FROM_JOB
        string cmdLine = string.IsNullOrEmpty(args) ? ("\"" + exePath + "\"") : ("\"" + exePath + "\" " + args);

        bool ok = CreateProcess(exePath, cmdLine, IntPtr.Zero, IntPtr.Zero, false, breakawayFlags, IntPtr.Zero, workDir, ref si, out pi);
        if (!ok && Marshal.GetLastWin32Error() == 5) {
            ok = CreateProcess(exePath, cmdLine, IntPtr.Zero, IntPtr.Zero, false, creationFlags, IntPtr.Zero, workDir, ref si, out pi);
        }
        if (!ok) {
            return -Marshal.GetLastWin32Error();
        }
        if (waitMs > 0) {
            WaitForSingleObject(pi.hProcess, (uint)waitMs);
            uint exitCode = 0;
            GetExitCodeProcess(pi.hProcess, out exitCode);
        }
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
        return pi.dwProcessId;
    }
}
'@
    Add-Type -TypeDefinition $cs
}

function Start-DetachedGuiProcess([string]$ExePath, [string]$WorkDir) {
    Ensure-DetachedLauncherType

    # 通过无控制台的 GUI 进程 wscript.exe 作为中间跳板启动，
    # 防止 Electron/Chromium 调用 AttachConsole(ATTACH_PARENT_PROCESS) 重新绑定到当前 bat 控制台。
    $wscriptExe = Join-Path $env:SystemRoot 'System32\wscript.exe'
    if (Test-Path $wscriptExe) {
        if (-not (Test-Path $BackupDir)) {
            New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
        }
        $vbsFile = Join-Path $BackupDir '_launch_agy.vbs'
        $vbsCode = @(
            'Set sh = CreateObject("WScript.Shell")',
            'sh.CurrentDirectory = WScript.Arguments(1)',
            'sh.Run """" & WScript.Arguments(0) & """", 1, False'
        ) -join "`r`n"
        [System.IO.File]::WriteAllText($vbsFile, $vbsCode, [System.Text.Encoding]::ASCII)
        try {
            $vbsArgs = "//B //Nologo `"$vbsFile`" `"$ExePath`" `"$WorkDir`""
            # DETACHED_PROCESS (0x8) | CREATE_NEW_PROCESS_GROUP (0x200)
            $pidRes = [AgyDetachedLauncher]::LaunchAndWait($wscriptExe, $vbsArgs, $WorkDir, 0x00000208, 0, 5000)
            if ($pidRes -gt 0) {
                return $true
            }
        } finally {
            Start-Sleep -Milliseconds 150
            Remove-Item -LiteralPath $vbsFile -Force -ErrorAction SilentlyContinue
        }
    }

    # 兜底方案：通过独立隐藏控制台的 PowerShell 跳板进程启动并立即退出
    $psExe = Join-Path $PSHOME 'powershell.exe'
    $env:AGY_LAUNCH_EXE = $ExePath
    $env:AGY_LAUNCH_DIR = $WorkDir
    $relayScript = @'
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $env:AGY_LAUNCH_EXE
$psi.WorkingDirectory = $env:AGY_LAUNCH_DIR
$psi.UseShellExecute = $false
[System.Diagnostics.Process]::Start($psi) | Out-Null
'@
    $enc = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($relayScript))
    # CREATE_NEW_CONSOLE (0x10) | CREATE_NEW_PROCESS_GROUP (0x200)
    $fallbackRes = [AgyDetachedLauncher]::LaunchAndWait($psExe, "-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand $enc", $WorkDir, 0x00000210, 0, 5000)
    Remove-Item Env:AGY_LAUNCH_EXE, Env:AGY_LAUNCH_DIR -ErrorAction SilentlyContinue
    return ($fallbackRes -gt 0)
}

function Restart-AntigravityClient {
    $running = @(Get-AntigravityProcesses)
    $exePath = $DefaultExePath
    $mainProc = $running | Where-Object { $_.ProcessName -eq 'Antigravity' -and $_.Path } | Select-Object -First 1
    if ($mainProc -and (Test-Path $mainProc.Path)) {
        $exePath = $mainProc.Path
    }

    if ($running.Count -gt 0) {
        Write-Host "正在关闭运行中的反重力客户端进程..." -ForegroundColor Cyan
        $running | Stop-Process -Force -ErrorAction SilentlyContinue
        $deadline = (Get-Date).AddSeconds(6)
        while ((Get-Date) -lt $deadline) {
            $left = @(Get-AntigravityProcesses)
            if ($left.Count -eq 0) { break }
            Start-Sleep -Milliseconds 300
        }
    }

    if (-not (Test-Path $exePath)) {
        Write-Host "[错误] 未找到反重力客户端主程序：$exePath" -ForegroundColor Red
        Write-Host "请手动启动反重力客户端以使配置生效。" -ForegroundColor Yellow
        return
    }

    Write-Host "正在独立后台重新启动反重力客户端..." -ForegroundColor Cyan
    $workDir = Split-Path $exePath -Parent
    $ok = Start-DetachedGuiProcess $exePath $workDir
    if ($ok) {
        Start-Sleep -Milliseconds 600
        Write-Host "反重力客户端已独立重新启动，关闭本窗口不会影响客户端运行！" -ForegroundColor Green
    } else {
        Write-Host "[警告] 独立启动失败，请手动重新打开反重力客户端。" -ForegroundColor Yellow
    }
}

function Remove-TempPsScript {
    if ($PSCommandPath -and (Test-Path $PSCommandPath)) {
        Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue
    }
}

try {
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host "      反重力客户端 (Antigravity) 网络配置工具      " -ForegroundColor Cyan
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host "当前用户环境变量状态："
    foreach ($name in $ProxyVars) {
        $cur = Get-UserEnv $name
        if ([string]::IsNullOrEmpty($cur)) { $cur = "(未设置)" }
        Write-Host "  $name = $cur"
    }
    Write-Host ""

    # 1. 第一步：提示是否设置为不使用 tunnel 模式
    Write-Host "是否将反重力客户端设置为【不使用 v2ray Tunnel 模式】？"
    Write-Host "  1. 设置为不使用 Tunnel 模式（配置本地代理环境变量）"
    Write-Host "  2. 恢复原来的设置（还原/清除代理环境变量）"
    Write-Host "  其他输入：自动退出脚本"
    $choice = Read-Host "请输入选项 [1/2]"
    $choice = if ($null -eq $choice) { '' } else { $choice.Trim() }

    if ($choice -eq '1') {
        # 2. 第二步：输入 IP 和端口并校验
        Write-Host ""
        Write-Host "是否修改为默认代理地址 `"$DefaultProxy`"？"
        Write-Host "（直接回车或输入无效内容将使用 $DefaultProxy；如需自定义，请输入 IP:端口，例如 127.0.0.1:7890）"
        $rawInput = Read-Host "请输入代理 IP 和端口 [默认 $DefaultProxy]"
        $rawInput = if ($null -eq $rawInput) { '' } else { $rawInput.Trim() }

        if ([string]::IsNullOrEmpty($rawInput)) {
            $targetIpPort = $DefaultProxy
            Write-Host "未输入自定义地址，将使用默认值：$targetIpPort" -ForegroundColor Gray
        } else {
            $validated = Test-ValidIpPort $rawInput
            if ($null -ne $validated) {
                $targetIpPort = $validated
                Write-Host "校验通过，将使用输入的代理地址：$targetIpPort" -ForegroundColor Green
            } else {
                $targetIpPort = $DefaultProxy
                Write-Host "输入格式校验未通过（需为合法 IPv4:端口，例如 127.0.0.1:10808），将使用默认值：$targetIpPort" -ForegroundColor Yellow
            }
        }

        Write-Host ""
        $confirm = Read-Host "是否确认修改为 $targetIpPort ？（输入 y 确认修改，其他任意输入退出脚本）"
        if ($null -eq $confirm -or $confirm.Trim().ToLowerInvariant() -ne 'y') {
            Write-Host "未确认修改，脚本已退出。" -ForegroundColor Yellow
            Start-Sleep -Milliseconds 1200
            exit 0
        }

        Save-EnvBackupIfNeeded
        $proxyUrl = "http://$targetIpPort"
        Write-Host ""
        Write-Host "正在写入用户环境变量..." -ForegroundColor Cyan
        Set-UserAndProcessEnv 'HTTP_PROXY' $proxyUrl
        Set-UserAndProcessEnv 'HTTPS_PROXY' $proxyUrl
        Set-UserAndProcessEnv 'NO_PROXY' $DefaultNoProxy
        Write-Host "修改成功！当前已配置代理为：$proxyUrl" -ForegroundColor Green
    }
    elseif ($choice -eq '2') {
        Write-Host ""
        Write-Host "正在恢复原来的网络环境变量设置..." -ForegroundColor Cyan
        Restore-EnvFromBackup
        Write-Host "已恢复原来的设置。" -ForegroundColor Green
    }
    else {
        Write-Host "输入了其他选项，自动退出脚本。" -ForegroundColor Yellow
        Start-Sleep -Milliseconds 1200
        exit 0
    }

    # 3. 第三步：提示是否彻底重启反重力客户端
    Write-Host ""
    $restartChoice = Read-Host "修改完毕！是否彻底重启反重力客户端以使配置生效？（输入 y 立即彻底重启，其他任意输入跳过）"
    if ($null -ne $restartChoice -and $restartChoice.Trim().ToLowerInvariant() -eq 'y') {
        Restart-AntigravityClient
    } else {
        Write-Host ""
        Write-Host "注意：您需要自行彻底退出并重新启动反重力客户端，否则修改不会生效！" -ForegroundColor Yellow
    }

    Remove-TempPsScript
    Write-Host ""
    Read-Host "操作完成，按回车键退出" | Out-Null
}
finally {
    Remove-TempPsScript
}
