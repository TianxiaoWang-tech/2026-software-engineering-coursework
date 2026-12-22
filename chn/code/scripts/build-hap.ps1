# scripts/build-hap.ps1
# 从命令行构建 HAP：处理 ASCII 路径、插件 shim、SDK 环境变量。
# 详细背景见 docs/08-build-guide.md
#
# 用法（需完全访问权限，因为 hvigor 要 spawn cmd.exe）：
#   pwsh -File scripts\build-hap.ps1 -BuildDir D:\homecontrol
#
# 参数：
#   -BuildDir   纯 ASCII 构建目录（默认 D:\homecontrol）
#   -Version    按需覆盖 SDK 版本。省略时保留现有产品配置
#   -Product    构建指定产品。省略时使用工程默认产品
#   -SkipSync   使用已在 DevEco 配置目标系统及签名的构建目录

param(
  [string]$BuildDir = 'D:\homecontrol',
  # 实测结论：API 26+ 用 '26.0.0'（不能带括号），见 docs/08-build-guide.md
  [string]$Version  = '',
  [string]$Product = '',
  # 可显式传入 DevEco Studio 安装目录；不传则自动探测常见位置。
  [string]$DevEcoHome = '',
  [switch]$SkipSync
)

$ErrorActionPreference = 'Stop'
$repo   = Split-Path -Parent $PSScriptRoot
$mobile = Join-Path $repo 'mobile'

if (-not $DevEcoHome) {
  $candidates = @(
    'D:\Huawei\DevEco Studio',
    'C:\Program Files\Huawei\DevEco Studio',
    'C:\Program Files (x86)\Huawei\DevEco Studio'
  )
  $profileHuawei = Join-Path $env:USERPROFILE 'Huawei'
  if (Test-Path $profileHuawei) {
    $candidates += @(Get-ChildItem $profileHuawei -Directory -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -match 'Studio|DeEco' } | ForEach-Object { $_.FullName })
  }
  foreach ($c in $candidates) {
    if (Test-Path (Join-Path $c 'tools\node\node.exe')) { $DevEcoHome = $c; break }
  }
}
if (-not $DevEcoHome) {
  throw "未找到 DevEco Studio，请用 -DevEcoHome 指定安装目录。"
}
$devEco = $DevEcoHome
$sdk    = Join-Path $devEco 'sdk'          # 注意：指向 sdk 父目录，不是 sdk\default
$sdkDefault = Join-Path $sdk 'default'
$node   = Join-Path $devEco 'tools\node\node.exe'
$shim   = Join-Path $BuildDir 'shim\node_modules'
$proj   = Join-Path $BuildDir 'mobile'

function Write-Step($msg) { Write-Host "==> $msg" -ForegroundColor Cyan }

# 0. 前置检查
if ($BuildDir -match '[^\x00-\x7F]') {
  throw "构建目录必须是纯 ASCII：$BuildDir"
}
if (-not (Test-Path $devEco)) { throw "未找到 DevEco Studio：$devEco" }
if (-not (Test-Path $node))   { throw "未找到内置 node：$node" }

# 1. 同步工程到 ASCII 路径
if (-not $SkipSync) {
  Write-Step "同步工程到 $proj"
  New-Item -ItemType Directory -Path $proj -Force | Out-Null
  robocopy $mobile $proj /E /XD node_modules .hvigor build oh_modules /XF signing.local.json5 /NFL /NDL /NJH /NJS /NP | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "robocopy 失败：$LASTEXITCODE" }
}

# 2. 准备插件 shim（优先联接，失败则复制）
Write-Step "准备 hvigor shim"
New-Item -ItemType Directory -Path (Join-Path $shim '@ohos') -Force | Out-Null
$pairs = @(
  @{ Link = Join-Path $shim '@ohos\hvigor';             Target = Join-Path $devEco 'tools\hvigor\hvigor' },
  @{ Link = Join-Path $shim '@ohos\hvigor-ohos-plugin'; Target = Join-Path $devEco 'tools\hvigor\hvigor-ohos-plugin' }
)
foreach ($p in $pairs) {
  if (Test-Path (Join-Path $p.Link 'package.json')) { continue }
  if (Test-Path $p.Link) { Remove-Item $p.Link -Recurse -Force }
  cmd /c mklink /J "$($p.Link)" "$($p.Target)" 2>$null | Out-Null
  if (-not (Test-Path (Join-Path $p.Link 'package.json'))) {
    Write-Host "    联接失败，改为复制（约 225 MB）…"
    Copy-Item -Recurse -Force $p.Target $p.Link
  }
}

