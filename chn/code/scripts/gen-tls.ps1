<#
Generate a demo self-signed CA and server certificate for wss:// demo.
The CA public certificate is copied into mobile/.../rawfile/ca.pem so that
the App can trust it after rebuilding the HAP.

Default SAN: IP:10.0.2.2,IP:127.0.0.1,DNS:localhost
For a real phone add the LAN IP, e.g.:
  -San "IP:10.0.2.2,IP:127.0.0.1,IP:192.168.1.50,DNS:localhost"
#>
param(
    [string]$San = 'IP:10.0.2.2,IP:127.0.0.1,DNS:localhost',
    [string]$OutDir = '.runtime\tls',
    [string]$OpenSsl = 'C:\Program Files\Git\usr\bin\openssl.exe',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path -LiteralPath $OpenSsl)) {
    throw "openssl not found: $OpenSsl (use -OpenSsl to specify it)"
}
if (-not [System.IO.Path]::IsPathRooted($OutDir)) {
    $OutDir = Join-Path $Root $OutDir
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

function Invoke-OpenSsl {
    param([string[]]$Arguments)
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $OpenSsl @Arguments 2>&1 | Out-Null
        return $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $old
    }
}

$caKey = Join-Path $OutDir 'ca.key'
$caPem = Join-Path $OutDir 'ca.pem'
$srvKey = Join-Path $OutDir 'server.key'
$srvCsr = Join-Path $OutDir 'server.csr'
$srvCrt = Join-Path $OutDir 'server.crt'
$srvExt = Join-Path $OutDir 'server.ext'

if ($Force -or -not (Test-Path -LiteralPath $caPem)) {
    if ((Invoke-OpenSsl @('genrsa', '-out', $caKey, '2048')) -ne 0) { throw 'openssl genrsa (CA) failed' }
    if ((Invoke-OpenSsl @('req', '-x509', '-new', '-nodes', '-key', $caKey, '-sha256', '-days', '3650', '-subj', '/CN=HomeControl Demo CA', '-out', $caPem)) -ne 0) {
        throw 'openssl req (CA) failed'
    }
    Remove-Item -LiteralPath $srvKey, $srvCrt, $srvCsr -Force -ErrorAction SilentlyContinue
}

if ($Force -or -not (Test-Path -LiteralPath $srvKey)) {
    if ((Invoke-OpenSsl @('genrsa', '-out', $srvKey, '2048')) -ne 0) { throw 'openssl genrsa (server) failed' }
}

$extContent = @"
basicConstraints=CA:FALSE
keyUsage=digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=$San
"@
$extContent | Out-File -FilePath $srvExt -Encoding ascii

$cn = ($San -split ',')[0] -replace '^(IP|DNS):', ''
if ((Invoke-OpenSsl @('req', '-new', '-key', $srvKey, '-subj', "/CN=$cn", '-out', $srvCsr)) -ne 0) {
    throw 'openssl req (server) failed'
}
if ((Invoke-OpenSsl @('x509', '-req', '-in', $srvCsr, '-CA', $caPem, '-CAkey', $caKey, '-CAcreateserial', '-out', $srvCrt, '-days', '825', '-sha256', '-extfile', $srvExt)) -ne 0) {
    throw 'openssl x509 signing failed'
}

$rawDir = Join-Path $Root 'mobile\entry\src\main\resources\rawfile'
New-Item -ItemType Directory -Force -Path $rawDir | Out-Null
Copy-Item -LiteralPath $caPem -Destination (Join-Path $rawDir 'ca.pem') -Force

Write-Host "CA        : $caPem"
Write-Host "Server crt: $srvCrt"
Write-Host "Server key: $srvKey"
Write-Host "CA copied : $(Join-Path $rawDir 'ca.pem') (rebuild HAP to apply)"
