[CmdletBinding()]
param(
    [string]$SiteName = "UpAnh",
    [string]$PoolName = "UpAnhPool",
    [int]$Port = 8095,
    [string]$PublishPath = "D:\upanh\publish",
    [string]$VaultPath = "E:\UpAnhVault",
    [int]$IdleTimeoutMinutes = 20
)

$ErrorActionPreference = "Stop"

# Ensure Administrator privileges
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Error "Vui lòng chạy PowerShell bằng quyền Administrator (Run as Administrator) để cấu hình IIS và Firewall."
    exit 1
}

if (-not (Test-Path (Join-Path $PublishPath "UpAnh.Server.dll"))) {
    Write-Error "Không tìm thấy UpAnh.Server.dll trong '$PublishPath'. Hãy chạy 'dotnet publish' trước."
    exit 1
}

Import-Module WebAdministration -ErrorAction Stop

Write-Host "1. Khởi tạo thư mục ổ cứng lưu trữ (Vault): $VaultPath" -ForegroundColor Cyan
$subDirs = @("originals", "thumbs", "staging", "db")
New-Item -ItemType Directory -Path $VaultPath -Force | Out-Null
foreach ($sub in $subDirs) {
    New-Item -ItemType Directory -Path (Join-Path $VaultPath $sub) -Force | Out-Null
}
$markerPath = Join-Path $VaultPath ".upanh-vault"
if (-not (Test-Path $markerPath)) {
    "upanh-vault-created=$(Get-Date -Format o)" | Set-Content -Path $markerPath -Encoding UTF8
}

Write-Host "2. Cập nhật appsettings.json trong $PublishPath" -ForegroundColor Cyan
$appSettingsPath = Join-Path $PublishPath "appsettings.json"
$config = Get-Content -Path $appSettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
$config.UpAnh.VaultPath = $VaultPath
$config.UpAnh.AutoCreateVaultMarker = $false
$config | ConvertTo-Json -Depth 10 | Set-Content -Path $appSettingsPath -Encoding UTF8

Write-Host "3. Tạo / cập nhật IIS Application Pool: $PoolName" -ForegroundColor Cyan
$poolPath = "IIS:\AppPools\$PoolName"
if (-not (Test-Path $poolPath)) {
    New-WebAppPool -Name $PoolName | Out-Null
}
Set-ItemProperty $poolPath -Name "managedRuntimeVersion" -Value ""
Set-ItemProperty $poolPath -Name "startMode" -Value "OnDemand"
Set-ItemProperty $poolPath -Name "processModel.idleTimeout" -Value ([TimeSpan]::FromMinutes($IdleTimeoutMinutes))
Set-ItemProperty $poolPath -Name "recycling.periodicRestart.time" -Value ([TimeSpan]::Zero)

Write-Host "4. Cấp quyền NTFS cho IIS AppPool\$PoolName" -ForegroundColor Cyan
$identity = "IIS AppPool\$PoolName"
& icacls $PublishPath /grant "${identity}:(OI)(CI)RX" /T | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls thất bại trên $PublishPath" }

& icacls $VaultPath /grant "${identity}:(OI)(CI)M" /T | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls thất bại trên $VaultPath" }

Write-Host "5. Tạo / cập nhật IIS Website: $SiteName (Port $Port)" -ForegroundColor Cyan
$sitePath = "IIS:\Sites\$SiteName"
if (Test-Path $sitePath) {
    Remove-WebSite -Name $SiteName
}
New-WebSite -Name $SiteName -Port $Port -PhysicalPath $PublishPath -ApplicationPool $PoolName -Force | Out-Null

Write-Host "6. Mở Windows Firewall cho TCP Port $Port" -ForegroundColor Cyan
$fwRuleName = "UpAnh IIS Port $Port"
Get-NetFirewallRule -DisplayName $fwRuleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName $fwRuleName -Direction Inbound -Protocol TCP -LocalPort $Port -Action Allow -Profile Private,Domain,Public | Out-Null

Write-Host "7. Khởi động AppPool & Website..." -ForegroundColor Cyan
Start-WebAppPool -Name $PoolName
Start-WebSite -Name $SiteName
Start-Sleep -Seconds 2

try {
    $health = Invoke-RestMethod -Uri "http://localhost:$Port/api/health" -Method Get -TimeoutSec 10
    Write-Host "Triển khai thành công! Health check:" -ForegroundColor Green
    $health | ConvertTo-Json
}
catch {
    Write-Warning "Website đã tạo nhưng chưa gọi được http://localhost:$Port/api/health: $_"
}
