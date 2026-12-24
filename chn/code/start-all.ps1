# 一键启动：局域网模拟器 + 独立灯光设备 + 格力协议模拟网关 + 中心网关
# 用法：
#   .\start-all.ps1                     # 默认明文 ws://，App 无需打开 TLS 开关
#   .\start-all.ps1 -Tls                # 启用 TLS/wss（自动生成证书、同步 CA、必要时重建 HAP）
#   .\start-all.ps1 -Tls -RegenTls      # 重新生成自签 CA 和服务器证书并自动重建 HAP
#   .\start-all.ps1 -Tls -NoBuildHap    # CA 变化时跳过自动构建 HAP
#   .\start-all.ps1 -ResetState         # 清空网关持久化状态（成员/ACL/网关等）
#   .\start-all.ps1 -NoBrowser          # 不自动打开调试网页
#   .\start-all.ps1 -NoGree             # 不启动格力协议模拟网关
#   .\start-all.ps1 -SimPort 9100 -DevicePort 9101 -GatewayPort 8765

param(
  [int]$SimPort = 9100,
  [int]$DevicePort = 9101,
  [int]$GatewayPort = 8765,
  [switch]$ResetState,
  [switch]$NoBrowser,
  [switch]$NoGree,
  [switch]$Tls,
  [switch]$NoTls,
  [switch]$RegenTls,
  [switch]$NoBuildHap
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

function Test-UdpPort([int]$Port) {
  try {
    return [bool](Get-NetUDPEndpoint -LocalPort $Port -ErrorAction Stop | Select-Object -First 1)
  } catch {
    return $false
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
if (-not $NoGree -and (Test-UdpPort 7000)) {
  throw "UDP 端口 7000 已被占用（格力模拟协议默认端口），请先关闭占用进程。"
}

$lanIp = Get-LanIp
$tlsEnabled = ($Tls -or $RegenTls) -and -not $NoTls
$tlsCert = ''
$tlsKey = ''
$tlsSan = ''
if ($tlsEnabled) {
  $tlsDir = Join-Path $Runtime 'tls'
  $tlsCert = Join-Path $tlsDir 'server.crt'
  $tlsKey = Join-Path $tlsDir 'server.key'
  $tlsCa = Join-Path $tlsDir 'ca.pem'
  $rawCaDir = Join-Path $Root 'mobile\entry\src\main\resources\rawfile'
  $rawCa = Join-Path $rawCaDir 'ca.pem'
  $sanParts = @('IP:10.0.2.2', 'IP:127.0.0.1', 'DNS:localhost')
  if ($lanIp -and $lanIp -ne 'localhost' -and $lanIp -notmatch '^127\.') {
    $lanEntry = "IP:$lanIp"
    if ($sanParts -notcontains $lanEntry) { $sanParts += $lanEntry }
  }
  $tlsSan = $sanParts -join ','

  $oldRawHash = if (Test-Path -LiteralPath $rawCa) {
    (Get-FileHash -LiteralPath $rawCa -Algorithm SHA256).Hash
  } else {
    ''
  }
  $needCert = $RegenTls -or -not (Test-Path -LiteralPath $tlsCert) -or -not (Test-Path -LiteralPath $tlsKey) -or -not (Test-Path -LiteralPath $tlsCa)
  if ($needCert) {
    Write-Host "生成 TLS 证书 (SAN: $tlsSan) ..."
    Push-Location $Root
    try {
      $genArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Root 'scripts\gen-tls.ps1'), '-OutDir', $tlsDir, '-San', $tlsSan)
      if ($RegenTls) { $genArgs += '-Force' }
      & powershell @genArgs
    } finally {
      Pop-Location
    }
    if (-not (Test-Path -LiteralPath $tlsCert) -or -not (Test-Path -LiteralPath $tlsKey) -or -not (Test-Path -LiteralPath $tlsCa)) {
      throw 'TLS 证书生成失败，请检查 scripts\gen-tls.ps1、OpenSSL 路径，或不带 -Tls 以明文模式启动。'
    }
  } elseif (Test-Path -LiteralPath $tlsCa) {
    $runtimeHash = (Get-FileHash -LiteralPath $tlsCa -Algorithm SHA256).Hash
    if ((Test-Path -LiteralPath $rawCa) -and ((Get-FileHash -LiteralPath $rawCa -Algorithm SHA256).Hash -ne $runtimeHash)) {
      New-Item -ItemType Directory -Force -Path $rawCaDir | Out-Null
      Copy-Item -LiteralPath $tlsCa -Destination $rawCa -Force
    }
  }

  $newRawHash = if (Test-Path -LiteralPath $rawCa) {
    (Get-FileHash -LiteralPath $rawCa -Algorithm SHA256).Hash
  } else {
    ''
  }
  $caUpdated = ($oldRawHash -ne $newRawHash)
  if ($caUpdated -and -not $NoBuildHap) {
    Write-Host 'App 内置 CA 已更新，自动重新构建 HAP ...'
    try {
      & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'scripts\build-hap.ps1') -BuildDir 'D:\homecontrol'
      if ($LASTEXITCODE -ne 0) {
        Write-Host 'HAP 自动构建失败；请手动运行 scripts\build-hap.ps1 并安装新 HAP。' -ForegroundColor Yellow
      }
    } catch {
      Write-Host 'HAP 自动构建失败；请手动运行 scripts\build-hap.ps1 并安装新 HAP。' -ForegroundColor Yellow
    }
  } elseif ($caUpdated -and $NoBuildHap) {
    Write-Host '内置 CA 已更新但跳过了 HAP 构建 (-NoBuildHap)，请手动重新构建并安装 HAP。' -ForegroundColor Yellow
  }

  if ($env:GATEWAY_ADMIN_PASSWORD) {
    $adminPwd = $env:GATEWAY_ADMIN_PASSWORD
    $ksPwd = $env:GATEWAY_KEYSTORE_PASSPHRASE
    if ($adminPwd.Trim().Length -lt 12) {
      throw '设置了 GATEWAY_ADMIN_PASSWORD 时，非回环 TLS 要求口令至少 12 位。'
    }
    if (-not $ksPwd -or $ksPwd.Length -lt 12 -or $ksPwd -eq 'home-control-dev' -or $ksPwd -eq $adminPwd) {
      throw '设置了管理员口令时，还需要设置 GATEWAY_KEYSTORE_PASSPHRASE（至少 12 位且不同于管理员口令）。'
    }
  }
  Write-Host "TLS 已启用: .runtime\tls\server.crt (SAN: $tlsSan)"
} else {
  Write-Host 'TLS 未启用（默认明文 ws://；需要 TLS 请加 -Tls）'
}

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

