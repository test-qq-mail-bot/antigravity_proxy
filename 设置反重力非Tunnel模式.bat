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

    Write-Host "正在重新启动反重力客户端..." -ForegroundColor Cyan
    Start-Process -FilePath $exePath -WorkingDirectory (Split-Path $exePath -Parent)
    Write-Host "反重力客户端已重新启动，配置已生效！" -ForegroundColor Green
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

    Write-Host ""
    Read-Host "操作完成，按回车键退出" | Out-Null
}
finally {
    if ($PSCommandPath -and (Test-Path $PSCommandPath)) {
        Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue
    }
}
