<#
.SYNOPSIS
    生成控制中心 wss:// 演示用自签 CA 与服务器证书，并把 CA 写入手机端 rawfile。

.DESCRIPTION
    生成的私钥与服务器证书放在 .runtime\tls（已 gitignore，不入库），
    CA 公钥证书复制到 mobile/entry/src/main/resources/rawfile/ca.pem 并随 HAP 打包。
    手机端开启「使用 TLS（wss://）」后会用该 CA 校验服务器证书。

    证书 SAN 默认包含模拟器访问宿主机的 10.0.2.2、回环 127.0.0.1 与 localhost；
    真机演示请用 -San 追加网关主机的局域网 IP，例如：
      -San "IP:10.0.2.2,IP:127.0.0.1,IP:192.168.1.50,DNS:localhost"

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts/gen-tls.ps1
    powershell -ExecutionPolicy Bypass -File scripts/gen-tls.ps1 -Force
#>
param(
    [string]$San = 'IP:10.0.2.2,IP:127.0.0.1,DNS:localhost',
    [string]$OutDir = '.runtime\tls',
    [string]$OpenSsl = 'C:\Program Files\Git\usr\bin\openssl.exe',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path $OpenSsl)) { throw "找不到 openssl：$OpenSsl（请用 -OpenSsl 指定）" }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$caKey = Join-Path $OutDir 'ca.key'
$caPem = Join-Path $OutDir 'ca.pem'
$srvKey = Join-Path $OutDir 'server.key'
$srvCsr = Join-Path $OutDir 'server.csr'
$srvCrt = Join-Path $OutDir 'server.crt'
$srvExt = Join-Path $OutDir 'server.ext'

if ($Force -or -not (Test-Path $caPem)) {
    & $OpenSsl genrsa -out $caKey 2048 2>$null
    & $OpenSsl req -x509 -new -nodes -key $caKey -sha256 -days 3650 -subj '/CN=HomeControl Demo CA' -out $caPem
    Remove-Item $srvKey, $srvCrt -ErrorAction SilentlyContinue
}

if ($Force -or -not (Test-Path $srvKey)) {
    & $OpenSsl genrsa -out $srvKey 2048 2>$null
}

@"
basicConstraints=CA:FALSE
keyUsage=digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=$San
"@ | Out-File -FilePath $srvExt -Encoding ascii

$cn = ($San -split ',')[0] -replace '^(IP|DNS):', ''
& $OpenSsl req -new -key $srvKey -subj "/CN=$cn" -out $srvCsr 2>$null
& $OpenSsl x509 -req -in $srvCsr -CA $caPem -CAkey $caKey -CAcreateserial -out $srvCrt -days 825 -sha256 -extfile $srvExt 2>$null

$rawDir = Join-Path 'mobile' 'entry\src\main\resources\rawfile'
New-Item -ItemType Directory -Force -Path $rawDir | Out-Null
Copy-Item $caPem (Join-Path $rawDir 'ca.pem') -Force

Write-Host "CA        : $caPem"
Write-Host "Server crt: $srvCrt"
Write-Host "Server key: $srvKey"
Write-Host "已复制 CA 到: $rawDir\ca.pem（需重新构建 HAP 才会生效）"