# 3. 保留工程产品和签名配置
$profilePath = Join-Path $proj 'build-profile.json5'
if (-not (Test-Path -LiteralPath $profilePath -PathType Leaf)) { throw "未找到工程配置：$profilePath" }
$profile = Get-Content -LiteralPath $profilePath -Raw -Encoding utf8
$signingFile = Join-Path $mobile 'signing.local.json5'
if (-not $SkipSync -and (Test-Path -LiteralPath $signingFile -PathType Leaf)) {
  $signing = (Get-Content -LiteralPath $signingFile -Raw -Encoding utf8).Trim()
  if ($signing -notmatch '^\s*\[') { throw 'signing.local.json5 必须是 signingConfigs 数组' }
  $signingUsable = $true
  $signingMissing = ''
  try {
    $configs = @($signing | ConvertFrom-Json)
    foreach ($cfg in $configs) {
      $material = $cfg.material
      if (-not $material) { continue }
      foreach ($candidate in @($material.certpath, $material.profile, $material.storeFile)) {
        if ($candidate -and -not (Test-Path -LiteralPath $candidate)) {
          $signingUsable = $false
          $signingMissing = $candidate
          break
        }
      }
      if (-not $signingUsable) { break }
    }
  } catch {
    $signingUsable = $false
  }
  if ($signingUsable) {
    $profile = [regex]::new('"signingConfigs"\s*:\s*\[\s*\]').Replace(
      $profile, [System.Text.RegularExpressions.MatchEvaluator]{ param($match) '"signingConfigs": ' + $signing }, 1)
  } else {
    Write-Host "    签名配置不可用（缺少: $signingMissing），本次构建为 unsigned" -ForegroundColor Yellow
  }
}
if ($Version) {
  if ($Version -notmatch '^\d+(\.\d+){0,2}(\(\d+\))?$') { throw 'SDK 版本格式不正确，请使用 DevEco 生成的值' }
  $versionPattern = '(?<name>"(?:compatibleSdkVersion|targetSdkVersion)"\s*:\s*")[^"]+(")'
  if ($profile -notmatch $versionPattern) { throw '未找到可覆盖的 SDK 版本。请在 DevEco 中配置产品' }
  $profile = [regex]::Replace($profile, $versionPattern, ('${name}' + $Version + '"'))
}
Set-Content -LiteralPath $profilePath -Value $profile -Encoding utf8 -NoNewline
Set-Content -LiteralPath (Join-Path $proj 'local.properties') -Value ("sdk.dir=" + $sdk.Replace('\', '/')) -Encoding utf8

# 4. 构建
Write-Step "hvigor assembleHap"
$env:NODE_PATH        = $shim
$env:NODE_HOME        = Join-Path $devEco 'tools\node'
$env:DEVECO_SDK_HOME  = $sdk
$env:PATH = "$env:NODE_HOME;$(Join-Path $devEco 'tools\ohpm\bin');$(Join-Path $sdkDefault 'openharmony\toolchains');$env:PATH"

$hvigor = Join-Path $shim '@ohos\hvigor\bin\hvigor.js'
$stdout = Join-Path $BuildDir 'hvigor.stdout.log'
$stderr = Join-Path $BuildDir 'hvigor.stderr.log'
# 用 Start-Process 收口 stderr，避免 PowerShell 5 把 hvigor 的 WARN 当成终止错误。
$buildArgs = @('"' + $hvigor + '"', '--no-daemon')
if ($Product) {
  if ($Product -notmatch '^[a-zA-Z0-9_-]+$') { throw '产品名称仅可包含字母、数字、下划线和连字符' }
  $buildArgs += @('-p', "product=$Product")
}
$buildArgs += 'assembleHap'
$proc = Start-Process -FilePath $node `
  -ArgumentList $buildArgs `
  -WorkingDirectory $proj -NoNewWindow -Wait -PassThru `
  -RedirectStandardOutput $stdout -RedirectStandardError $stderr
$out = ''
if (Test-Path $stdout) { $out += (Get-Content -LiteralPath $stdout -Raw) }
if (Test-Path $stderr) { $out += "`n" + (Get-Content -LiteralPath $stderr -Raw) }
$clean = $out -replace '\x1b\[[0-9;]*m', ''
($clean -split "`n" | Where-Object { $_.Trim() -ne '' } | Select-Object -Last 12) | ForEach-Object { Write-Host "    $_" }
if ($proc.ExitCode -ne 0) {
  Write-Host "hvigor 构建失败（exit=$($proc.ExitCode)），完整日志：" -ForegroundColor Yellow
  Write-Host "  $stdout"
  Write-Host "  $stderr"
  exit $proc.ExitCode
}

# 5. 产物回拷
$outputProduct = if ($Product) { $Product } else { 'default' }
$outputs = Join-Path $proj "entry\build\$outputProduct\outputs"
$haps = @(Get-ChildItem -LiteralPath $outputs -Recurse -Filter '*.hap' -File -ErrorAction SilentlyContinue)
if ($haps.Count -eq 0) {
  Write-Host ""
  Write-Host "未产出 HAP。常见原因：" -ForegroundColor Yellow
  Write-Host "  - 00303312：SDK 版本写法不对（见 docs/08-build-guide.md 第 4 节）"
  Write-Host "  - 00308018 + spawn EPERM：未用完全访问权限运行"
  exit 1
}

$outDir = Join-Path $repo 'build-output'
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
foreach ($h in $haps) {
  Copy-Item $h.FullName (Join-Path $outDir $h.Name) -Force
  Write-Step ("产出: " + (Join-Path $outDir $h.Name) + "  (" + [math]::Round($h.Length/1KB,1) + " KB)")
}
