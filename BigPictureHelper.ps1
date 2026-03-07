# BigPictureHelper.ps1
# 
# - Hotkey/manual switch -> TV mode -> launch Steam Big Picture
# - Event-driven Big Picture detection -> revert to PC
# - GUI to pick audio endpoint and display
# - Native audio switching (MMDevice + PolicyConfig)
# - Optional MultiMonitorTool support for primary display
# - Tray icon; "Close Tray and Stop Manager" stops everything (terminates process)
# - Auto-registers in Startup Apps at first run
param([switch]$Detached)
if (-not $Detached) {
    $entryPath = if ($PSCommandPath) { $PSCommandPath } elseif ($MyInvocation.MyCommand.Path) { $MyInvocation.MyCommand.Path } else { [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName }
    if ($entryPath) {
        $entryExt = [System.IO.Path]::GetExtension($entryPath).ToLowerInvariant()
        if ($entryExt -eq ".exe") {
            Start-Process -FilePath $entryPath -ArgumentList "-Detached" -WindowStyle Hidden
        } else {
            Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$entryPath`" -Detached" -WindowStyle Hidden
        }
        exit 0
    }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ---------- CONFIG ----------
$ProgramDir = ".\"
if (-not (Test-Path $ProgramDir)) { New-Item -Path $ProgramDir -ItemType Directory | Out-Null }
$ConfigPath = Join-Path $ProgramDir "config\config.json"
$LogPath    = Join-Path $ProgramDir "config\BigPictureHelper.log"
$DisplaySwitchPath = Join-Path $env:WINDIR "System32\DisplaySwitch.exe"
$StartupFolderPath = [Environment]::GetFolderPath("Startup")
$StartupShortcutPath = Join-Path $StartupFolderPath "BigPictureHelper.lnk"
$StartupRunKeyPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$StartupRunValueName = "BigPictureHelper"
$StartupTaskName = "BigPictureHelper"
$LegacyStartupTaskName = "BigPictureHelper"
Set-Content -Path $LogPath -Value "" -Encoding utf8

# Optional: path to MultiMonitorTool if you want SetPrimary functionality
$MultiMonitorToolPath = "C:\Tools\MultiMonitorTool.exe"  # change if you use MultiMonitorTool

# Defaults (created on first run)
if (-not (Test-Path $ConfigPath)) {
    $default = @{
        Profiles = @{
            PC = @{ AudioId = ""; AudioName = ""; DisplayId = ""; DisplayName = "" }
            TV = @{ AudioId = ""; AudioName = ""; DisplayId = ""; DisplayName = "" }
        }
        UseMultiMonitorTool = $false
        SetPrimaryOnTV = $false
        AutoSwitchDisplayMode = $true
        Hotkey = "Ctrl+Shift+B"
        CurrentMode = "PC"
        AutoRunBigPictureOnTV = $false
        BigPictureDelayMs = 1000
        BigPictureCloseDelayMs = 1000

        StartupEnabled = $true
    }
    $default | ConvertTo-Json -Depth 6 | Set-Content $ConfigPath
}
function Load-Config { Get-Content $ConfigPath -Raw | ConvertFrom-Json }
function Save-Config($cfg) { $cfg | ConvertTo-Json -Depth 6 | Set-Content $ConfigPath }
function Convert-KeyTokenToVirtualKey([string]$token) {
    if ([string]::IsNullOrWhiteSpace($token)) { return $null }
    $u = $token.Trim().ToUpperInvariant()
    if ($u.Length -eq 1) {
        $ch = [int][char]$u
        if (($ch -ge 65 -and $ch -le 90) -or ($ch -ge 48 -and $ch -le 57)) { return $ch }
    }
    if ($u -match '^F([1-9]|1[0-2])$') { return (111 + [int]$Matches[1]) }
    return $null
}
function Parse-HotkeySpec([string]$spec) {
    if ([string]::IsNullOrWhiteSpace($spec)) { return $null }
    $tokens = $spec.Split("+") | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }
    if ($tokens.Count -lt 2) { return $null }
    $requiresCtrl = $false
    $requiresShift = $false
    $requiresAlt = $false
    $keyCode = $null
    $keyToken = ""
    foreach ($token in $tokens) {
        switch -Regex ($token.ToUpperInvariant()) {
            "^(CTRL|CONTROL)$" { $requiresCtrl = $true; continue }
            "^SHIFT$" { $requiresShift = $true; continue }
            "^ALT$" { $requiresAlt = $true; continue }
            default {
                if ($keyCode) { return $null }
                $keyCode = Convert-KeyTokenToVirtualKey $token
                if (-not $keyCode) { return $null }
                $keyToken = $token.ToUpperInvariant()
            }
        }
    }
    if (-not $keyCode) { return $null }
    $parts = @()
    if ($requiresCtrl) { $parts += "Ctrl" }
    if ($requiresShift) { $parts += "Shift" }
    if ($requiresAlt) { $parts += "Alt" }
    $parts += $keyToken
    return [PSCustomObject]@{
        Ctrl = $requiresCtrl
        Shift = $requiresShift
        Alt = $requiresAlt
        KeyCode = $keyCode
        Display = ($parts -join "+")
    }
}
function Set-ConfiguredHotkey([string]$spec) {
    $parsed = Parse-HotkeySpec $spec
    if (-not $parsed) { return $false }
    $global:HotkeyRequiresCtrl = $parsed.Ctrl
    $global:HotkeyRequiresShift = $parsed.Shift
    $global:HotkeyRequiresAlt = $parsed.Alt
    $global:HotkeyVirtualKey = $parsed.KeyCode
    $global:HotkeyDisplay = $parsed.Display
    return $true
}

function Log($msg) {
    $time = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    "$time $msg" | Out-File -FilePath $LogPath -Append -Encoding utf8
}
function Show-QuietTrayTip([string]$text) {
    if (-not $script:notify) { return }
    # Windows controls balloon duration, so suppress title/icon to reduce noise.
    [void]$script:notify.ShowBalloonTip(1, "", $text, [System.Windows.Forms.ToolTipIcon]::None)
}
function Ensure-StartupShortcut([string]$scriptPath) {
    try {
        $resolvedPath = if ($scriptPath) { $scriptPath } elseif ($PSCommandPath) { $PSCommandPath } elseif ($MyInvocation.MyCommand.Path) { $MyInvocation.MyCommand.Path } else { [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName }
        if (-not $resolvedPath) {
            throw "Unable to resolve startup entry path"
        }
        $resolvedExt = [System.IO.Path]::GetExtension($resolvedPath).ToLowerInvariant()
        $resolvedFileName = [System.IO.Path]::GetFileName($resolvedPath).ToLowerInvariant()
        $isPowerShellExe = $resolvedFileName -in @("powershell.exe", "pwsh.exe", "powershell_ise.exe")
        $isCompiledExe = ($resolvedExt -eq ".exe" -and -not $isPowerShellExe)
        $scriptDir = if ($isCompiledExe) { [System.IO.Path]::GetDirectoryName($resolvedPath) } else { Split-Path -Path $resolvedPath -Parent }
        $vbsLauncherPath = Join-Path $scriptDir "config\RunBigPictureHelper.vbs"
        Get-ChildItem -Path $StartupFolderPath -Filter "BigPictureHelper*.lnk" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($StartupShortcutPath)
        if ($isCompiledExe) {
            $shortcut.TargetPath = $resolvedPath
            $shortcut.Arguments = "-Detached"
            $shortcut.WorkingDirectory = $scriptDir
            $shortcut.IconLocation = "$resolvedPath,0"
        } elseif (Test-Path $vbsLauncherPath) {
            $shortcut.TargetPath = Join-Path $env:WINDIR "System32\wscript.exe"
            $shortcut.Arguments = "`"$vbsLauncherPath`""
            $shortcut.WorkingDirectory = $scriptDir
            $shortcut.IconLocation = "wscript.exe,0"
        } else {
            # Keep a fallback if VBS launcher is missing.
            $shortcut.TargetPath = "powershell.exe"
            $shortcut.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$resolvedPath`" -Detached"
            $shortcut.WorkingDirectory = $scriptDir
            $shortcut.IconLocation = "powershell.exe,0"
        }
        $shortcut.Description = "BigPictureHelper"
        $shortcut.Save()
        Remove-ItemProperty -Path $StartupRunKeyPath -Name $StartupRunValueName -ErrorAction SilentlyContinue
        Log "Startup shortcut created: $StartupShortcutPath"
    } catch {
        Log "Failed to create startup shortcut: $_"
    }
}
function Remove-StartupShortcut {
    try {
        Remove-ItemProperty -Path $StartupRunKeyPath -Name $StartupRunValueName -ErrorAction SilentlyContinue
        if (Test-Path $StartupShortcutPath) {
            Remove-Item -Path $StartupShortcutPath -Force
            Log "Startup shortcut removed: $StartupShortcutPath (legacy)"
        } else {
            Log "Startup startup artifacts already absent"
        }
    } catch {
        Log "Failed to remove startup artifacts: $_"
    }
}
function Apply-StartupEnabledSetting($cfg, [string]$scriptPath) {
    if ($cfg.StartupEnabled -eq $true) {
        Ensure-StartupShortcut -scriptPath $scriptPath
    } else {
        Remove-StartupShortcut
    }
}
function Remove-LegacyStartupTasks {
    cmd /c "schtasks /delete /tn `"$StartupTaskName`" /f >nul 2>&1"
    cmd /c "schtasks /delete /tn `"$LegacyStartupTaskName`" /f >nul 2>&1"
}
$global:SingleInstanceMutex = $null
$createdNew = $false
try {
    $global:SingleInstanceMutex = New-Object System.Threading.Mutex($true, "Global\BigPictureHelper.Singleton", [ref]$createdNew)
    if (-not $createdNew) {
        Log "Another BigPictureHelper instance is already running. Exiting duplicate."
        exit 0
    }
} catch {
    Log "Single-instance mutex init failed: $_"
}

$Config = Load-Config
if (-not (Set-ConfiguredHotkey $Config.Hotkey)) {
    [void](Set-ConfiguredHotkey "Ctrl+Shift+B")
    if ($Config.PSObject.Properties["Hotkey"]) {
        $Config.Hotkey = $global:HotkeyDisplay
    } else {
        $Config | Add-Member -NotePropertyName "Hotkey" -NotePropertyValue $global:HotkeyDisplay
    }
    Save-Config $Config
}
if ($Config.CurrentMode -in @("PC","TV")) {
    $global:CurrentMode = [string]$Config.CurrentMode
} else {
    $global:CurrentMode = "PC"
    if ($Config.PSObject.Properties["CurrentMode"]) {
        $Config.CurrentMode = $global:CurrentMode
    } else {
        $Config | Add-Member -NotePropertyName "CurrentMode" -NotePropertyValue $global:CurrentMode
    }
    Save-Config $Config
}
if (-not $Config.PSObject.Properties["AutoRunBigPictureOnTV"]) {
    $Config | Add-Member -NotePropertyName "AutoRunBigPictureOnTV" -NotePropertyValue $false
    Save-Config $Config
}
if (-not $Config.PSObject.Properties["BigPictureDelayMs"]) {
    $Config | Add-Member -NotePropertyName "BigPictureDelayMs" -NotePropertyValue 1000
    Save-Config $Config
}
if (-not $Config.PSObject.Properties["BigPictureCloseDelayMs"]) {
    $Config | Add-Member -NotePropertyName "BigPictureCloseDelayMs" -NotePropertyValue 1000
    Save-Config $Config
}
if (-not $Config.PSObject.Properties["AutoSwitchDisplayMode"]) {
    $Config | Add-Member -NotePropertyName "AutoSwitchDisplayMode" -NotePropertyValue $true
    Save-Config $Config
}
if (-not $Config.PSObject.Properties["StartupEnabled"]) {
    $Config | Add-Member -NotePropertyName "StartupEnabled" -NotePropertyValue $true
    Save-Config $Config
}
$global:Stopping = $false
$global:AwaitingBigPictureExit = $false
$global:BigPictureSeen = $false
$global:BigPictureLaunchStartedAt = [DateTime]::MinValue
$global:LastBigPictureDetected = $null
$BigPictureLaunchGraceSeconds = 5
$RenderDevicesPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render"

# ---------- Native audio enumeration + set default ----------
$coreAudioCode = @"
using System;
using System.Runtime.InteropServices;
using System.Collections.Generic;

// [PreserveSig] is required on every method so the raw HRESULT is returned as int.
// Without it the CLR intercepts the HRESULT and the declared int return is always 0 on success.

[Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator {
    [PreserveSig] int EnumAudioEndpoints(int dataFlow, int dwStateMask, out IntPtr ppDevices);
    [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IntPtr ppEndpoint);
    [PreserveSig] int GetDevice(string pwstrId, out IntPtr ppDevice);
    [PreserveSig] int RegisterEndpointNotificationCallback(IntPtr pClient);
    [PreserveSig] int UnregisterEndpointNotificationCallback(IntPtr pClient);
}

[Guid("0BD7A1BE-7A1A-44DB-8397-C0A9A8A5C8F1"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceCollection {
    [PreserveSig] int GetCount(out uint pcDevices);
    [PreserveSig] int Item(uint nDevice, out IntPtr ppDevice);
}

[Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice {
    [PreserveSig] int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, out IntPtr ppInterface);
    [PreserveSig] int OpenPropertyStore(int stgmAccess, out IntPtr ppProperties);
    [PreserveSig] int GetId(out IntPtr ppstrId);
    [PreserveSig] int GetState(out int pdwState);
}

[Guid("00000122-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPropertyStore {
    [PreserveSig] int GetCount(out uint cProps);
    [PreserveSig] int GetAt(uint iProp, out PROPERTYKEY pkey);
    [PreserveSig] int GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);
    [PreserveSig] int SetValue(ref PROPERTYKEY key, ref PROPVARIANT pv);
    [PreserveSig] int Commit();
}

[StructLayout(LayoutKind.Sequential)]
struct PROPERTYKEY { public Guid fmtid; public uint pid; }

// Explicit layout: union pointer always at offset 8 (correct on both 32-bit and 64-bit)
[StructLayout(LayoutKind.Explicit, Size=16)]
struct PROPVARIANT {
    [FieldOffset(0)] public ushort vt;
    [FieldOffset(8)] public IntPtr p;
}

// IPolicyConfig full vtable - SetDefaultEndpoint is method 10 (0-based) after IUnknown
[Guid("F8679F50-850A-41CF-9C72-430F290290C8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPolicyConfig {
    [PreserveSig] int GetMixFormat(string s, IntPtr p);
    [PreserveSig] int GetDeviceFormat(string s, int b, IntPtr p);
    [PreserveSig] int ResetDeviceFormat(string s);
    [PreserveSig] int SetDeviceFormat(string s, IntPtr p1, IntPtr p2);
    [PreserveSig] int GetProcessingPeriod(string s, int b, IntPtr p1, IntPtr p2);
    [PreserveSig] int SetProcessingPeriod(string s, IntPtr p);
    [PreserveSig] int GetShareMode(string s, IntPtr p);
    [PreserveSig] int SetShareMode(string s, IntPtr p);
    [PreserveSig] int GetPropertyValue(string s, bool b, IntPtr k, IntPtr v);
    [PreserveSig] int SetPropertyValue(string s, bool b, IntPtr k, IntPtr v);
    [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string deviceId, int role);
    [PreserveSig] int SetEndpointVisibility(string s, int b);
}

public static class CoreAudioHelpers {
    static readonly Guid CLSID_MMDeviceEnumerator = new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E");
    static readonly Guid CLSID_PolicyConfigClient  = new Guid("870AF99C-171D-4F9E-AF0D-E63DF40C2BC9");

    // No try/catch here — let exceptions propagate to PowerShell for logging
    public static List<Tuple<string,string>> EnumerateAudioEndpoints() {
        var list = new List<Tuple<string,string>>();
        // Activator.CreateInstance(Type.GetTypeFromCLSID) is the most reliable COM activation
        var enumerator = (IMMDeviceEnumerator)Activator.CreateInstance(
            Type.GetTypeFromCLSID(CLSID_MMDeviceEnumerator));
        IntPtr pDevices;
        // dataFlow=0 (eRender/output), dwStateMask=1 (DEVICE_STATE_ACTIVE)
        int hr = enumerator.EnumAudioEndpoints(0, 1, out pDevices);
        if (hr != 0 || pDevices == IntPtr.Zero) return list;
        var devColl = (IMMDeviceCollection)Marshal.GetObjectForIUnknown(pDevices);
        Marshal.Release(pDevices);
        uint count = 0;
        devColl.GetCount(out count);
        PROPERTYKEY key = new PROPERTYKEY();
        key.fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0");
        key.pid = 14; // PKEY_Device_FriendlyName
        for (uint i = 0; i < count; i++) {
            IntPtr pDevice;
            devColl.Item(i, out pDevice);
            if (pDevice == IntPtr.Zero) continue;
            var device = (IMMDevice)Marshal.GetObjectForIUnknown(pDevice);
            Marshal.Release(pDevice);
            IntPtr pidPtr;
            device.GetId(out pidPtr);
            string id = Marshal.PtrToStringUni(pidPtr);
            Marshal.FreeCoTaskMem(pidPtr);
            IntPtr pProps;
            device.OpenPropertyStore(0, out pProps);
            string name = "";
            if (pProps != IntPtr.Zero) {
                var propStore = (IPropertyStore)Marshal.GetObjectForIUnknown(pProps);
                Marshal.Release(pProps);
                PROPVARIANT pv;
                propStore.GetValue(ref key, out pv);
                if (pv.vt == 31 && pv.p != IntPtr.Zero)
                    name = Marshal.PtrToStringUni(pv.p);
            }
            if (id != null) list.Add(Tuple.Create(id, name ?? ""));
        }
        return list;
    }

    // No try/catch — propagate to PowerShell for retry/logging
    public static int SetDefaultEndpoint(string deviceId, int role) {
        var policy = (IPolicyConfig)Activator.CreateInstance(
            Type.GetTypeFromCLSID(CLSID_PolicyConfigClient));
        return policy.SetDefaultEndpoint(deviceId, role);
    }
}
"@

try {
    Add-Type -TypeDefinition $coreAudioCode -Language CSharp -ErrorAction Stop
} catch {
    Log "Failed to compile CoreAudioHelpers: $_"
}

function Get-EndpointNameFromRegistry([string]$propertiesPath) {
    try {
        $props = Get-ItemProperty -Path $propertiesPath
    } catch {
        return ""
    }
    $candidates = @(
        $props.'{b3f8fa53-0004-438e-9003-51a46e139bfc},6',
        $props.'{a45c254e-df1c-4efd-8020-67d146a850e0},14',
        $props.'{a45c254e-df1c-4efd-8020-67d146a850e0},2'
    )
    foreach ($candidate in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($candidate)) {
            return $candidate
        }
    }
    return ""
}
function Get-AudioEndpoints {
    try {
        $deviceKeys = Get-ChildItem -Path $RenderDevicesPath -ErrorAction Stop
        $out = @()
        foreach ($deviceKey in $deviceKeys) {
            $deviceInfo = Get-ItemProperty -Path $deviceKey.PSPath
            if ($deviceInfo.DeviceState -ne 1) { continue } # only enabled outputs
            $name = Get-EndpointNameFromRegistry -propertiesPath (Join-Path $deviceKey.PSPath "Properties")
            if ([string]::IsNullOrWhiteSpace($name)) { $name = "(unknown)" }
            $endpointId = "{0.0.0.00000000}.$($deviceKey.PSChildName)"
            $out += [PSCustomObject]@{Id=$endpointId; Name=$name}
        }
        return $out | Sort-Object Name
    } catch {
        Log "Get-AudioEndpoints error: $_"
        return @()
    }
}

function Set-DefaultAudioById($id) {
    if (-not $id) { return $false }
    # Retry up to 3 times with small delay as required by spec
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $hr = [CoreAudioHelpers]::SetDefaultEndpoint($id, 0)
            if ($hr -eq 0) {
                Log "Set default audio id=$id"
                return $true
            }
            Log "SetDefaultEndpoint attempt $attempt returned hr=0x$($hr.ToString('X8'))"
        } catch {
            Log "Set-DefaultAudioById attempt $attempt error: $_"
        }
        if ($attempt -lt 3) { Start-Sleep -Milliseconds 300 }
    }
    Log "Failed to set default audio after 3 attempts: $id"
    return $false
}

# ---------- Display enumeration ----------
$displayCode = @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class Disp {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    public static extern bool EnumDisplayDevices(string lpDevice, uint iDevNum, ref DISPLAY_DEVICE lpDisplayDevice, uint dwFlags);

    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    public struct DISPLAY_DEVICE {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)]
        public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)]
        public string DeviceString;
        public uint StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)]
        public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)]
        public string DeviceKey;
    }
    public static System.Collections.Generic.List<System.Tuple<string,string>> ListDisplays() {
        var outList = new System.Collections.Generic.List<System.Tuple<string,string>>();
        DISPLAY_DEVICE dd = new DISPLAY_DEVICE();
        dd.cb = Marshal.SizeOf(dd);
        uint i=0;
        while (EnumDisplayDevices(null, i, ref dd, 0)) {
            string name = dd.DeviceString;
            string id = dd.DeviceName;
            outList.Add(new System.Tuple<string,string>(id, name));
            i++;
            dd = new DISPLAY_DEVICE(); dd.cb = Marshal.SizeOf(dd);
        }
        return outList;
    }
}
"@

Add-Type -TypeDefinition $displayCode -Language CSharp

function Get-DisplaysList {
    $list = [Disp]::ListDisplays()
    $out = @()
    foreach ($t in $list) {
        $out += [PSCustomObject]@{Id=$t.Item1; Name=$t.Item2}
    }
    return $out
}
function Invoke-DisplaySwitchMode([string]$mode) {
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        try {
            $arg = "/$mode"
            & $DisplaySwitchPath $arg
            $exitCode = $LASTEXITCODE
            if ($null -eq $exitCode) { $exitCode = 0 }
            Log "DisplaySwitch $arg attempt $attempt exit=$exitCode"
            if ($exitCode -eq 0) { return $true }
        } catch {
            Log "DisplaySwitch /$mode attempt $attempt failed: $_"
        }
        if ($attempt -lt 2) { Start-Sleep -Milliseconds 600 }
    }
    return $false
}
function Resolve-ModeIcon([string]$mode) {
    $iconName = if ($mode -eq "TV") { "config\icon_tv.ico" } else { "config\icon_pc.ico" }
    $iconPath = Join-Path $ProgramDir $iconName
    if (-not (Test-Path $iconPath)) { return $null }
    try {
        return New-Object System.Drawing.Icon($iconPath)
    } catch {
        Log "Failed to load mode icon from ${iconPath}: $_"
        return $null
    }
}
function Save-CurrentMode([string]$mode) {
    $cfg = Load-Config
    if ($cfg.PSObject.Properties["CurrentMode"]) {
        $cfg.CurrentMode = $mode
    } else {
        $cfg | Add-Member -NotePropertyName "CurrentMode" -NotePropertyValue $mode
    }
    Save-Config $cfg
}
function Get-BigPictureDelayMs($cfg) {
    $raw = 1000
    if ($cfg -and $cfg.PSObject.Properties["BigPictureDelayMs"]) {
        $raw = $cfg.BigPictureDelayMs
    }
    $delay = 0
    if (-not [int]::TryParse([string]$raw, [ref]$delay)) { $delay = 1000 }
    if ($delay -lt 0) { $delay = 0 }
    if ($delay -gt 600000) { $delay = 600000 }
    return $delay
}
function Get-BigPictureCloseDelayMs($cfg) {
    $raw = 1000
    if ($cfg -and $cfg.PSObject.Properties["BigPictureCloseDelayMs"]) {
        $raw = $cfg.BigPictureCloseDelayMs
    }
    $delay = 0
    if (-not [int]::TryParse([string]$raw, [ref]$delay)) { $delay = 1000 }
    if ($delay -lt 0) { $delay = 0 }
    if ($delay -gt 600000) { $delay = 600000 }
    return $delay
}
function Schedule-BigPictureLaunch([int]$delayMs) {
    if ($script:bigPictureLaunchTimer) {
        $script:bigPictureLaunchTimer.Stop()
        $script:bigPictureLaunchTimer.Dispose()
    }
    $script:bigPictureLaunchTimer = New-Object System.Windows.Forms.Timer
    $script:bigPictureLaunchTimer.Interval = [Math]::Max(1, $delayMs)
    $script:bigPictureLaunchTimer.Add_Tick({
        try {
            $script:bigPictureLaunchTimer.Stop()
            Start-BigPictureManaged
            Log "Auto Big Picture launch triggered after delay=$delayMs ms"
        } finally {
            $script:bigPictureLaunchTimer.Dispose()
            $script:bigPictureLaunchTimer = $null
        }
    })
    $script:bigPictureLaunchTimer.Start()
    Log "Auto Big Picture launch scheduled in $delayMs ms"
}
function Schedule-BigPictureCloseRevert([int]$delayMs) {
    if ($script:bigPictureCloseTimer) { return }
    $script:bigPictureCloseTimer = New-Object System.Windows.Forms.Timer
    $script:bigPictureCloseTimer.Interval = [Math]::Max(1, $delayMs)
    $script:bigPictureCloseTimer.Add_Tick({
        try {
            $script:bigPictureCloseTimer.Stop()
            if ($global:CurrentMode -eq "TV" -and $global:AwaitingBigPictureExit -and -not (Test-BigPictureActive)) {
                Apply-Profile "PC"
                Log "Big Picture closed (delayed revert) - reverted to PC"
            } else {
                Log "Big Picture close revert skipped (state changed before delay elapsed)"
            }
        } finally {
            $script:bigPictureCloseTimer.Dispose()
            $script:bigPictureCloseTimer = $null
        }
    })
    $script:bigPictureCloseTimer.Start()
    Log "Big Picture close revert scheduled in $delayMs ms"
}
function Cancel-BigPictureCloseRevert {
    if (-not $script:bigPictureCloseTimer) { return }
    try {
        $script:bigPictureCloseTimer.Stop()
        $script:bigPictureCloseTimer.Dispose()
    } finally {
        $script:bigPictureCloseTimer = $null
    }
    Log "Big Picture close revert canceled"
}
function Update-TrayModeVisual {
    if ($script:itemStatus) {
        $script:itemStatus.Text = "Status: $($global:CurrentMode) mode"
    }
    if (-not $script:notify) { return }
    $modeIcon = Resolve-ModeIcon $global:CurrentMode
    if ($modeIcon) {
        $script:notify.Icon = $modeIcon
    } else {
        $script:notify.Icon = [System.Drawing.SystemIcons]::Application
    }
}

# ---------- Apply profile ----------
function Apply-Profile($profileName, [switch]$Force) {
    Log "Apply-Profile $profileName"
    $cfg = Load-Config
    $profile = $cfg.Profiles.$profileName
    if (-not $Force -and $global:CurrentMode -eq $profileName) {
        Log "Already in profile $profileName - skipping"
        Save-CurrentMode $global:CurrentMode
        Update-TrayModeVisual
        return $true
    }

    $displayOk = $true
    $autoSwitchDisplayMode = ($cfg.AutoSwitchDisplayMode -ne $false)
    # Use profile name to decide display mode — there is no "Display" field in config
    if ($autoSwitchDisplayMode) {
        if ($profileName -eq "TV") {
            $displayOk = Invoke-DisplaySwitchMode "extend"
            Start-Sleep -Milliseconds 500
            if ($cfg.SetPrimaryOnTV -eq $true -and $cfg.UseMultiMonitorTool -eq $true -and (Test-Path $MultiMonitorToolPath)) {
                try {
                    if ($profile.DisplayId -and $profile.DisplayId -ne "") {
                        Start-Process -FilePath $MultiMonitorToolPath -ArgumentList "/SetPrimary `"$($profile.DisplayId)`"" -WindowStyle Hidden -Wait
                        Log "MultiMonitorTool SetPrimary: $($profile.DisplayId)"
                    }
                } catch { Log "MultiMonitorTool primary set failed: $_" }
            }
        } else {
            $displayOk = Invoke-DisplaySwitchMode "internal"
        }
    } else {
        Log "Display auto-switch disabled in config, skipping display mode change"
    }
    if (-not $displayOk) { Log "Warning: display switch failed for profile $profileName" }

    if ($profile.AudioId -and $profile.AudioId -ne "") {
        $ok = Set-DefaultAudioById $profile.AudioId
        if (-not $ok) { Log "Warning: audio set failed for profile $profileName (id $($profile.AudioId))" }
    }

    $global:CurrentMode = $profileName
    Save-CurrentMode $global:CurrentMode
    Update-TrayModeVisual
    if ($profileName -eq "TV" -and $cfg.AutoRunBigPictureOnTV -eq $true) {
        $delayMs = Get-BigPictureDelayMs $cfg
        Schedule-BigPictureLaunch $delayMs
    }
    if ($profileName -eq "PC") {
        $global:AwaitingBigPictureExit = $false
    }
    Log "Applied profile $profileName"
    return $displayOk
}
function Get-AudioListWithSelection($baseList, [string]$selectedId, [string]$selectedName) {
    $result = @()
    foreach ($a in $baseList) {
        $result += [PSCustomObject]@{
            Id = $a.Id
            Name = $a.Name
            DisplayName = $a.Name
        }
    }
    if ($selectedId -and -not ($result | Where-Object { $_.Id -eq $selectedId })) {
        $fallbackName = if (-not [string]::IsNullOrWhiteSpace($selectedName)) { $selectedName } else { "Unknown audio device" }
        $result += [PSCustomObject]@{
            Id = $selectedId
            Name = $fallbackName
            DisplayName = "$fallbackName (DISCONNECTED)"
        }
    }
    return $result
}

