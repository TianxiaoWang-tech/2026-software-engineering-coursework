# 一键启动：局域网模拟器 + 中心网关
# 用法：
#   .\start-all.ps1
#   .\start-all.ps1 -ResetState          # 清空网关持久化状态（成员/ACL/网关等）
#   .\start-all.ps1 -NoBrowser           # 不自动打开调试网页
#   .\start-all.ps1 -SimPort 9100 -DevicePort 9101 -GatewayPort 8765

param(
  [int]$SimPort = 9100,
  [int]$DevicePort = 9101,
  [int]$GatewayPort = 8765,
  [switch]$ResetState,
  [switch]$NoBrowser
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Runtime = Join-Path $Root '.runtime'
New-Item -ItemType Directory -Path $Runtime -Force | Out-Null

function Find-Node {
  if ($env:NODE_EXE -and (Test-Path $env:NODE_EXE)) { return $env:NODE_EXE }
  $cmd = Get-Command node -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }

  $candidates = @(
    (Join-Path $env:ProgramFiles 'Huawei\DevEco Studio\tools\node\node.exe'),
    (Join-Path ${env:ProgramFiles(x86)} 'Huawei\DevEco Studio\tools\node\node.exe'),
    'C:\Users\33225\Huawei\DeEvo Studio\tools\node\node.exe',
    'D:\Huawei\DevEco Studio\tools\node\node.exe',
    'D:\Program Files\Huawei\DevEco Studio\tools\node\node.exe'
  )
  foreach ($p in $candidates) {
    if ($p -and (Test-Path $p)) { return $p }
  }
  throw '未找到 Node.js。请把 node.exe 加入 PATH，或设置环境变量 NODE_EXE。'
}

function Test-Port([int]$Port) {
  $client = New-Object System.Net.Sockets.TcpClient
  try {
    $iar = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
    if (-not $iar.AsyncWaitHandle.WaitOne(400)) { return $false }
    $client.EndConnect($iar)
    return $true
  } catch {
    return $false
  } finally {
    $client.Close()
  }
}

function Wait-Http([string]$Url, [int]$Attempts = 40) {
  for ($i = 0; $i -lt $Attempts; $i++) {
    try {
      $res = Invoke-WebRequest -UseBasicParsing -Uri $Url -TimeoutSec 1
      if ($res.StatusCode -ge 200 -and $res.StatusCode -lt 500) { return $true }
    } catch {
      Start-Sleep -Milliseconds 400
    }
  }
  return $false
}

function Get-LanIp {
  try {
    # 优先使用真正默认路由所在的网卡，避免选到 VMware / Hyper-V 虚拟网卡。
    $routes = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object RouteMetric
    foreach ($route in $routes) {
      $ip = Get-NetIPAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
        Select-Object -First 1 -ExpandProperty IPAddress
      if ($ip) { return $ip }
    }
  } catch { }
  return 'localhost'
}

$node = Find-Node
Write-Host "Node: $node"
Write-Host "目录: $Root"

if ($ResetState) {
  $state = Join-Path $Runtime 'gateway-state.json'
  if (Test-Path $state) { Remove-Item $state -Force; Write-Host "已清除状态文件: $state" }
}

if ($SimPort -eq $DevicePort) { throw "SimPort 和 DevicePort 不能相同。" }
if (Test-Port $SimPort) { throw "端口 $SimPort 已被占用，请先关闭占用进程或换端口。" }
if (Test-Port $DevicePort) { throw "端口 $DevicePort 已被占用，请先关闭占用进程或换端口。" }
if (Test-Port $GatewayPort) { throw "端口 $GatewayPort 已被占用，请先关闭占用进程或换端口。" }

Write-Host "启动模拟网关 (端口 $SimPort) ..."
$simArgs = @('simulator/run.mjs', '--host', '0.0.0.0', '--port', "$SimPort")
$sim = Start-Process -FilePath $node -ArgumentList $simArgs -WorkingDirectory $Root -PassThru -WindowStyle Normal
if ($sim.HasExited) { throw "模拟网关启动失败，退出码 $($sim.ExitCode)" }

