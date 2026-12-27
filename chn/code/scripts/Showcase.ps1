# Companion for the existing local HomeControl emulator. Does not replace the LAN demo on 8765.
$ErrorActionPreference='Stop'
$base='D:\Huawei'
$env:TEMP=$env:TMP="$base\Temp"
$env:HOME=$env:USERPROFILE="$base\DevHome"
$env:APPDATA="$env:HOME\AppData\Roaming"
$env:LOCALAPPDATA="$env:HOME\AppData\Local"
$hdc="$base\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
$node="$base\DevEco Studio\tools\node\node.exe"
$phone='127.0.0.1:15555'
if (-not ((& $hdc list targets) -match '127\.0\.0\.1:15555')) {
  & "$PSScriptRoot\..\.runtime\Start-HomeControl.ps1"
}
if(Get-NetTCPConnection -LocalPort 8877 -State Listen -ErrorAction SilentlyContinue){throw 'Port 8877 is in use.'}
$added = -not ((& $hdc -t $phone fport ls) -match 'tcp:8877 tcp:8877')
if($added) {
  $reply=& $hdc -t $phone rport tcp:8877 tcp:8877
  if(-not ($reply -match 'OK')){throw "Forwarding failed: $reply"}
}
try {
  & $node "$PSScriptRoot\showcase.mjs"
} finally {
  if ($added) { & $hdc -t $phone fport rm tcp:8877 tcp:8877 }
}