# ---------- GUI ----------
function Show-ConfigUI {
    $cfg = Load-Config
    $form = New-Object Windows.Forms.Form
    $form.Text = "BigPictureHelper - Config"
    $form.Size = "640,590"
    $form.MinimumSize = "640,590"
    $form.StartPosition = "CenterScreen"
    $form.BackColor = [System.Drawing.Color]::FromArgb(248,250,252)
    $form.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $form.MaximizeBox = $true
    $form.MinimizeBox = $true
    $configIconPath = Join-Path $ProgramDir "config\config.ico"
    if (Test-Path $configIconPath) {
        try { $form.Icon = New-Object System.Drawing.Icon($configIconPath) } catch { Log "Failed to load config icon: $_" }
    }
    
    $sectionFont = New-Object System.Drawing.Font("Segoe UI Semibold", 9)

    $lblAudioSection = New-Object Windows.Forms.Label
    $lblAudioSection.Text = "Audio"
    $lblAudioSection.Font = $sectionFont
    $lblAudioSection.Location = "10,15"
    $lblAudioSection.Size = "120,22"
    $form.Controls.Add($lblAudioSection)
    $lblPC = New-Object Windows.Forms.Label; $lblPC.Text = "PC audio device:"; $lblPC.Location = "10,45"; $form.Controls.Add($lblPC)
    $pcCombo = New-Object Windows.Forms.ComboBox; $pcCombo.Location = "150,42"; $pcCombo.Size = "460,24"; $pcCombo.DropDownStyle = "DropDownList"; $pcCombo.Anchor = "Top,Left,Right"
    $availableAudioList = @(Get-AudioEndpoints)
    $pcAudioList = @(Get-AudioListWithSelection $availableAudioList $cfg.Profiles.PC.AudioId $cfg.Profiles.PC.AudioName)
    foreach ($a in $pcAudioList) { $pcCombo.Items.Add($a.DisplayName) | Out-Null }
    for ($i = 0; $i -lt $pcAudioList.Count; $i++) {
        if ($pcAudioList[$i].Id -eq $cfg.Profiles.PC.AudioId) { $pcCombo.SelectedIndex = $i; break }
    }
    $form.Controls.Add($pcCombo)

    $lblTV = New-Object Windows.Forms.Label; $lblTV.Text = "TV audio device:"; $lblTV.Location = "10,80"; $form.Controls.Add($lblTV)
    $tvCombo = New-Object Windows.Forms.ComboBox; $tvCombo.Location = "150,77"; $tvCombo.Size = "460,24"; $tvCombo.DropDownStyle = "DropDownList"; $tvCombo.Anchor = "Top,Left,Right"
    $tvAudioList = @(Get-AudioListWithSelection $availableAudioList $cfg.Profiles.TV.AudioId $cfg.Profiles.TV.AudioName)
    foreach ($a in $tvAudioList) { $tvCombo.Items.Add($a.DisplayName) | Out-Null }
    for ($i = 0; $i -lt $tvAudioList.Count; $i++) {
        if ($tvAudioList[$i].Id -eq $cfg.Profiles.TV.AudioId) { $tvCombo.SelectedIndex = $i; break }
    }
    $form.Controls.Add($tvCombo)

    $lblDisplaySection = New-Object Windows.Forms.Label
    $lblDisplaySection.Text = "Display"
    $lblDisplaySection.Font = $sectionFont
    $lblDisplaySection.Location = "10,125"
    $lblDisplaySection.Size = "120,22"
    $form.Controls.Add($lblDisplaySection)
    $lblDisp = New-Object Windows.Forms.Label; $lblDisp.Text = "Available displays"; $lblDisp.Location = "10,155"; $form.Controls.Add($lblDisp)
    $dispList = @(Get-DisplaysList)
    $dispBox = New-Object Windows.Forms.ListBox; $dispBox.Location = "150,155"; $dispBox.Size = "460,130"; $dispBox.Anchor = "Top,Left,Right,Bottom"
    foreach ($d in $dispList) { $dispBox.Items.Add("$($d.Id) | $($d.Name)") | Out-Null }
    for ($i = 0; $i -lt $dispList.Count; $i++) {
        if ($dispList[$i].Id -eq $cfg.Profiles.TV.DisplayId) { $dispBox.SelectedIndex = $i; break }
    }
    $form.Controls.Add($dispBox)
    $chkAutoSwitchDisplay = New-Object Windows.Forms.CheckBox
    $chkAutoSwitchDisplay.Location = "10,292"
    $chkAutoSwitchDisplay.Size = "360,22"
    $chkAutoSwitchDisplay.Text = "Auto switch display mode (TV=Extend, PC=Internal)"
    $chkAutoSwitchDisplay.Checked = [bool]$cfg.AutoSwitchDisplayMode
    $chkAutoSwitchDisplay.Anchor = "Left,Bottom"
    $form.Controls.Add($chkAutoSwitchDisplay)
    
    $lblAutomationSection = New-Object Windows.Forms.Label
    $lblAutomationSection.Text = "Automation"
    $lblAutomationSection.Font = $sectionFont
    $lblAutomationSection.Location = "10,345"
    $lblAutomationSection.Size = "120,22"
    $lblAutomationSection.Anchor = "Left,Bottom"
    $form.Controls.Add($lblAutomationSection)
    $lblHotkey = New-Object Windows.Forms.Label
    $lblHotkey.Text = "Hotkey (Default: Ctrl+Shift+B):"
    $lblHotkey.Location = "10,375"
    $lblHotkey.AutoSize = $true
    $lblHotkey.Anchor = "Left,Bottom"
    $form.Controls.Add($lblHotkey)
    $txtHotkey = New-Object Windows.Forms.TextBox
    $txtHotkey.Location = "220,373"
    $txtHotkey.Size = "390,22"
    $txtHotkey.Anchor = "Left,Right,Bottom"
    $txtHotkey.Text = if ($cfg.Hotkey) { [string]$cfg.Hotkey } else { $global:HotkeyDisplay }
    $form.Controls.Add($txtHotkey)
    
    $chkAutoBigPicture = New-Object Windows.Forms.CheckBox
    $chkAutoBigPicture.Location = "10,405"
    $chkAutoBigPicture.Size = "310,22"
    $chkAutoBigPicture.Anchor = "Left,Bottom"
    $chkAutoBigPicture.Text = "Auto run Big Picture on TV mode"
    $chkAutoBigPicture.Checked = [bool]$cfg.AutoRunBigPictureOnTV
    $form.Controls.Add($chkAutoBigPicture)
    
    $lblDelay = New-Object Windows.Forms.Label
    $lblDelay.Text = "Delay:"
    $lblDelay.Location = "10,435"
    $lblDelay.Size = "50,22"
    $lblDelay.Anchor = "Left,Bottom"
    $form.Controls.Add($lblDelay)
    $txtDelayMs = New-Object Windows.Forms.TextBox
    $txtDelayMs.Location = "65,433"
    $txtDelayMs.Size = "120,22"
    $txtDelayMs.Anchor = "Left,Bottom"
    $txtDelayMs.Text = [string](Get-BigPictureDelayMs $cfg)
    $form.Controls.Add($txtDelayMs)
    $lblDelayMs = New-Object Windows.Forms.Label
    $lblDelayMs.Text = "ms"
    $lblDelayMs.Location = "190,435"
    $lblDelayMs.Size = "30,22"
    $lblDelayMs.Anchor = "Left,Bottom"
    $form.Controls.Add($lblDelayMs)
    $lblCloseDelay = New-Object Windows.Forms.Label
    $lblCloseDelay.Text = "Revert delay:"
    $lblCloseDelay.Location = "10,465"
    $lblCloseDelay.Size = "80,22"
    $lblCloseDelay.Anchor = "Left,Bottom"
    $form.Controls.Add($lblCloseDelay)
    $txtCloseDelayMs = New-Object Windows.Forms.TextBox
    $txtCloseDelayMs.Location = "95,463"
    $txtCloseDelayMs.Size = "90,22"
    $txtCloseDelayMs.Anchor = "Left,Bottom"
    $txtCloseDelayMs.Text = [string](Get-BigPictureCloseDelayMs $cfg)
    $form.Controls.Add($txtCloseDelayMs)
    $lblCloseDelayMs = New-Object Windows.Forms.Label
    $lblCloseDelayMs.Text = "ms"
    $lblCloseDelayMs.Location = "190,465"
    $lblCloseDelayMs.Size = "30,22"
    $lblCloseDelayMs.Anchor = "Left,Bottom"
    $form.Controls.Add($lblCloseDelayMs)
    $txtDelayMs.Enabled = $chkAutoBigPicture.Checked
    $lblDelay.Enabled = $chkAutoBigPicture.Checked
    $lblDelayMs.Enabled = $chkAutoBigPicture.Checked
    $chkAutoBigPicture.Add_CheckedChanged({
        $txtDelayMs.Enabled = $chkAutoBigPicture.Checked
        $lblDelay.Enabled = $chkAutoBigPicture.Checked
        $lblDelayMs.Enabled = $chkAutoBigPicture.Checked
    })

    $chkStartupEnabled = New-Object Windows.Forms.CheckBox
        $chkStartupEnabled.Location = "10,495"
        $chkStartupEnabled.Size = "280,22"
        $chkStartupEnabled.Anchor = "Left,Bottom"
        $chkStartupEnabled.Text = "Start on Windows startup"
        $chkStartupEnabled.Checked = [bool]$cfg.StartupEnabled
        $form.Controls.Add($chkStartupEnabled)

    $btnSave = New-Object Windows.Forms.Button
    $btnSave.Text = "Save"
    $btnSave.Location = "490,500"
    $btnSave.Size = "120,34"
    $btnSave.Anchor = "Right,Bottom"
    $btnSave.FlatStyle = "Flat"
    $btnSave.BackColor = [System.Drawing.Color]::FromArgb(37,99,235)
    $btnSave.ForeColor = [System.Drawing.Color]::White
    $btnSave.Add_Click({
        $rawHotkey = $txtHotkey.Text.Trim()
        if (-not (Set-ConfiguredHotkey $rawHotkey)) {
            [System.Windows.Forms.MessageBox]::Show(
                "Invalid hotkey. Use format like Ctrl+Shift+B or Ctrl+Alt+F1.",
                "Invalid Hotkey",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        $delayMs = 0
        if (-not [int]::TryParse($txtDelayMs.Text.Trim(), [ref]$delayMs) -or $delayMs -lt 0) {
            [System.Windows.Forms.MessageBox]::Show(
                "Delay must be a non-negative integer in milliseconds.",
                "Invalid Delay",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        $closeDelayMs = 0
        if (-not [int]::TryParse($txtCloseDelayMs.Text.Trim(), [ref]$closeDelayMs) -or $closeDelayMs -lt 0) {
            [System.Windows.Forms.MessageBox]::Show(
                "Revert delay must be a non-negative integer in milliseconds.",
                "Invalid Revert Delay",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        if ($pcCombo.SelectedIndex -ge 0) {
            $sel = $pcAudioList[$pcCombo.SelectedIndex]
            $cfg.Profiles.PC.AudioId   = $sel.Id; $cfg.Profiles.PC.AudioName = $sel.Name
        }
        if ($tvCombo.SelectedIndex -ge 0) {
            $sel2 = $tvAudioList[$tvCombo.SelectedIndex]
            $cfg.Profiles.TV.AudioId   = $sel2.Id; $cfg.Profiles.TV.AudioName = $sel2.Name
        }
        if ($dispBox.SelectedIndex -ge 0) {
            $dsel = $dispList[$dispBox.SelectedIndex]
            $cfg.Profiles.TV.DisplayId   = $dsel.Id; $cfg.Profiles.TV.DisplayName = $dsel.Name
        }
        if ($cfg.PSObject.Properties["Hotkey"]) {
            $cfg.Hotkey = $global:HotkeyDisplay
        } else {
            $cfg | Add-Member -NotePropertyName "Hotkey" -NotePropertyValue $global:HotkeyDisplay
        }
        if ($cfg.PSObject.Properties["AutoRunBigPictureOnTV"]) {
            $cfg.AutoRunBigPictureOnTV = $chkAutoBigPicture.Checked
        } else {
            $cfg | Add-Member -NotePropertyName "AutoRunBigPictureOnTV" -NotePropertyValue $chkAutoBigPicture.Checked
        }
        if ($cfg.PSObject.Properties["BigPictureDelayMs"]) {
            $cfg.BigPictureDelayMs = $delayMs
        } else {
            $cfg | Add-Member -NotePropertyName "BigPictureDelayMs" -NotePropertyValue $delayMs
        }
        if ($cfg.PSObject.Properties["BigPictureCloseDelayMs"]) {
            $cfg.BigPictureCloseDelayMs = $closeDelayMs
        } else {
            $cfg | Add-Member -NotePropertyName "BigPictureCloseDelayMs" -NotePropertyValue $closeDelayMs
        }
        if ($cfg.PSObject.Properties["AutoSwitchDisplayMode"]) {
            $cfg.AutoSwitchDisplayMode = $chkAutoSwitchDisplay.Checked
        } else {
            $cfg | Add-Member -NotePropertyName "AutoSwitchDisplayMode" -NotePropertyValue $chkAutoSwitchDisplay.Checked
        }
        if ($cfg.PSObject.Properties["StartupEnabled"]) {
            $cfg.StartupEnabled = $chkStartupEnabled.Checked
        } else {
            $cfg | Add-Member -NotePropertyName "StartupEnabled" -NotePropertyValue $chkStartupEnabled.Checked
        }
        Save-Config $cfg
        Apply-StartupEnabledSetting -cfg $cfg -scriptPath $PSCommandPath
        [System.Windows.Forms.MessageBox]::Show("Saved configuration.","Saved",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        $form.Close()
    })
    $form.Controls.Add($btnSave)
    $form.AcceptButton = $btnSave

    $form.ShowDialog()
}

# ---------- Tray icon & menu (closing tray stops manager) ----------
$script:notify = New-Object System.Windows.Forms.NotifyIcon
$notify = $script:notify
$notify.Icon = [System.Drawing.SystemIcons]::Application
$notify.Visible = $true
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$script:itemStatus = $menu.Items.Add("Status: $($global:CurrentMode) mode")
$itemStatus = $script:itemStatus
$itemStatus.Enabled = $false
$menu.Items.Add("-") | Out-Null

$itemTV = $menu.Items.Add("Switch to TV")
$itemTV.Add_Click({
    $ok = Apply-Profile "TV" -Force
    $text = if ($ok) { "Switched to TV profile" } else { "TV profile applied with display issue (see log)" }
#     Show-QuietTrayTip $text
})

$itemPC = $menu.Items.Add("Switch to PC")
$itemPC.Add_Click({
    $ok = Apply-Profile "PC" -Force
    $text = if ($ok) { "Switched to PC profile" } else { "PC profile applied with display issue (see log)" }
#     Show-QuietTrayTip $text
})
$menu.Items.Add("-") | Out-Null

$itemConfig = $menu.Items.Add("Open Config")
$itemConfig.Add_Click({ Show-ConfigUI })
$toolsMenuItem = New-Object System.Windows.Forms.ToolStripMenuItem("Tools")
$menu.Items.Add($toolsMenuItem) | Out-Null
 
$itemRestart = New-Object System.Windows.Forms.ToolStripMenuItem("Restart Manager")
$itemRestart.Add_Click({
    Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`" -Detached" -WindowStyle Hidden
    $global:Stopping = $true ; $notify.Visible = $false
})
$toolsMenuItem.DropDownItems.Add($itemRestart) | Out-Null
 
$itemStop = New-Object System.Windows.Forms.ToolStripMenuItem("Stop Service (terminate manager)")
$itemStop.Add_Click({ $global:Stopping = $true ; $notify.Visible = $false ; Log "Stop Service selected - stopping manager" })
$toolsMenuItem.DropDownItems.Add($itemStop) | Out-Null
 
$menu.Items.Add("-") | Out-Null
 
# USER WANTED: closing tray must stop everything -> this menu item will stop and exit process
$itemHide = $menu.Items.Add("Exit")
$itemHide.Add_Click({
    $global:Stopping = $true
    $notify.Visible = $false
    Log "Tray closed by user - stopping manager"
})

# $itemExit = $menu.Items.Add("Uninstall (stop + remove startup + files)")
# $itemExit.Add_Click({
#     # stop manager now, then remove scheduled task and files if possible
#     $global:Stopping = $true
#     $notify.Visible = $false
#     try {
#         Remove-LegacyStartupTasks
#         if (Test-Path $StartupShortcutPath) { Remove-Item -Path $StartupShortcutPath -Force }
#         Log "Startup entries removed by user request"
#     } catch { Log "Failed to remove startup entry: $_" }
# })

$notify.ContextMenuStrip = $menu
$notify.Text = "BigPictureHelper"
Update-TrayModeVisual

# ---------- Big Picture launcher ----------
function Start-BigPictureManaged {
    $global:AwaitingBigPictureExit = $true
    $global:BigPictureSeen = $false
    $global:BigPictureLaunchStartedAt = [DateTime]::Now
    Start-Process "steam://open/bigpicture"
}
function Test-BigPictureActive {
    try {
        $windowProcesses = Get-Process steam,steamwebhelper -ErrorAction SilentlyContinue
        if ($windowProcesses | Where-Object { $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -match "Big Picture|Gamepad" }) {
            return $true
        }
#         $cmd = Get-CimInstance Win32_Process -Filter "Name='steam.exe' OR Name='steamwebhelper.exe'" -ErrorAction SilentlyContinue
#         return [bool]($cmd | Where-Object { $_.CommandLine -match '(?i)-gamepadui|-tenfoot|bigpicture' })
#         return [bool]($cmd | Where-Object { $_.CommandLine -match '(?i)(^|\s)--?gamepadui(\s|$)|(^|\s)-tenfoot(\s|$)' })
        return $false
    } catch {
        return $false
    }
}
function Handle-BigPictureClosed([string]$source) {
    $hasBP = Test-BigPictureActive
    if ($global:LastBigPictureDetected -ne $hasBP) {
        Log "Big Picture detection changed: active=$hasBP source=$source"
        $global:LastBigPictureDetected = $hasBP
    }
    if (-not $global:AwaitingBigPictureExit) {
        if ($global:CurrentMode -eq "TV" -and $hasBP) {
            # Track externally launched Big Picture (when auto-run is disabled).
            $global:AwaitingBigPictureExit = $true
            $global:BigPictureSeen = $true
            $global:BigPictureLaunchStartedAt = [DateTime]::Now
            Log "Started tracking external Big Picture session"
        }
        return
    }
    if ($hasBP) {
        $global:BigPictureSeen = $true
        Cancel-BigPictureCloseRevert
        return
    }
    if (-not $global:BigPictureSeen) {
        $startupAge = ([DateTime]::Now - $global:BigPictureLaunchStartedAt).TotalSeconds
        if ($startupAge -lt $BigPictureLaunchGraceSeconds) { return }
    }
    if ($global:CurrentMode -eq "TV") {
        $cfg = Load-Config
        $delayMs = Get-BigPictureCloseDelayMs $cfg
        Schedule-BigPictureCloseRevert $delayMs
        Log "Big Picture closed ($source) - queued revert to PC"
    } else {
        $global:AwaitingBigPictureExit = $false
    }
}

# ---------- Event-driven Big Picture detection (WinEvent hook) ----------
$winEventCode = @"
using System;
using System.Runtime.InteropServices;
public static class WinEvents {
    public delegate void WinEventDelegate(IntPtr hWinEventHook, uint eventType, IntPtr hwnd, int idObject, int idChild, uint dwEventThread, uint dwmsEventTime);
    [DllImport("user32.dll")] public static extern IntPtr SetWinEventHook(uint eventMin, uint eventMax, IntPtr hmodWinEventProc, WinEventDelegate lpfnWinEventProc, uint idProcess, uint idThread, uint dwFlags);
    [DllImport("user32.dll")] public static extern bool UnhookWinEvent(IntPtr hWinEventHook);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint lpdwProcessId);
    public const uint EVENT_OBJECT_SHOW = 0x8002;
    public const uint EVENT_OBJECT_HIDE = 0x8003;
    public const uint WINEVENT_OUTOFCONTEXT = 0;
}
"@
try {
    Add-Type -TypeDefinition $winEventCode -Language CSharp -ErrorAction Stop
} catch {
    Log "WinEvent Add-Type failed: $_"
}

$global:WinEventHook = [IntPtr]::Zero
$global:UsePollingFallback = $true
try {
    # Store delegate in global to prevent garbage collection before unhook
    $global:WinEventDelegate = [WinEvents+WinEventDelegate] {
        param($hook, $eventType, $hwnd, $idObject, $idChild, $dwThread, $dwTime)
        try {
            if ($hwnd -eq [IntPtr]::Zero) { return }
            [uint]$wpid = 0
            [WinEvents]::GetWindowThreadProcessId($hwnd, [ref]$wpid) | Out-Null
            if ($wpid -eq 0) { return }
            $proc = Get-Process -Id ([int]$wpid) -ErrorAction SilentlyContinue
            if ($proc -and $proc.Name -ieq "steam") {
                Handle-BigPictureClosed "WinEvent"
            }
        } catch {}
    }

    $global:WinEventHook = [WinEvents]::SetWinEventHook(
        [WinEvents]::EVENT_OBJECT_SHOW, [WinEvents]::EVENT_OBJECT_HIDE,
        [IntPtr]::Zero, $global:WinEventDelegate, 0, 0, [WinEvents]::WINEVENT_OUTOFCONTEXT)

    if ($global:WinEventHook -eq [IntPtr]::Zero) {
        Log "WinEvent hook returned null - will use polling fallback"
    } else {
        Log "WinEvent hook registered"
        $global:UsePollingFallback = $false
    }
} catch {
    Log "WinEvent setup error: $_ - using polling fallback"
}

# ---------- Polling fallback for Big Picture detection (every ~2s) ----------
$global:LastBPPoll = [DateTime]::MinValue
$BigPicturePollSeconds = 3
function Check-BigPicture-Poll {
    if ($global:CurrentMode -ne "TV" -and -not $global:AwaitingBigPictureExit) { return }
    $now = [DateTime]::Now
    if (($now - $global:LastBPPoll).TotalSeconds -lt $BigPicturePollSeconds) { return }
    $global:LastBPPoll = $now
    try {
        Handle-BigPictureClosed "poll"
    } catch {}
}

# ---------- Keyboard hotkey fallback ----------
$hotkeyCode = @"
using System.Runtime.InteropServices;
public static class HotkeyHelper {
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
}
"@
try { Add-Type -TypeDefinition $hotkeyCode -Language CSharp -ErrorAction Stop } catch { Log "HotkeyHelper load failed: $_" }

$global:LastHotkeyTime = [DateTime]::MinValue
function Check-Hotkey {
    try {
        $ctrl  = ([HotkeyHelper]::GetAsyncKeyState(0x11) -band 0x8000) -ne 0
        $shift = ([HotkeyHelper]::GetAsyncKeyState(0x10) -band 0x8000) -ne 0
        $alt   = ([HotkeyHelper]::GetAsyncKeyState(0x12) -band 0x8000) -ne 0
        if ($global:HotkeyRequiresCtrl -and -not $ctrl) { return }
        if ($global:HotkeyRequiresShift -and -not $shift) { return }
        if ($global:HotkeyRequiresAlt -and -not $alt) { return }
        $main = ([HotkeyHelper]::GetAsyncKeyState($global:HotkeyVirtualKey) -band 0x8000) -ne 0
        if ($main) {
            $now = [DateTime]::Now
            if (($now - $global:LastHotkeyTime).TotalMilliseconds -gt 1000) {
                $global:LastHotkeyTime = $now
                if ($global:CurrentMode -ne "TV") {
                    Log "$($global:HotkeyDisplay) pressed - switching to TV"
                    Apply-Profile "TV"
                } else {
                    Log "$($global:HotkeyDisplay) pressed - already in TV mode"
                }
            }
        }
    } catch {}
}

# ---------- Auto-register at logon using Startup Apps (Startup folder) ----------
$scriptPath = if ($PSCommandPath) { $PSCommandPath } elseif ($MyInvocation.MyCommand.Path) { $MyInvocation.MyCommand.Path } else { [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName }
try {
    Remove-LegacyStartupTasks
    Remove-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "BigPictureHelper" -ErrorAction SilentlyContinue
    $startupCfg = Load-Config
    Apply-StartupEnabledSetting -cfg $startupCfg -scriptPath $scriptPath
} catch {
    Log "Failed to configure startup shortcut: $_"
}

# ---------- Main loop ----------
Log "BigPictureHelper started (PID=$PID)"
$mainTimer = New-Object System.Windows.Forms.Timer
$mainTimer.Interval = 100
$mainTimer.Add_Tick({
    if ($global:Stopping) {
        $mainTimer.Stop()
        [System.Windows.Forms.Application]::ExitThread()
        return
    }
    Check-Hotkey
    Check-BigPicture-Poll
})
$mainTimer.Start()
[System.Windows.Forms.Application]::Run()

# Cleanup
try {
    if ($global:WinEventHook -ne [IntPtr]::Zero) {
        [WinEvents]::UnhookWinEvent($global:WinEventHook) | Out-Null
    }
} catch {}
try {
    if ($global:SingleInstanceMutex) {
        $global:SingleInstanceMutex.ReleaseMutex()
        $global:SingleInstanceMutex.Dispose()
        $global:SingleInstanceMutex = $null
    }
} catch {}
Log "BigPictureHelper terminated"
$notify.Visible = $false
exit 0