$greeSim = $null
$greeReady = $false
$greeLog = Join-Path $Runtime 'gree-emulator.log'
$greeErr = Join-Path $Runtime 'gree-emulator.err.log'
if (-not $NoGree) {
  Remove-Item -LiteralPath $greeLog, $greeErr -Force -ErrorAction SilentlyContinue
  Write-Host "启动格力协议模拟网关 (UDP 7000) ..."
  $greeArgs = @('simulator/vendor-gree.mjs')
  $greeSim = Start-Process -FilePath $node -ArgumentList $greeArgs -WorkingDirectory $Root `
    -PassThru -NoNewWindow -RedirectStandardOutput $greeLog -RedirectStandardError $greeErr
  for ($i = 0; $i -lt 40; $i++) {
    if ($greeSim.HasExited) { break }
    if (Test-Path -LiteralPath $greeLog) {
      $text = Get-Content -LiteralPath $greeLog -Raw -ErrorAction SilentlyContinue
      if ($text -and $text -match 'Listening on 127\.0\.0\.1:7000') { $greeReady = $true; break }
    }
    Start-Sleep -Milliseconds 300
  }
  if ($greeReady) {
    Write-Host "格力协议模拟网关就绪: UDP 127.0.0.1:7000（2 台模拟空调）"
  } else {
    if ($greeSim -and -not $greeSim.HasExited) {
      Stop-Process -Id $greeSim.Id -Force -ErrorAction SilentlyContinue
    }
    $greeSim = $null
    Write-Host "格力协议模拟网关未就绪，已跳过该设备网关。请先安装协议库：" -ForegroundColor Yellow
    Write-Host "  python -m venv .runtime\venv" -ForegroundColor Yellow
    Write-Host "  .\.runtime\venv\Scripts\python.exe -m pip install -r gateway\drivers\python\requirements.txt" -ForegroundColor Yellow
    if (Test-Path -LiteralPath $greeErr) {
      $errText = Get-Content -LiteralPath $greeErr -Raw -ErrorAction SilentlyContinue
      if ($errText) {
        $lastLine = ($errText.Trim() -split "`n" | Select-Object -Last 1)
        Write-Host ("  " + $lastLine) -ForegroundColor DarkGray
      }
    }
  }
} else {
  Write-Host "已跳过格力协议模拟网关 (-NoGree)"
}

