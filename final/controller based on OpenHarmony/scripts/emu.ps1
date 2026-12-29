<#
.SYNOPSIS
    安装 HAP 并在模拟器上完成登录，停在首页。

.DESCRIPTION
    前置：控制中心在宿主机监听 0.0.0.0:8765（control-center 独立部署版）：

            $env:GATEWAY_ADMIN_PASSWORD = '<管理员口令，≥12 位>'
            $env:GATEWAY_KEYSTORE_PASSPHRASE = '<密钥库口令，≥12 位且与上面不同>'
            node control-center/gateway/main.mjs --host 0.0.0.0 --port 8765 --allow-insecure-lan

    登录用户名默认 admin，可用环境变量 GATEWAY_ADMIN_NAME 指定；口令默认读
    GATEWAY_ADMIN_PASSWORD。未设置时退回旧演示账号 admin/admin12345 —— 该账号只允许
    回环监听（127.0.0.1），所以跑模拟器时必须先设 GATEWAY_ADMIN_PASSWORD。

    模拟器（QEMU 用户态网络）里宿主机是 10.0.2.2，因此网关地址填 10.0.2.2。
    控件全部按类型/文本定位，版式变动不用改脚本。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts/emu.ps1
#>
param(
    [string]$Device = '127.0.0.1:5555',
    [string]$HostIp = '10.0.2.2',
    [string]$User = '',
    [string]$Password = '',
    [string]$Hap = 'C:\hcb\mobile\entry\build\default\outputs\default\entry-default-signed.hap',
    [string]$ShotDir = 'C:\hcb\shots',
    [switch]$SkipInstall,
    [switch]$Tls
)

$ErrorActionPreference = 'Stop'

# 取值优先级：命令行参数 > 环境变量 > 演示默认值
if (-not $User) { $User = if ($env:GATEWAY_ADMIN_NAME) { $env:GATEWAY_ADMIN_NAME } else { 'admin' } }
if (-not $Password) { $Password = if ($env:GATEWAY_ADMIN_PASSWORD) { $env:GATEWAY_ADMIN_PASSWORD } else { 'admin12345' } }
if ($Password -eq 'admin12345') {
    Write-Host '[warn] 未通过 -Password 或 GATEWAY_ADMIN_PASSWORD 提供口令，使用演示口令（仅回环监听可用）'
}
. (Join-Path $PSScriptRoot 'emu-lib.ps1')
Set-EmuTarget -Device $Device -ShotDir $ShotDir

if (-not $SkipInstall) {
    if (-not (Test-Path $Hap)) { throw "找不到 HAP：$Hap" }
    $r = & $script:HDC -t $script:Device install -r $Hap 2>&1
    if ($r -match 'fail') { throw "安装失败：$r" }
    Write-Host '[install] ok'
}

Hdc "aa force-stop $($script:Bundle)" | Out-Null
Start-Sleep -Milliseconds 800
Hdc "aa start -a $($script:Ability) -b $($script:Bundle)" | Out-Null
# 等待登录页就绪（冷启动 + 复制 CA 可能超过 3 秒）
$ready = $false
for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep -Milliseconds 500
    if (@((Get-Nodes) | Where-Object { $_.type -eq 'TextInput' }).Count -ge 4) { $ready = $true; break }
}
if (-not $ready) { throw '登录页未在 10 秒内出现' }

# 登录页：输入框顺序 = 网关地址 / 端口 / 用户名 / 口令
$hostText = Set-Field -Index 0 -Value $HostIp
$userText = Set-Field -Index 2 -Value $User
$pwdText = Set-Field -Index 3 -Value $Password
Write-Host "[form] host='$hostText' user='$userText' pwd='$pwdText'"

if ($Tls) {
    # 登录页的 TLS 开关（Toggle 认 click）
    $tg = Find-Node -Type 'Toggle' -Index 0
    Tap-Point $tg.x $tg.y
    Start-Sleep -Milliseconds 600
}

Tap-Text '连接并登录' -WaitMs 3500
Start-Sleep -Seconds 2
Shot 'after-login'
Write-Host "[screen] $(Get-ScreenText)"
