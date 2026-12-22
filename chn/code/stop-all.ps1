# 停止由 start-all.ps1 启动的模拟器和中心网关。
# 用法：.\stop-all.ps1

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Runtime = Join-Path $Root '.runtime'
$pidFile = Join-Path $Runtime 'pids.json'

function Stop-ByPid([int]$ProcessId) {
  $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
  if ($p) {
    Stop-Process -Id $ProcessId -Force
    Write-Host "已停止 PID $ProcessId ($($p.ProcessName))"
  }
}

if (Test-Path $pidFile) {
  try {
    $data = Get-Content -Raw -LiteralPath $pidFile | ConvertFrom-Json
    if ($data.simulator) { Stop-ByPid ([int]$data.simulator) }
    if ($data.deviceSimulator) { Stop-ByPid ([int]$data.deviceSimulator) }
    if ($data.greeSimulator) { Stop-ByPid ([int]$data.greeSimulator) }
    if ($data.gateway) { Stop-ByPid ([int]$data.gateway) }
  } catch {
    Write-Host "读取 pids.json 失败: $($_.Exception.Message)"
  }
  Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
}

# 兜底：按命令行匹配本目录的模拟器/协议网关/中心网关进程
$escaped = [Regex]::Escape($Root)
Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
  Where-Object {
    $_.CommandLine -and $_.CommandLine -match $escaped -and (
      ($_.Name -eq 'node.exe' -and (
        $_.CommandLine -match 'simulator[\\/]run\.mjs' -or
        $_.CommandLine -match 'simulator[\\/]vendor-gree\.mjs' -or
        $_.CommandLine -match 'gateway[\\/]main\.mjs'
      )) -or
      ($_.Name -match '^python(w)?\.exe$' -and $_.CommandLine -match 'gree_emulator')
    )
  } |
  ForEach-Object { Stop-ByPid ([int]$_.ProcessId) }

Write-Host '停止完成。'