$health = "http://127.0.0.1:$SimPort/api/health"
if (-not (Wait-Http $health)) {
  Stop-Process -Id $sim.Id -Force -ErrorAction SilentlyContinue
  throw "模拟网关未在预期时间内就绪: $health"
}
Write-Host "模拟网关就绪: http://localhost:$SimPort/"

Write-Host "启动独立灯光设备 (端口 $DevicePort) ..."
$deviceArgs = @(
  'simulator/run.mjs',
  '--host', '0.0.0.0',
  '--port', "$DevicePort",
  '--mode', 'device',
  '--device', 'light',
  '--id', 'sim-standalone-light-1',
  '--name', '独立书房灯'
)
$deviceSim = Start-Process -FilePath $node -ArgumentList $deviceArgs -WorkingDirectory $Root -PassThru -WindowStyle Normal
if ($deviceSim.HasExited) { throw "独立灯光设备启动失败，退出码 $($deviceSim.ExitCode)" }
$deviceHealth = "http://127.0.0.1:$DevicePort/api/health"
if (-not (Wait-Http $deviceHealth)) {
  Stop-Process -Id $sim.Id -Force -ErrorAction SilentlyContinue
  Stop-Process -Id $deviceSim.Id -Force -ErrorAction SilentlyContinue
  throw "独立灯光设备未在预期时间内就绪: $deviceHealth"
}
Write-Host "独立灯光设备就绪: http://localhost:$DevicePort/"

Write-Host "启动中心网关 (端口 $GatewayPort) ..."
$gwArgs = @(
  'gateway/main.mjs',
  '--host', '0.0.0.0',
  '--port', "$GatewayPort",
  '--lan', "http://127.0.0.1:$SimPort",
  '--lan', "http://127.0.0.1:$DevicePort",
  '--allow-insecure-lan',
  '--no-sim'
)
$gw = Start-Process -FilePath $node -ArgumentList $gwArgs -WorkingDirectory $Root -PassThru -WindowStyle Normal

$gwReady = $false
for ($i = 0; $i -lt 40; $i++) {
  if ($gw.HasExited) { break }
  if (Test-Port $GatewayPort) { $gwReady = $true; break }
  Start-Sleep -Milliseconds 400
}
if (-not $gwReady) {
  Stop-Process -Id $gw.Id -Force -ErrorAction SilentlyContinue
  Stop-Process -Id $sim.Id -Force -ErrorAction SilentlyContinue
  Stop-Process -Id $deviceSim.Id -Force -ErrorAction SilentlyContinue
  throw "网关未在预期时间内监听 $GatewayPort 端口，请查看打开的三个窗口中的日志。"
}

$pids = @{
  simulator = $sim.Id
  deviceSimulator = $deviceSim.Id
  gateway = $gw.Id
  simPort = $SimPort
  devicePort = $DevicePort
  gatewayPort = $GatewayPort
  startedAt = (Get-Date).ToString('o')
}
$pids | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Runtime 'pids.json') -Encoding utf8

$lanIp = Get-LanIp
Write-Host ''
Write-Host '==============================================' -ForegroundColor Cyan
Write-Host '  智能家居演示环境已启动' -ForegroundColor Cyan
Write-Host '==============================================' -ForegroundColor Cyan
Write-Host "  网关调试 : http://localhost:$SimPort/"
Write-Host "  独立灯调试: http://localhost:$DevicePort/"
Write-Host "  局域网   : http://$lanIp`:$SimPort/"
Write-Host "  网关地址 : ws://$lanIp`:$GatewayPort"
Write-Host ''
Write-Host '  App 账号 :'
Write-Host '    管理员    admin  / admin12345'
Write-Host '    普通用户  member / member12345'
Write-Host ''
Write-Host '  设备：模拟网关 4 台 + 独立书房灯 1 台（共 5 台）'
Write-Host '  独立设备无需手动添加，脚本已作为单独设备接入'
Write-Host ''
Write-Host '  停止服务: .\stop-all.ps1' -ForegroundColor Yellow
Write-Host '==============================================' -ForegroundColor Cyan
Write-Host ''

if (-not $NoBrowser) {
  Start-Process "http://localhost:$SimPort/" | Out-Null
}