Write-Host "启动中心网关 (端口 $GatewayPort) ..."
$gwArgs = @(
  'gateway/main.mjs',
  '--host', '0.0.0.0',
  '--port', "$GatewayPort",
  '--lan', "http://127.0.0.1:$SimPort",
  '--lan', "http://127.0.0.1:$DevicePort",
  '--no-sim'
)
if ($tlsEnabled) {
  $gwArgs += @('--tls-cert', $tlsCert, '--tls-key', $tlsKey)
  # 未设置管理员口令时保留演示账号（TLS 已加密传输）
  if (-not $env:GATEWAY_ADMIN_PASSWORD) { $gwArgs += '--allow-insecure-lan' }
} else {
  $gwArgs += '--allow-insecure-lan'
}
if ($greeReady) {
  $gwArgs += @('--gree', '127.0.0.1')
}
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
  if ($greeSim) { Stop-Process -Id $greeSim.Id -Force -ErrorAction SilentlyContinue }
  throw "网关未在预期时间内监听 $GatewayPort 端口，请查看已启动窗口中的日志。"
}

$pids = @{
  simulator = $sim.Id
  deviceSimulator = $deviceSim.Id
  greeSimulator = if ($greeSim) { $greeSim.Id } else { $null }
  gateway = $gw.Id
  simPort = $SimPort
  devicePort = $DevicePort
  gatewayPort = $GatewayPort
  tls = $tlsEnabled
  startedAt = (Get-Date).ToString('o')
}
$pids | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Runtime 'pids.json') -Encoding utf8

$gatewayScheme = if ($tlsEnabled) { 'wss' } else { 'ws' }
Write-Host ''
Write-Host '==============================================' -ForegroundColor Cyan
Write-Host '  智能家居演示环境已启动' -ForegroundColor Cyan
Write-Host '==============================================' -ForegroundColor Cyan
Write-Host "  网关调试 : http://localhost:$SimPort/"
Write-Host "  独立灯调试: http://localhost:$DevicePort/"
if ($greeReady) {
  Write-Host "  格力模拟 : UDP 127.0.0.1:7000（日志 .runtime\gree-emulator.log）"
}
Write-Host "  局域网   : http://$lanIp`:$SimPort/"
Write-Host "  网关地址 : ${gatewayScheme}://$lanIp`:$GatewayPort"
if ($tlsEnabled) {
  Write-Host "  TLS      : 已启用（证书 .runtime\tls\server.crt，SAN 含 $lanIp / 10.0.2.2）"
  Write-Host '  App 登录 : 打开“使用 TLS（wss://）”，地址填上面局域网 IP（模拟器可填 10.0.2.2）'
} else {
  Write-Host '  TLS      : 未启用（App 关闭 TLS 开关，使用 ws://）'
}
Write-Host ''
if ($env:GATEWAY_ADMIN_PASSWORD) {
  $adminName = if ($env:GATEWAY_ADMIN_NAME) { $env:GATEWAY_ADMIN_NAME } else { 'admin' }
  Write-Host '  App 账号 :'
  Write-Host "    管理员    $adminName / GATEWAY_ADMIN_PASSWORD"
  Write-Host '    演示账号  已关闭（设置了 GATEWAY_ADMIN_PASSWORD）'
} else {
  Write-Host '  App 账号 :'
  Write-Host '    管理员    admin  / admin12345'
  Write-Host '    普通用户  member / member12345'
  Write-Host '    访客      guest  / guest12345'
}
Write-Host ''
if ($greeReady) {
  Write-Host '  设备：模拟网关 4 台 + 独立书房灯 1 台 + 格力模拟空调 2 台（共 7 台）'
  Write-Host '  所有设备网关均已自动接入中心网关'
} else {
  Write-Host '  设备：模拟网关 4 台 + 独立书房灯 1 台（共 5 台）'
  Write-Host '  独立设备无需手动添加，脚本已作为单独设备接入'
}
Write-Host ''
Write-Host '  停止服务: .\stop-all.ps1' -ForegroundColor Yellow
Write-Host '==============================================' -ForegroundColor Cyan
Write-Host ''

if (-not $NoBrowser) {
  Start-Process "http://localhost:$SimPort/" | Out-Null
}
