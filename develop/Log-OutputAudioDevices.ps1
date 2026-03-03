$ErrorActionPreference = "Stop"
$ProgramDir = "C:\SteamTVManager"
$LogPath = Join-Path $ProgramDir "SteamTVManager.log"
$RenderDevicesPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render"
if (-not (Test-Path $ProgramDir)) {
    New-Item -Path $ProgramDir -ItemType Directory | Out-Null
}
if (-not (Test-Path $LogPath)) {
    New-Item -Path $LogPath -ItemType File | Out-Null
}
function Write-Log([string]$Message) {
    $time = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    "$time $Message" | Out-File -FilePath $LogPath -Append -Encoding utf8
}
function Get-EndpointName([string]$PropertiesPath) {
    try {
        $props = Get-ItemProperty -Path $PropertiesPath
    } catch {
        return ""
    }
    $candidates = @(
        $props.'{b3f8fa53-0004-438e-9003-51a46e139bfc},6',
        $props.'{a45c254e-df1c-4efd-8020-67d146a850e0},14',
        $props.'{a45c254e-df1c-4efd-8020-67d146a850e0},2'
    )
    foreach ($name in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($name)) {
            return $name
        }
    }
    return ""
}
try {
    $deviceKeys = Get-ChildItem -Path $RenderDevicesPath -ErrorAction Stop
    $enabledDevices = @()
    foreach ($deviceKey in $deviceKeys) {
        $deviceInfo = Get-ItemProperty -Path $deviceKey.PSPath
        if ($deviceInfo.DeviceState -eq 1) {
            $enabledDevices += $deviceKey
        }
    }
    Write-Log "Enabled output audio devices enumeration started. Count=$($enabledDevices.Count)"
    foreach ($deviceKey in $enabledDevices) {
        $endpointId = $deviceKey.PSChildName
        $name = Get-EndpointName -PropertiesPath (Join-Path $deviceKey.PSPath "Properties")
        if ([string]::IsNullOrWhiteSpace($name)) {
            $name = "(unknown)"
        }
        $line = "OutputAudioDevice Id=$endpointId Name=$name Active"
        Write-Output $line
        Write-Log $line
    }
    Write-Log "Enabled output audio devices enumeration finished."
} catch {
    Write-Log "Failed to enumerate output audio devices: $_"
    throw
}