<#
.SYNOPSIS
    诊断脚本：确认哪一类合成输入能真正驱动 Toggle / Slider。

.DESCRIPTION
    背景：uitest 的 click 曾在 Toggle 上"看起来有效"，但实际状态没变。
    本脚本用"网关真实状态"作为唯一判据，逐个试 click / swipe(带位移) / drag，
    打印每一步之后 sim-light-living 的真实开关值。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts/emu-input-test.ps1
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'emu-lib.ps1')
Set-EmuTarget -Device '127.0.0.1:5555'
$probe = Join-Path (Split-Path $PSScriptRoot -Parent) '.runtime\probe3.mjs'

function Get-LightState {
    $out = & node $probe 2>&1 | Select-String -Pattern 'sim-light-living' | ForEach-Object { $_.Line }
    if ($out -match '"switch":(true|false)') { return $Matches[1] }
    return 'unknown'
}

Hdc "aa start -a EntryAbility -b com.example.homecontrol" | Out-Null
Start-Sleep -Seconds 3
if (-not (Test-OnHome)) { Back; Start-Sleep -Milliseconds 800 }
if (-not (Test-OnHome)) { throw '没有回到首页，无法继续' }

Tap-Text '照明中心' -WaitMs 2500
$tg = Find-Node -Type 'Toggle' -Index 0
Write-Host "[toggle] ($($tg.x),$($tg.y))"
Write-Host "[before] switch=$(Get-LightState)"

# ① 合成 click
Tap-Point $tg.x $tg.y
Start-Sleep -Seconds 2
Write-Host "[after click] switch=$(Get-LightState)"

# ② 带位移的 swipe（模拟真实拨动）
& $script:HDC -t $script:Device shell uitest uiInput swipe ($tg.x - 40) $tg.y ($tg.x + 40) $tg.y 800 2>&1 | Out-Null
Start-Sleep -Seconds 2
Write-Host "[after swipe] switch=$(Get-LightState)"

# ③ drag
& $script:HDC -t $script:Device shell uitest uiInput drag ($tg.x - 40) $tg.y ($tg.x + 40) $tg.y 400 2>&1 | Out-Null
Start-Sleep -Seconds 2
Write-Host "[after drag] switch=$(Get-LightState)"
