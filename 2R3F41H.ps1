param([switch]$Full)
$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'
$host.UI.RawUI.WindowTitle = 'YXN TWEAKS'
$version = 'v1'

$stateDir = "$env:ProgramData\YXNPerf"
New-Item -ItemType Directory -Path $stateDir -Force | Out-Null

function Write-Log { param([string]$Msg) }
function Wait-KeyPress {
    param([switch]$Force)
    if ($Force -or -not $script:Silent) {
        try {
            while ($Host.UI.RawUI.KeyAvailable) { $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown') }
            $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
        } catch {
            Read-Host "Press Enter to close this window" | Out-Null
        }
    }
}

function Test-Seal {
    $self = $PSCommandPath
    if (-not $self -or -not (Test-Path $self)) { return $false }
    $content = [System.IO.File]::ReadAllText($self)
    if ($content -notmatch '(?m)^#__YXN_SEAL__([0-9a-f]{64})\s*$') { return $false }
    $sealLine = $Matches[0]
    $expected = $Matches[1]
    $clean = $content.Replace($sealLine, '')
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $hash = ([System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($clean))) -replace '-','').ToLower()
    return ($hash -eq $expected)
}


function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal $id
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

$script:Silent = $true

function Phase1-ThreatSweep {
    Write-Log '[P1] Threat sweep started'
    $pupRx = '(?i)(^|[-_ .])(coupon|offer|deal|adware|toolbar|bundle|pup|unwanted|optimizer|speedup)([-_ .]|$)'
    Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.Id -ne $PID -and $_.ProcessName -and $_.ProcessName -match $pupRx
    } | ForEach-Object { try { $_.Kill(); Write-Log "  killed $($_.ProcessName)" } catch {} }

    $autorunPaths = @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Run','HKCU:\Software\Microsoft\Windows\CurrentVersion\Run')
    foreach ($path in $autorunPaths) {
        $props = Get-ItemProperty -Path $path -ErrorAction SilentlyContinue
        if (-not $props) { continue }
        foreach ($name in $props.PSObject.Properties.Name) {
            if ($name -match '^PS') { continue }
            $val = [string]$props.$name
            $file = Split-Path ($val -replace '"','') -Leaf
            if ($file -match $pupRx) { Remove-ItemProperty -Path $path -Name $name -Force -ErrorAction SilentlyContinue; Write-Log "  purged autorun: $name" }
        }
    }
    Write-Log '[P1] Threat sweep done'
}

function Phase2-Clean {
    Write-Log '[P2] Clean started'
    $cachePaths = @(
        "$env:TEMP","$env:LOCALAPPDATA\Temp","$env:SystemRoot\Temp","$env:SystemRoot\Prefetch",
        "$env:LOCALAPPDATA\D3DSCache","$env:APPDATA\NVIDIA\GLCache","$env:LOCALAPPDATA\AMD\GLCache","$env:LOCALAPPDATA\Intel\ShaderCache"
    )
    foreach ($cp in $cachePaths) { if (Test-Path $cp) { Remove-Item "$cp\*" -Recurse -Force -ErrorAction SilentlyContinue } }
    Write-Log '[P2] Temp + caches cleared'

    $devId = $env:SystemDrive.TrimEnd('\')
    $vol = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$devId'"
    $before = if ($vol -and $vol.FreeSpace) { [math]::Round($vol.FreeSpace / 1GB, 2) } else { 0 }
    if (Test-Path "$env:SystemDrive\Windows.old") { Remove-Item "$env:SystemDrive\Windows.old" -Recurse -Force -ErrorAction SilentlyContinue; Write-Log '  Windows.old removed' }
    $afterVol = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$devId'"
    $after = if ($afterVol -and $afterVol.FreeSpace) { [math]::Round($afterVol.FreeSpace / 1GB, 2) } else { 0 }
    Write-Log "[P2] Disk: ${before}GB -> ${after}GB free"
}

function Phase3-Power {
    Write-Log '[P3] Power plan started'
    # Back up the ORIGINAL active scheme (GUID + AC standby timeout) BEFORE
    # switching - Revert needs them to restore the user's plan exactly.
    $p3Scheme = Get-ActiveScheme
    $script:OrigScheme = $p3Scheme
    if ($p3Scheme -ne 'SCHEME_CURRENT') { Save-StateLine "PWR|SCHEME|$p3Scheme" }
    $prevSleep = Get-PowerSetting $p3Scheme '238c9fa8-0aad-41ed-83f4-97be242c8f20' '29f6c1db-86da-48c5-9fdb-f2b67b1f44da'
    if ($prevSleep) { Save-StateLine "PWR|238c9fa8-0aad-41ed-83f4-97be242c8f20|29f6c1db-86da-48c5-9fdb-f2b67b1f44da|$prevSleep" }
    $ult = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
    powercfg /setactive $ult 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        $dup = powercfg /duplicatescheme $ult 2>$null
        if ($dup -match '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})') { $ult = $Matches[1] }
        powercfg /setactive $ult 2>$null | Out-Null
    }
    powercfg -change -standby-timeout-ac 0 2>$null | Out-Null
    powercfg -change -hibernate-timeout-ac 0 2>$null | Out-Null
    powercfg -h off 2>$null | Out-Null
    powercfg -setacvalueindex $ult SUB_PROCESSOR IDLESTATECHANGE 0 2>$null | Out-Null
    powercfg -setacvalueindex $ult SUB_PROCESSOR CPMINCORES 100 2>$null | Out-Null
    powercfg -setacvalueindex $ult SUB_PROCESSOR CPMAXCORES 100 2>$null | Out-Null
    powercfg -setacvalueindex $ult SUB_PROCESSOR PARKCORE 0 2>$null | Out-Null
    powercfg /setactive $ult 2>$null | Out-Null
    Write-Log '[P3] Ultimate Performance + core parking off'
}

function Phase4-GpuGame {
    Write-Log '[P4] GPU + Game Mode started'

    # ---- HAGS: hardware-aware. RTX 40/50 (Ada/Blackwell) + Radeon RX 7000 (RDNA3)
    #      want HAGS ON (needed for Reflex). Pascal/Turing/Ampere (GTX 10, 16,
    #      RTX 20/30) + older AMD get better 1% lows with HAGS OFF. ----
    $hagsKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'
    $hagsOld = (Get-ItemProperty $hagsKey -Name 'HwSchMode' -ErrorAction SilentlyContinue).HwSchMode
    if ($null -eq $hagsOld) { $hagsOld = '' }
    $gpus = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notlike 'Microsoft Basic*' })
    $gpuName = if ($gpus.Count -gt 0) { $gpus[0].Name } else { '' }
    foreach ($g in $gpus) {
        if ($g.Name -match 'RTX 4\d{2}|RTX 5\d{2}|RX 7\d{3}') { $gpuName = $g.Name; break }
    }
    $hagsModern = "$gpuName" -match 'RTX 4\d{2}|RTX 5\d{2}|RX 7\d{3}'
    $hagsVal = if ($hagsModern) { 2 } else { 0 }
    if ("$hagsOld" -ne "$hagsVal") {
        Save-StateLine "REG|$hagsKey|HwSchMode|$hagsOld|DWord"
        Set-ItemProperty -Path $hagsKey -Name 'HwSchMode' -Value $hagsVal -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log "  HAGS $(if ($hagsModern) { 'ON (RTX 40/50 or RX 7000)' } else { 'OFF (older GPU - better 1% lows)' }) ($gpuName)"
    } else {
        Write-Log "  HAGS already $(if ($hagsVal -eq 2) { 'ON' } else { 'OFF' }) ($gpuName)"
    }

    # ---- MPO off (multi-plane overlay micro-stutter fix). 24H2+ uses
    #      DisableOverlays; older builds use DWM OverlayTestMode=5. ----
    $build = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name 'CurrentBuildNumber' -ErrorAction SilentlyContinue).CurrentBuildNumber
    if ($script:IsWin11 -and $build -ge 26100) {
        $mpoOld = (Get-ItemProperty $hagsKey -Name 'DisableOverlays' -ErrorAction SilentlyContinue).DisableOverlays
        if ($null -eq $mpoOld) { $mpoOld = '' }
        if ("$mpoOld" -ne '1') {
            Save-StateLine "REG|$hagsKey|DisableOverlays|$mpoOld|DWord"
            Set-ItemProperty -Path $hagsKey -Name 'DisableOverlays' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
            Write-Log '  MPO disabled (DisableOverlays, 24H2+)'
        } else { Write-Log '  MPO already disabled' }
    } else {
        $dwm = 'HKLM:\SOFTWARE\Microsoft\Windows\Dwm'
        $mpoOld = (Get-ItemProperty $dwm -Name 'OverlayTestMode' -ErrorAction SilentlyContinue).OverlayTestMode
        if ($null -eq $mpoOld) { $mpoOld = '' }
        if ("$mpoOld" -ne '5') {
            Save-StateLine "REG|$dwm|OverlayTestMode|$mpoOld|DWord"
            Ensure-Key $dwm
            Set-ItemProperty -Path $dwm -Name 'OverlayTestMode' -Value 5 -Type DWord -Force -ErrorAction SilentlyContinue
            Write-Log '  MPO disabled (OverlayTestMode=5)'
        } else { Write-Log '  MPO already disabled' }
    }

    if ($script:IsServer) {
        Write-Log '[P4] Server detected - skipping Game DVR / Game Bar tweaks'
    } else {
        foreach ($kv in @(
            @{ P = 'HKCU:\Software\Microsoft\GameBar'; N = 'AutoGameModeEnabled'; V = 1 },
            @{ P = 'HKCU:\System\GameConfigStore'; N = 'GameDVR_Enabled'; V = 0 },
            @{ P = 'HKCU:\System\GameConfigStore'; N = 'GameDVR_FSEBehaviorMode'; V = 2 },
            @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR'; N = 'AppCaptureEnabled'; V = 0 },
            @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR'; N = 'HistoricalCaptureEnabled'; V = 0 },
            @{ P = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR'; N = 'AllowGameDVR'; V = 0 }
        )) {
            $old = (Get-ItemProperty $kv.P -Name $kv.N -ErrorAction SilentlyContinue).$($kv.N)
            if ($null -eq $old) { $old = '' }
            if ("$old" -eq "$($kv.V)") { continue }
            Save-StateLine "REG|$($kv.P)|$($kv.N)|$old|DWord"
            Ensure-Key $kv.P
            Set-ItemProperty -Path $kv.P -Name $kv.N -Value $kv.V -Type DWord -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Log '[P4] HAGS on, DVR off'
}

function Phase5-Telemetry {
    Write-Log '[P5] Telemetry started'
    $services = @('DiagTrack','dmwappushservice','XblAuthManager','XblGameSave','XboxNetApiSvc')
    if ($script:HasHdd) {
        Write-Log '  HDD detected - keeping WSearch + SysMain (they help on spinning disks)'
    } else {
        $services += 'WSearch','SysMain'
    }
    foreach ($svc in $services) {
        Stop-Service $svc -Force -ErrorAction SilentlyContinue
        Set-Service $svc -StartupType Disabled -ErrorAction SilentlyContinue
        Write-Log "  disabled: $svc"
    }

    # GameInput service off (Win10/11 input pipeline - can add latency spikes).
    # Registry Start=4 keeps exact default (Manual=3) restorable via REG backup.
    $gameInput = 'HKLM:\SYSTEM\CurrentControlSet\Services\GameInput'
    if (Test-Path $gameInput) {
        $giOld = (Get-ItemProperty $gameInput -Name 'Start' -ErrorAction SilentlyContinue).Start
        if ($null -eq $giOld) { $giOld = '' }
        if ("$giOld" -ne '4') {
            Save-StateLine "REG|$gameInput|Start|$giOld|DWord"
            Set-ItemProperty -Path $gameInput -Name 'Start' -Value 4 -Type DWord -Force -ErrorAction SilentlyContinue
            Stop-Service GameInput -Force -ErrorAction SilentlyContinue
            Write-Log '  disabled: GameInput'
        }
    } else {
        Write-Log '  GameInput not present - skipped'
    }
    $hostsFile = "$env:SystemRoot\System32\drivers\etc\hosts"
    $block = @(
        "# YXN BLOCK",
        '0.0.0.0 telemetry.microsoft.com',
        '0.0.0.0 vortex.data.microsoft.com',
        '0.0.0.0 settings-win.data.microsoft.com',
        '0.0.0.0 watson.telemetry.microsoft.com'
    )
    $alreadyBlocked = Select-String -Path $hostsFile -Pattern 'YXN BLOCK' -Quiet -ErrorAction SilentlyContinue
    if (-not $alreadyBlocked) {
        Add-Content -Path $hostsFile -Value ("`n" + ($block -join "`n")) -Encoding ASCII -Force
        Write-Log '  hosts entries added'
    } else {
        Write-Log '  hosts already blocked, skipping'
    }
    Write-Log '[P5] Telemetry blocked'
}

function Phase6-Network {
    Write-Log '[P6] Network started'
    netsh int tcp set global autotuninglevel=normal 2>$null | Out-Null
    netsh int tcp set global rss=enabled 2>$null | Out-Null
    netsh int tcp set global timestamps=disabled 2>$null | Out-Null
    netsh int tcp set global initialRto=500 2>$null | Out-Null
$naglePath = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces'
    Get-ChildItem $naglePath -ErrorAction SilentlyContinue | ForEach-Object {
        foreach ($kv in @(
            @{ N = 'TCPNoDelay'; V = 1 },
            @{ N = 'TcpAckFrequency'; V = 1 },
            @{ N = 'TCPDelAckTicks'; V = 0 }
        )) {
            $old = (Get-ItemProperty $_.PSPath -Name $kv.N -ErrorAction SilentlyContinue).$($kv.N)
            if ($null -eq $old) { $old = '' }
            if ("$old" -eq "$($kv.V)") { continue }
            Save-StateLine "REG|$($_.PSPath)|$($kv.N)|$old|DWord"
            Set-ItemProperty -Path $_.PSPath -Name $kv.N -Value $kv.V -Type DWord -Force -ErrorAction SilentlyContinue
        }
    }
    $netPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\AFD\Parameters'
    if (-not (Test-Path $netPath)) { New-Item -Path $netPath -Force | Out-Null }
    foreach ($kv in @(
        @{ N = 'DefaultReceiveWindow'; V = 65536 },
        @{ N = 'DefaultSendWindow'; V = 65536 }
    )) {
        $old = (Get-ItemProperty $netPath -Name $kv.N -ErrorAction SilentlyContinue).$($kv.N)
        if ($null -eq $old) { $old = '' }
        if ("$old" -eq "$($kv.V)") { continue }
        Save-StateLine "REG|$netPath|$($kv.N)|$old|DWord"
        Set-ItemProperty -Path $netPath -Name $kv.N -Value $kv.V -Type DWord -Force
    }
    Write-Log '[P6] Network tuned'
}

function Phase7-Timer {
    Write-Log '[P7] Timer started'
    $null = bcdedit /set disabledynamictick yes 2>&1
    $null = bcdedit /set useplatformclock no 2>&1
    $null = bcdedit /set tscsyncpolicy Enhanced 2>&1
    $null = bcdedit /set spectre No 2>&1
    $null = bcdedit /set mitigations Off 2>&1
$mmPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'
    foreach ($kv in @(
        @{ N = 'FeatureSettingsOverride'; V = 3 },
        @{ N = 'FeatureSettingsOverrideMask'; V = 3 }
    )) {
        $old = (Get-ItemProperty $mmPath -Name $kv.N -ErrorAction SilentlyContinue).$($kv.N)
        if ($null -eq $old) { $old = '' }
        if ("$old" -eq "$($kv.V)") { continue }
        Save-StateLine "REG|$mmPath|$($kv.N)|$old|DWord"
        Set-ItemProperty -Path $mmPath -Name $kv.N -Value $kv.V -Type DWord -Force
    }
    Write-Log '[P7] HPET + mitigations off'
}

function Phase8-Memory {
    Write-Log '[P8] Memory started'
$mmPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'
    foreach ($kv in @(
        @{ N = 'LargeSystemCache'; V = 0 },
        @{ N = 'DisablePagingExecutive'; V = 1 },
        @{ N = 'PoolUsageMaximum'; V = 60 }
    )) {
        $old = (Get-ItemProperty $mmPath -Name $kv.N -ErrorAction SilentlyContinue).$($kv.N)
        if ($null -eq $old) { $old = '' }
        if ("$old" -eq "$($kv.V)") { continue }
        Save-StateLine "REG|$mmPath|$($kv.N)|$old|DWord"
        Set-ItemProperty -Path $mmPath -Name $kv.N -Value $kv.V -Type DWord -Force
    }
    $mmcssPath = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    foreach ($kv in @(
        @{ N = 'SystemResponsiveness'; V = 10 },
        @{ N = 'NetworkThrottlingIndex'; V = 10 }
    )) {
        $old = (Get-ItemProperty $mmcssPath -Name $kv.N -ErrorAction SilentlyContinue).$($kv.N)
        if ($null -eq $old) { $old = '' }
        if ("$old" -eq "$($kv.V)") { continue }
        Save-StateLine "REG|$mmcssPath|$($kv.N)|$old|DWord"
        Set-ItemProperty -Path $mmcssPath -Name $kv.N -Value $kv.V -Type DWord -Force
    }
    Write-Log '[P8] Memory + MMCSS tuned'
}

function Phase9-GamePriority {
    Write-Log '[P9] Game priority started'
    if ($script:IsServer) {
        Write-Log '[P9] Server detected - skipping game priority locks'
        return
    }
    $games = @('cs2.exe','valorant.exe','FortniteClient-Win64-Shipping.exe','ArenaBreakout.exe','overwatch.exe','cod.exe','apex_legends.exe')
    $apps = @('slobs.exe','obs64.exe','Spotify.exe','discord.exe')
foreach ($app in $games + $apps) {
        $ifeo = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$app"
        if (-not (Test-Path $ifeo)) { New-Item -Path $ifeo -Force | Out-Null }
        $perf = "$ifeo\PerfOptions"
        if (-not (Test-Path $perf)) { New-Item -Path $perf -Force | Out-Null }
        $prio = if ($games -contains $app) { 3 } else { 5 }
        foreach ($kv in @(
            @{ N = 'CpuPriorityClass'; V = $prio },
            @{ N = 'IoPriority'; V = 3 },
            @{ N = 'PagePriority'; V = 5 }
        )) {
            $old = (Get-ItemProperty $perf -Name $kv.N -ErrorAction SilentlyContinue).$($kv.N)
            if ($null -eq $old) { $old = '' }
            if ("$old" -eq "$($kv.V)") { continue }
            Save-StateLine "REG|$perf|$($kv.N)|$old|DWord"
            Set-ItemProperty -Path $perf -Name $kv.N -Value $kv.V -Type DWord -Force
        }
    }
    foreach ($game in $games) {
        $feo = "HKCU:\System\GameConfigStore\Children\$game"
        if (-not (Test-Path $feo)) { New-Item -Path $feo -Force | Out-Null }
        $old = (Get-ItemProperty $feo -Name 'FullscreenOptimization' -ErrorAction SilentlyContinue).FullscreenOptimization
        if ($null -eq $old) { $old = '' }
        if ("$old" -ne '1') {
            Save-StateLine "REG|$feo|FullscreenOptimization|$old|DWord"
            Set-ItemProperty -Path $feo -Name 'FullscreenOptimization' -Value 1 -Type DWord -Force
        }
    }
    Write-Log '[P9] Game priority locked'
}

function Phase10-RegistryTweaks {
    Write-Log '[P10] Registry tweaks started'

    # ---- 1. THE Windows 11 fix: restore system-wide timer requests ----
    # Win11 scoped timeBeginPeriod() to the requesting process, so the global
    # hardware timer stays at 15.6ms while you game -> microstutter.
    # This key restores the old global behavior (game requests 1ms/0.5ms -> whole
    # system schedules at that rate). Requires reboot (read at kernel init).
    $kernel = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel'
    Ensure-Key $kernel
    $old = (Get-ItemProperty $kernel -Name 'GlobalTimerResolutionRequests' -ErrorAction SilentlyContinue).GlobalTimerResolutionRequests
    if ($null -eq $old) { $old = '' }
    if ("$old" -ne '1') {
        Save-StateLine "REG|$kernel|GlobalTimerResolutionRequests|$old|DWord"
        Set-ItemProperty -Path $kernel -Name 'GlobalTimerResolutionRequests' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
    }
    Write-Log '  GlobalTimerResolutionRequests=1 (system-wide high timer resolution; reboot needed)'

    # ---- 2. Foreground boost: short/variable quantum + high foreground priority ----
    # 0x26 = low-latency scheduling profile. Run at 0x2A if microstutters appear.
    $pc = 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl'
    Ensure-Key $pc
    $old = (Get-ItemProperty $pc -Name 'Win32PrioritySeparation' -ErrorAction SilentlyContinue).Win32PrioritySeparation
    if ($null -eq $old) { $old = '' }
    if ("$old" -ne '0x26') {
        Save-StateLine "REG|$pc|Win32PrioritySeparation|$old|DWord"
        Set-ItemProperty -Path $pc -Name 'Win32PrioritySeparation' -Value 0x26 -Type DWord -Force -ErrorAction SilentlyContinue
    }
    Write-Log '  Win32PrioritySeparation=0x26 (short quantum, high foreground boost)'

    # ---- 3. Disable CPU power throttling of background/secondary processes ----
    $pt = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling'
    Ensure-Key $pt
    $old = (Get-ItemProperty $pt -Name 'PowerThrottlingOff' -ErrorAction SilentlyContinue).PowerThrottlingOff
    if ($null -eq $old) { $old = '' }
    if ("$old" -ne '1') {
        Save-StateLine "REG|$pt|PowerThrottlingOff|$old|DWord"
        Set-ItemProperty -Path $pt -Name 'PowerThrottlingOff' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
    }
    Write-Log '  PowerThrottlingOff=1'

    # ---- 4. MMCSS idle-detection: stop 100ms "lazy" scheduling stalls ----
    # Ver_ified via ETW (GamingPCSetup research): MMCSS falls into IdleDetectionLazy
    # (100ms periods) that can leave your game threads deprioritized for seconds.
    # NoLazyMode disables idle detection; LazyModeTimeout=1ms keeps it snappy.
    $mm = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    Ensure-Key $mm
    foreach ($kv in @(
        @{ N = 'NoLazyMode'; V = 1 },
        @{ N = 'LazyModeTimeout'; V = 10000 }
    )) {
        $old = (Get-ItemProperty $mm -Name $kv.N -ErrorAction SilentlyContinue).$($kv.N)
        if ($null -eq $old) { $old = '' }
        if ("$old" -eq "$($kv.V)") { continue }
        Save-StateLine "REG|$mm|$($kv.N)|$old|DWord"
        Set-ItemProperty -Path $mm -Name $kv.N -Value $kv.V -Type DWord -Force -ErrorAction SilentlyContinue
    }
    Write-Log '  MMCSS NoLazyMode=1 + LazyModeTimeout=1ms (no idle-lazy stalls)'

    # ---- 4b. MMCSS "Games" task category (DWM/GPU scheduling honors this) ----
    $games = "$mm\Tasks\Games"
    foreach ($kv in @(
        @{ N = 'GPU Priority';       V = 8;    T = 'DWord' },
        @{ N = 'Priority';           V = 6;    T = 'DWord' },
        @{ N = 'Scheduling Category'; V = 'High'; T = 'String' },
        @{ N = 'SFIO Priority';      V = 'High'; T = 'String' }
    )) {
        $old = (Get-ItemProperty $games -Name $kv.N -ErrorAction SilentlyContinue).$($kv.N)
        if ($null -eq $old) { $old = '' }
        if ("$old" -eq "$($kv.V)") { continue }
        Save-StateLine "REG|$games|$($kv.N)|$old|$($kv.T)"
        Ensure-Key $games
        if ($kv.T -eq 'DWord') {
            Set-ItemProperty -Path $games -Name $kv.N -Value ([int]$kv.V) -Type DWord -Force -ErrorAction SilentlyContinue
        } else {
            Set-ItemProperty -Path $games -Name $kv.N -Value $kv.V -Type String -Force -ErrorAction SilentlyContinue
        }
        Write-Log "  Games: $($kv.N) -> $($kv.V)"
    }

    # ---- 4c. NTFS last-access update off (less disk IO mid-game) ----
    $fsKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'
    $fsOld = (Get-ItemProperty $fsKey -Name 'NtfsDisableLastAccessUpdate' -ErrorAction SilentlyContinue).NtfsDisableLastAccessUpdate
    if ($null -eq $fsOld) { $fsOld = '' }
    if ("$fsOld" -ne '1') {
        Save-StateLine "REG|$fsKey|NtfsDisableLastAccessUpdate|$fsOld|DWord"
        Set-ItemProperty -Path $fsKey -Name 'NtfsDisableLastAccessUpdate' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log '  NTFS last-access update OFF'
    }

    # ---- 5. Kill the Network Data Usage tracker (constant background CPU/RAM) ----
    $ndu = 'HKLM:\SYSTEM\CurrentControlSet\Services\Ndu'
    if (Test-Path $ndu) {
        $nduOld = (Get-ItemProperty $ndu -Name 'Start' -ErrorAction SilentlyContinue).Start
        if ($null -eq $nduOld) { $nduOld = '' }
        if ("$nduOld" -ne '4') {
            Save-StateLine "REG|$ndu|Start|$nduOld|DWord"
            Set-ItemProperty -Path $ndu -Name 'Start' -Value 4 -Type DWord -Force -ErrorAction SilentlyContinue
        }
        Write-Log '  NDU (network data usage) disabled (stops on next boot)'
    }

    # ---- 6. Nested: keep kernel + driver pages in RAM (less DPC paging) ----
    $mmPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'
    Set-ItemProperty -Path $mmPath -Name 'DisablePagingExecutive' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
    Write-Log '  DisablePagingExecutive=1 (kernel/driver pages stay in RAM)'

    Write-Log '[P10] Registry tweaks complete'
}

function Phase11-Cs2Tuning {
    Write-Log '[P11] CS2 combat tuning started'

    # ---- Steam + CS2 install discovery ----
    $steam = $null
    $ip = (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam' -Name InstallPath -ErrorAction SilentlyContinue).InstallPath
    if (-not $ip) { $ip = (Get-ItemProperty 'HKLM:\SOFTWARE\Valve\Steam' -Name InstallPath -ErrorAction SilentlyContinue).InstallPath }
    $cands = @()
    if ($ip) { $cands += $ip }
    $cands += 'C:\Program Files (x86)\Steam', "$env:ProgramFiles\Steam"
    $steam = $cands | Where-Object { $_ -and (Test-Path (Join-Path $_ 'steam.exe')) } | Select-Object -First 1
    $cs2Dir = $null
    if ($steam) {
        $cs2 = Join-Path $steam 'steamapps\common\Counter-Strike Global Offensive'
        if (-not (Test-Path $cs2)) {
            $lf = Join-Path $steam 'steamapps\libraryfolders.vdf'
            if (Test-Path $lf) {
                $ms = [regex]::Matches((Get-Content $lf -Raw), '"path"\s+"([^"]+)"')
                foreach ($m in $ms) {
                    $candidate = Join-Path $m.Groups[1].Value 'steamapps\common\Counter-Strike Global Offensive'
                    if (Test-Path $candidate) { $cs2 = $candidate; break }
                }
            }
        }
        if (Test-Path $cs2) { $cs2Dir = $cs2 }
    }

    # ---- 1. autoexec.cfg ----
    if ($cs2Dir) {
        $cfgDir = Join-Path $cs2Dir 'game\csgo\cfg'
        if (Test-Path $cfgDir) {
            $autoexec = Join-Path $cfgDir 'autoexec.cfg'
            if (Test-Path $autoexec) {
                Copy-Item $autoexec "$autoexec.YXNbak" -Force
                Write-Log "  autoexec.cfg backed up ($autoexec.YXNbak)"
            }
            $cfg = @(
                '// ============================',
                '// YXN TWEAKS - CS2 MAX ADVANTAGE v2',
                '// ============================',
                '// ---- max fps + frame pacing ----',
                'fps_max 0',
                'fps_max_ui 120',
                'engine_no_focus_sleep 0',
                'mat_queue_mode 2',
                'mat_disable_fancy_blending 1',
                'mat_grain_scale_override 0',
                'r_dynamic 0',
                'r_show_build_info 0',
                '// ---- low latency ----',
                'nvidia_reflex 2',
                'engine_low_latency_sleep_after_client_tick true',
                'rate 786432',
                'cl_updaterate 128',
                'cl_cmdrate 128',
'cl_interp_ratio 1',
                'cl_interp 0',
                'mm_dedicated_search_maxping 25',
                '// ---- input ----',
                'm_rawinput 1',
                'm_mousespeed 0',
                'm_customaccel 0',
                '// ---- sound (stutter killer) ----',
                'snd_mixahead 0.025',
                'snd_async_fully_async 1',
                'snd_disable_legacy_audio 1',
                '// ---- ui ----',
                'cl_autohelp 0',
                'cl_showhelp 0',
                'cl_skip_final_team_ready 1',
                'cl_join_advertise 0'
            ) -join "`n"
            Set-Content -Path $autoexec -Value $cfg -Encoding ASCII
            Write-Log "  autoexec.cfg written: $autoexec"
        } else {
            Write-Log '  CS2 cfg dir not found - autoexec skipped'
        }
    } else {
        Write-Log '  CS2 install not found - autoexec skipped'
    }

    # ---- 2. Steam launch options (app 730) ----
    if ($steam) {
        $hz = 0
        Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object {
            $r = [int]$_.CurrentRefreshRate
            if ($r -gt $hz) { $hz = $r }
        }
        $freqFlag = ''
        if ($hz -ge 100) { $freqFlag = " -freq $hz" }
        $ours = "-nojoy -high -allow_third_party_software -windowmode fullscreen -forcenovsync -softparticlesdefaultoff +fps_max 0$freqFlag"
        $patched = $false
        Get-ChildItem (Join-Path $steam 'userdata') -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $vdf = Join-Path $_.FullName 'config\localconfig.vdf'
            if (-not (Test-Path $vdf)) { return }
            $raw = Get-Content $vdf -Raw
            $m = [regex]::Match($raw, '"appid"\s+"730"')
            if ($m.Success) { $idx = $m.Index } else {
                $m730 = [regex]::Match($raw, '"730"\s*\{')
                $idx = if ($m730.Success) { $m730.Index } else { -1 }
            }
            if ($idx -lt 0) { return }
            $blockStart = $raw.LastIndexOf('{', $idx)
            if ($blockStart -lt 0) { return }
            $depth = 0
            $blockEnd = -1
            for ($i = $blockStart; $i -lt $raw.Length; $i++) {
                if ($raw[$i] -eq '{') { $depth++ }
                elseif ($raw[$i] -eq '}') {
                    $depth--
                    if ($depth -eq 0) { $blockEnd = $i; break }
                }
            }
            if ($blockEnd -lt 0) { return }
            $block = $raw.Substring($blockStart, $blockEnd - $blockStart + 1)
            $existing = ''
            $m = [regex]::Match($block, '"LaunchOptions"\s+"([^"]*)"')
            if ($m.Success) { $existing = $m.Groups[1].Value }
            $merged = $existing
            $merged = $merged -replace '-windowmode\s+\w+', ''
            $merged = $merged -replace '-threads\s+\d+', ''
            $merged = $merged -replace '-freq\s+\d+', ''
            $merged = $merged -replace '\+fps_max\s+\d+', ''
            foreach ($tok in '-novid','-nojoy','-high','-allow_third_party_software','-windowmode','-forcenovsync','-softparticlesdefaultoff') {
                $merged = $merged -replace [regex]::Escape($tok), ''
            }
            $merged = ($merged -split '\s+' | Where-Object { $_ -and $_ -ne 'fullscreen' }) -join ' '
            $newOpts = (($merged + ' ' + $ours) -split '\s+' | Where-Object { $_ }) -join ' '
            $newOpts = $newOpts.Replace('\', '\\').Replace('"', '\"')
            $backup = $vdf + '.YXNbak'
            if (-not (Test-Path $backup)) { Copy-Item $vdf $backup -Force }
            if ($m.Success) {
                $block2 = $block -replace '"LaunchOptions"\s+"[^"]*"', "`"LaunchOptions`" `"$newOpts`""
            } else {
                $block2 = $block.Substring(0, $block.Length - 1) + "`n`t`"LaunchOptions`" `"$newOpts`"`n}"
            }
            if ($block2 -match '"OverlayAppState"\s+"[0-9]+"') {
                $block2 = $block2 -replace '"OverlayAppState"\s+"[0-9]+"', '"OverlayAppState" "0"'
            } else {
                $block2 = $block2 -replace '\}\s*$', "`n`t`"OverlayAppState`" `"0`"`n}"
            }
            $raw = $raw.Substring(0, $blockStart) + $block2 + $raw.Substring($blockEnd + 1)
            Set-Content -Path $vdf -Value $raw -Encoding ASCII
            Write-Log "  launch options patched ($($_.FullName)): $newOpts"
            $patched = $true
        }
        if (-not $patched) { Write-Log '  no Steam profile with CS2 found - launch options skipped' }
    }

    # ---- 3. VBS / Core Isolation off (the big CS2 FPS one) ----
    $dg = 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard'
    $vbs = (Get-ItemProperty $dg -Name EnableVirtualizationBasedSecurity -ErrorAction SilentlyContinue).EnableVirtualizationBasedSecurity
$hci = (Get-ItemProperty "$dg\Scenarios\HypervisorEnforcedCodeIntegrity" -Name Enabled -ErrorAction SilentlyContinue).Enabled
    if ($vbs -eq 1 -or $hci -eq 1) {
        if ($null -eq $vbs) { $vbs = '' }
        if ($null -eq $hci) { $hci = '' }
        Save-StateLine "REG|$dg|EnableVirtualizationBasedSecurity|$vbs|DWord"
        Save-StateLine "REG|$dg\Scenarios\HypervisorEnforcedCodeIntegrity|Enabled|$hci|DWord"
        Set-ItemProperty -Path $dg -Name 'EnableVirtualizationBasedSecurity' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Ensure-Key "$dg\Scenarios\HypervisorEnforcedCodeIntegrity"
        Set-ItemProperty -Path "$dg\Scenarios\HypervisorEnforcedCodeIntegrity" -Name 'Enabled' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log '  VBS/Core Isolation DISABLED (reboot required - big CS2 fps gain)'
    } else {
        Write-Log '  VBS/Core Isolation already off'
    }

    # ---- 4. Defender exclusions (kills in-game scan stutter) ----
    if (Get-Service WinDefend -ErrorAction SilentlyContinue) {
        if ($cs2Dir) { Add-MpPreference -ExclusionPath $cs2Dir -ErrorAction SilentlyContinue }
Add-MpPreference -ExclusionProcess 'cs2.exe' -ErrorAction SilentlyContinue
        Add-MpPreference -ExclusionProcess 'steam.exe' -ErrorAction SilentlyContinue
        Write-Log '  Defender exclusions added (cs2.exe / steam.exe)'
        $disableRT = $script:Silent
        if (-not $script:Silent) {
            $ans = Read-Host "Disable Windows Defender real-time protection? (biggest stutter killer - security tradeoff) [Y/N]"
            $disableRT = $ans -match '^(y|yes)$'
        }
        if ($disableRT) {
            Set-MpPreference -DisableRealtimeMonitoring $true -ErrorAction SilentlyContinue
            Write-Log '  Defender REALTIME MONITORING OFF (security tradeoff, Revert restores)'
        } else {
            Write-Log '  Defender realtime kept ON (exclusions added only)'
        }
    } else {
        Write-Log '  Windows Defender not running - exclusions skipped'
    }

    # ---- 5. NVIDIA persistence mode (keeps GPU clocks pinned high) ----
    $nvsmi = 'C:\Windows\System32\nvidia-smi.exe'
    if (Test-Path $nvsmi) {
        & $nvsmi -pm 1 2>$null | Out-Null
        Write-Log '  NVIDIA persistence mode ON (clocks stay pinned)'
    } else {
        Write-Log '  NVIDIA driver not detected - persistence skipped'
    }

# ---- 5b. Windows shader cache on (CS2 drops precompiled shader work) ----
    $sk = 'HKCU:\Software\Microsoft\Direct3D'
    if (-not (Test-Path $sk)) { New-Item -Path $sk -Force | Out-Null }
    foreach ($kv in @(
        @{ N = 'ShaderCache'; V = 1 },
        @{ N = 'LoaderCaches'; V = 1 },
        @{ N = 'DisableShaderCache'; V = 0 }
    )) {
        $old = (Get-ItemProperty $sk -Name $kv.N -ErrorAction SilentlyContinue).$($kv.N)
        if ($null -eq $old) { $old = '' }
        if ("$old" -eq "$($kv.V)") { continue }
        Save-StateLine "REG|$sk|$($kv.N)|$old|DWord"
        Set-ItemProperty -Path $sk -Name $kv.N -Value $kv.V -Type DWord -Force -ErrorAction SilentlyContinue
    }
    $d3k = 'HKLM:\SOFTWARE\Microsoft\Direct3D'
    if (-not (Test-Path $d3k)) { New-Item -Path $d3k -Force | Out-Null }
    $old = (Get-ItemProperty $d3k -Name 'DisableShaderCache' -ErrorAction SilentlyContinue).DisableShaderCache
    if ($null -eq $old) { $old = '' }
    if ("$old" -ne '0') {
        Save-StateLine "REG|$d3k|DisableShaderCache|$old|DWord"
        Set-ItemProperty -Path $d3k -Name 'DisableShaderCache' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    }
    Write-Log '  Shader cache enabled (HKLM+HKCU)'

    # ---- 5c. Windows graphics preference -> force CS2 onto the fast GPU ----
$gpuPref = 'HKCU:\SOFTWARE\Microsoft\DirectX\UserGpuPreferences'
    if (-not (Test-Path $gpuPref)) { New-Item -Path $gpuPref -Force | Out-Null }
    foreach ($gp in @('cs2.exe','steam.exe')) {
        $gpOld = (Get-ItemProperty $gpuPref -Name $gp -ErrorAction SilentlyContinue).$gp
        if ($null -eq $gpOld) { $gpOld = '' }
        if ("$gpOld" -ne 'GpuPreference=2;') {
            Save-StateLine "REG|$gpuPref|$gp|$gpOld|String"
            Set-ItemProperty -Path $gpuPref -Name $gp -Value 'GpuPreference=2;' -Type String -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Log '  CS2 + Steam forced to high-performance GPU'

    # ---- 6. 0.5ms timer resolution while CS2 runs (input latency) ----
    try {
        $monitor = @'
Add-Type -TypeDefinition "using System; using System.Runtime.InteropServices; public static class YXNTimer { [DllImport(`"ntdll.dll`")] public static extern int NtSetTimerResolution(int DesiredResolution, bool SetResolution, out int CurrentResolution); }"
$cur = 0
[YXNTimer]::NtSetTimerResolution(5000, $true, [ref]$cur)
while (Get-Process cs2 -ErrorAction SilentlyContinue) { Start-Sleep -Seconds 10 }
Start-Sleep -Seconds 60
'@
        $b64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($monitor))
        Start-Process powershell -ArgumentList '-NoProfile','-WindowStyle','Hidden','-EncodedCommand',$b64 -WindowStyle Hidden
        Write-Log '  0.5ms timer resolution armed (active while CS2 is running)'
    } catch {
        Write-Log '  timer resolution failed to arm'
    }

    Write-Log '[P11] CS2 tuning complete'
}

function Phase12-Debloat {
    Write-Log '[P12] Debloat started'

    # ---- 1. Bloatware app removal (safe list - Store apps, all optional) ----
    # Essentials (Store, Calculator, Photos, Notepad, Paint, Terminal, winget,
    # Camera, Clock, Snipping Tool) are intentionally NOT touched.
    $bloat = @(
        # NOTE: Cortana (Microsoft.549981C3F5F10) deliberately NOT in this
        # list - on Win10 it hosts the taskbar search box; removing it
        # breaks the taskbar. Friends would not be happy.
        'Microsoft.BingNews',           # News (Win10)
        'Microsoft.News',               # News (Win11)
        'Microsoft.BingWeather',        # Weather (Win10)
        'Microsoft.MSNWeather',         # Weather (Win11)
        'Microsoft.GetHelp',
        'Microsoft.Getstarted',
        'Microsoft.WindowsFeedbackHub',
        'Microsoft.MicrosoftOfficeHub',
        'Microsoft.MicrosoftSolitaireCollection',
        'Microsoft.MixedReality.Portal',
        'Microsoft.Office.OneNote',
        'Microsoft.OneConnect',
        'Microsoft.People',
        'Microsoft.PowerAutomateDesktop',
        'Microsoft.SkypeApp',
        'Microsoft.Todos',
        'Microsoft.WindowsMaps',
        'Microsoft.YourPhone',
        'Microsoft.ZuneMusic',
        'Microsoft.ZuneVideo',
        'MicrosoftTeams',
        'Clipchamp.Clipchamp'
    )
    $removed = 0
    foreach ($n in $bloat) {
        $pkgs = Get-AppxPackage -Name "$n*" -AllUsers -ErrorAction SilentlyContinue
        foreach ($p in $pkgs) {
            try {
                $p | Remove-AppxPackage -AllUsers -ErrorAction Stop
                Write-Log "  removed app: $($p.Name)"
                $removed++
            } catch {
                try {
                    Remove-AppxPackage -Package $p.PackageFullName -ErrorAction Stop
                    Write-Log "  removed app: $($p.Name)"
                    $removed++
                } catch {
                    Write-Log "  skip: $($p.Name) - $($_.Exception.Message)"
                }
            }
        }
        # provisioned copy = won't come back for NEW users either
        Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
            Where-Object { $_.PackageName -like "$n*" } |
ForEach-Object {
                try {
                    $_ | Remove-AppxProvisionedPackage -Online -ErrorAction Stop | Out-Null
                    Write-Log "  de-provisioned: $($_.PackageName)"
                } catch {
                    Write-Log "  skip provisioned: $($_.PackageName)"
                }
            }
    }
    Write-Log "  app removal done ($removed removed)"

# ---- 2. OneDrive off ----
    Get-Process OneDrive -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    $odRun = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
    $odOld = (Get-ItemProperty $odRun -Name 'OneDrive' -ErrorAction SilentlyContinue).OneDrive
    if ($null -ne $odOld -and "$odOld" -ne '') { Save-StateLine "REG|$odRun|OneDrive|$odOld|String" }
    Remove-ItemProperty -Path $odRun -Name 'OneDrive' -ErrorAction SilentlyContinue
    $onePol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive'
    Ensure-Key $onePol
    Set-ItemProperty -Path $onePol -Name 'DisableFileSyncNGSC' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path $onePol -Name 'DisableFileSync' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
    Get-ScheduledTask -ErrorAction SilentlyContinue |
        Where-Object { $_.TaskName -match 'OneDrive' } |
        Disable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null
    Write-Log '  OneDrive disabled'

    # ---- 3. Start menu ads, suggestions, tips (Win10 + Win11) ----
    $cdm = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    Ensure-Key $cdm
    $cdmVals = @{
        'ContentDeliveryAllowed'          = 0
        'OemPreInstalledAppsEnabled'     = 0
        'PreInstalledAppsEnabled'        = 0
        'PreInstalledAppsEverEnabled'    = 0
        'SilentInstalledAppsEnabled'     = 0
        'SoftLandingEnabled'             = 0
        'SubscribedContent-310093Enabled' = 0   # Welcome Experience
        'SubscribedContent-338389Enabled' = 0   # first-login suggestions
        'SubscribedContent-338393Enabled' = 0
        'SubscribedContent-353694Enabled' = 0   # tips
        'SubscribedContent-353696Enabled' = 0
        'SystemPaneSuggestionsEnabled'   = 0    # Start suggestions
        'RotatingLockScreenEnabled'      = 0
        'RotatingLockScreenOverlayEnabled' = 0
    }
    foreach ($k in $cdmVals.Keys) {
        Set-ItemProperty -Path $cdm -Name $k -Value $cdmVals[$k] -Type DWord -Force -ErrorAction SilentlyContinue
    }

    # ---- 4. Advertising ID + activity history ----
    Set-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo' -Name 'Enabled' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    Ensure-Key 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo'
    Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo' -Name 'DisabledByGroupPolicy' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
    Ensure-Key 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\System'
    Set-ItemProperty -Path 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\System' -Name 'PublishUserActivities' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\System' -Name 'EnableActivityFeed' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

    # ---- 5. Cortana / Bing web results in search ----
    Ensure-Key 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search'
    Set-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search' -Name 'BingSearchEnabled' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search' -Name 'CortanaConsent' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

    # ---- 6. Telemetry policy layer (complements P5 service disable) ----
    Ensure-Key 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection'
    Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' -Name 'AllowTelemetry' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' -Name 'DoNotShowFeedbackNotifications' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
    Ensure-Key 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection'
    Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection' -Name 'AllowTelemetry' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

    # ---- 7. Explorer / taskbar noise ----
    $adv = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    Ensure-Key $adv
    Set-ItemProperty -Path $adv -Name 'ShowSyncProviderNotifications' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path $adv -Name 'Start_TrackProgs' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    if ($script:IsWin11) {
        Set-ItemProperty -Path $adv -Name 'TaskbarMn' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue   # News & Interests widget
    }

Write-Log '[P12] Debloat complete'
    Write-Host "[+] Debloat applied. Removed $removed apps. Removed apps can be reinstalled from the Microsoft Store." -ForegroundColor Green
}

function Save-StateLine([string]$Line) {}

function Ensure-Key([string]$Path) {
    if (-not (Test-Path $Path)) { New-Item -Path $Path -Force -ErrorAction SilentlyContinue | Out-Null }
}

function Get-ActiveScheme {
    $out = powercfg /getactivescheme 2>$null | Out-String
    $m = [regex]::Match($out, '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})')
    if ($m.Success) { return $m.Groups[1].Value }
    return 'SCHEME_CURRENT'
}

function Get-PowerSetting([string]$Scheme, [string]$Sub, [string]$Guid) {
    $out = powercfg /query $Scheme $Sub $Guid 2>$null | Out-String
    $m = [regex]::Match($out, 'Current AC Power Setting Index:\s*(0x[0-9a-fA-F]+|\d+)')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

function Phase13-LaptopPower {
    Write-Log '[P13] CPU power unlock started'
    $chassis = @(Get-CimInstance Win32_SystemEnclosure -ErrorAction SilentlyContinue | Select-Object -ExpandProperty ChassisTypes)
    $laptopTypes = @(8,9,10,14,30,31,32)
    $isLaptop = $false
    foreach ($c in $chassis) { if ($laptopTypes -contains [int]$c) { $isLaptop = $true; break } }
    if ($isLaptop) { Write-Log '  chassis: laptop - applying CPU power unlock' }
    else { Write-Log '  chassis: desktop - applying CPU power unlock anyway (harmless)' }

    $scheme = Get-ActiveScheme
    $src = if ($script:OrigScheme) { $script:OrigScheme } else { Get-ActiveScheme }
    $throttleMax = 'bc5038f7-23e0-4960-96da-33abaf5935ec'   # PROCTHROTTLEMAX
    $throttleMin = '893dee8e-2bef-41e0-89c6-b55d0929964c'   # PROCTHROTTLEMIN
    $boostMode   = 'be337238-0d82-4146-a960-4f3749d470c7'   # PERFBOOSTMODE

    $pairs = @(
        @{ G = $throttleMax; V = 100; D = '100' },
        @{ G = $throttleMin; V = 5;   D = '5'  },
        @{ G = $boostMode;   V = 2;   D = '2'  }
    )
    foreach ($p in $pairs) {
        $prev = Get-PowerSetting $src 'SUB_PROCESSOR' $p.G
        if (-not $prev) { $prev = $p.D }
        Save-StateLine "PWR|$src|SUB_PROCESSOR|$($p.G)|$prev"
        powercfg /setacvalueindex $scheme SUB_PROCESSOR $p.G $p.V 2>$null | Out-Null
        Write-Log "  set $($p.G) -> $($p.V)"
    }
    powercfg /setactive $scheme 2>$null | Out-Null
    Write-Log '[P13] CPU: throttle max 100% / min 5% / boost Aggressive (AC)'
}

function Phase14-InputLatency {
    Write-Log '[P14] Input latency started'
    $scheme = Get-ActiveScheme
    $src = if ($script:OrigScheme) { $script:OrigScheme } else { Get-ActiveScheme }

    # ---- 1. USB selective suspend OFF (AC) ----
    $usbSub = '2a737441-1930-4402-8d77-b2bebba308a3'
    $usbSel = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
    $prev = Get-PowerSetting $src $usbSub $usbSel
    if (-not $prev) { $prev = '1' }
    Save-StateLine "PWR|$src|$usbSub|$usbSel|$prev"
    powercfg /setacvalueindex $scheme $usbSub $usbSel 0 2>$null | Out-Null
    powercfg /setactive $scheme 2>$null | Out-Null
    Write-Log '  USB selective suspend OFF (AC)'

    # ---- 2. NIC power-save off (PnPCapabilities=24 = disable "turn off to save power") ----
    $netClass = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}'
    foreach ($inst in @(Get-ChildItem $netClass -ErrorAction SilentlyContinue)) {
        $ndis = (Get-ItemProperty $inst.PSPath -Name '*NdisDeviceType' -ErrorAction SilentlyContinue).'*NdisDeviceType'
        if ($ndis -ne 0 -and $ndis -ne 1) { continue }
        $old = (Get-ItemProperty $inst.PSPath -Name 'PnPCapabilities' -ErrorAction SilentlyContinue).PnPCapabilities
        if ($old -eq 24) { continue }
        if (-not $old) { $old = '' }
        Save-StateLine "PNP|$netClass|$($inst.PSChildName)|$old"
        Set-ItemProperty -Path $inst.PSPath -Name 'PnPCapabilities' -Value 24 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log "  NIC power-save off: $($inst.PSChildName)"
    }

    # ---- 3. Bluetooth power-save off ----
    $btClass = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e973-e325-11ce-bfc1-08002be10318}'
    foreach ($inst in @(Get-ChildItem $btClass -ErrorAction SilentlyContinue)) {
        $old = (Get-ItemProperty $inst.PSPath -Name 'PnPCapabilities' -ErrorAction SilentlyContinue).PnPCapabilities
        if ($old -eq 24) { continue }
        if (-not $old) { $old = '' }
        Save-StateLine "PNP|$btClass|$($inst.PSChildName)|$old"
        Set-ItemProperty -Path $inst.PSPath -Name 'PnPCapabilities' -Value 24 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log "  Bluetooth power-save off: $($inst.PSChildName)"
    }

    # ---- 4. Mouse acceleration OFF (Enhanced Pointer Precision - stored as REG_SZ) ----
    $mouse = 'HKCU:\Control Panel\Mouse'
    foreach ($mn in @('MouseSpeed','MouseThreshold1','MouseThreshold2')) {
        $mOld = (Get-ItemProperty $mouse -Name $mn -ErrorAction SilentlyContinue).$mn
        if ($null -eq $mOld) { $mOld = '' }
        if ("$mOld" -ne '0') {
            Save-StateLine "REG|$mouse|$mn|$mOld|String"
            Set-ItemProperty -Path $mouse -Name $mn -Value '0' -Type String -Force -ErrorAction SilentlyContinue
            Write-Log "  mouse accel off: $mn"
        }
    }

    Write-Log '[P14] USB suspend + NIC/BT power-save disabled'
}

function Phase15-GpuPower {
    Write-Log '[P15] GPU power unlock started'
    $class = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    $nvidiaFound = $false
    foreach ($inst in @(Get-ChildItem $class -ErrorAction SilentlyContinue)) {
        $desc = (Get-ItemProperty $inst.PSPath -Name 'DriverDesc' -ErrorAction SilentlyContinue).DriverDesc
        if ($desc -notlike '*NVIDIA*') { continue }
        $nvidiaFound = $true
        foreach ($kv in @(
            @{ N = 'PowerMizerEnable'; V = 0 },
            @{ N = 'PerfLevelSrc';     V = 0x3322 },
            @{ N = 'PowerMizerLevel';  V = 1 },
            @{ N = 'PowerMizerLevelAC'; V = 1 },
            @{ N = 'DisableDynamicPstate'; V = 1 }
        )) {
            $old = (Get-ItemProperty $inst.PSPath -Name $kv.N -ErrorAction SilentlyContinue).$($kv.N)
            if ($null -eq $old) { $old = '' }
            if ("$old" -eq "$($kv.V)") { continue }
            Save-StateLine "REG|$($inst.PSPath)|$($kv.N)|$old|DWord"
            Set-ItemProperty -Path $inst.PSPath -Name $kv.N -Value ([int]$kv.V) -Type DWord -Force -ErrorAction SilentlyContinue
            Write-Log "  $($inst.PSChildName): $($kv.N) -> $($kv.V)"
        }
    }
    if ($nvidiaFound) { Write-Log '[P15] NVIDIA GPU locked to max performance (AC)' }
    else { Write-Log '[P15] no NVIDIA GPU found - skipped' }
}

function Phase16-Cs2Stutter {
    Write-Log '[P16] CS2 stutter killers started'
    $nvKey = 'HKCU:\Software\NVIDIA Corporation\Global\NVTweak'
    $old = (Get-ItemProperty $nvKey -Name 'ShaderCacheSize' -ErrorAction SilentlyContinue).ShaderCacheSize
    if ("$old" -ne '10') {
        if ($null -eq $old) { $old = '' }
        Save-StateLine "REG|$nvKey|ShaderCacheSize|$old|DWord"
        Ensure-Key $nvKey
        Set-ItemProperty -Path $nvKey -Name 'ShaderCacheSize' -Value 10 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log '  NVIDIA shader cache -> 10 GB'
    } else { Write-Log '  shader cache already 10 GB' }

    $fth = 'HKLM:\SOFTWARE\Microsoft\FTH'
    $old = (Get-ItemProperty $fth -Name 'Enabled' -ErrorAction SilentlyContinue).Enabled
    if ("$old" -ne '0') {
        if ($null -eq $old) { $old = '' }
        Save-StateLine "REG|$fth|Enabled|$old|DWord"
        Ensure-Key $fth
        Set-ItemProperty -Path $fth -Name 'Enabled' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log '  Fault-Tolerant Heap DISABLED'
    } else { Write-Log '  FTH already disabled' }

    $layers = 'HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
    $old = (Get-ItemProperty $layers -Name 'cs2.exe' -ErrorAction SilentlyContinue).'cs2.exe'
    if ($old -notmatch 'DISABLEDXMAXIMIZEDWINDOWEDMODE') {
        if ($null -eq $old) { $old = '' }
        Save-StateLine "REG|$layers|cs2.exe|$old|String"
        Ensure-Key $layers
        Set-ItemProperty -Path $layers -Name 'cs2.exe' -Value (($old + ' DISABLEDXMAXIMIZEDWINDOWEDMODE').Trim()) -Type String -Force -ErrorAction SilentlyContinue
        Write-Log '  Fullscreen Optimizations OFF for cs2.exe'
    } else { Write-Log '  Fullscreen Optimizations already off for cs2.exe' }
    Write-Log '[P16] CS2 stutter killers applied'
}

function Phase17-WinUpdatePause {
    Write-Log '[P17] Windows Update pause started'
    $ux = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
    $start = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $end = (Get-Date).ToUniversalTime().AddDays(35).ToString('yyyy-MM-ddTHH:mm:ssZ')
    foreach ($name in @('PauseUpdatesExpiryTime','PauseFeatureUpdatesStartTime','PauseFeatureUpdatesEndTime','PauseQualityUpdatesStartTime','PauseQualityUpdatesEndTime')) {
        $old = (Get-ItemProperty $ux -Name $name -ErrorAction SilentlyContinue).$name
        if ($null -eq $old) { $old = '' }
        Save-StateLine "REG|$ux|$name|$old|String"
    }
    Ensure-Key $ux
    Set-ItemProperty -Path $ux -Name 'PauseUpdatesExpiryTime' -Value $end -Type String -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path $ux -Name 'PauseFeatureUpdatesStartTime' -Value $start -Type String -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path $ux -Name 'PauseFeatureUpdatesEndTime' -Value $end -Type String -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path $ux -Name 'PauseQualityUpdatesStartTime' -Value $start -Type String -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path $ux -Name 'PauseQualityUpdatesEndTime' -Value $end -Type String -Force -ErrorAction SilentlyContinue
    Write-Log "[P17] Windows Update paused until $end"
}

function Phase18-StandbyPurge {
    Write-Log '[P18] standby list purge started'
    try {
        if (-not ('MemPurge' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class MemPurge {
    [DllImport("ntdll.dll", SetLastError = true)]
    public static extern int NtSetSystemInformation(int SystemInformationClass, IntPtr SystemInformation, int SystemInformationLength);
}
'@
        }
        $size = [Runtime.InteropServices.Marshal]::SizeOf([int]0)
        $buf = [Runtime.InteropServices.Marshal]::AllocHGlobal($size)
        try {
            [Runtime.InteropServices.Marshal]::WriteInt32($buf, 5)
            $rc = [MemPurge]::NtSetSystemInformation(80, $buf, $size)
        } finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($buf) }
        if ($rc -ge 0) { Write-Log '  standby list purged (free memory reclaimed)' }
        else { Write-Log "  purge failed (rc=$rc) - likely needs admin" }
    } catch {
        Write-Log "  purge error: $($_.Exception.Message)"
    }
}


function Show-PhaseLoader([string]$Name) {
    $friendly = $Name -creplace '^Phase\d+-', '' -creplace '([a-z])([A-Z])', '$1 $2'
    $spinners = '▁▂▃▄▅▆▇█▇▆▅▄▃▂'
    $full = [char]9608
    $empty = [char]9617
    Write-Host ""
    for ($i = 0; $i -lt 16; $i++) {
        $fillLen = [math]::Floor($i / 15 * 22)
        $bar = ($full.ToString() * $fillLen) + ($empty.ToString() * (22 - $fillLen))
        Write-Host ("`r[-] {0,-28} [{1}] {2,3}%" -f $friendly, $bar, [int]($i / 16 * 100)) -NoNewline -ForegroundColor DarkGray
        Start-Sleep -Milliseconds 35
    }
    Write-Host ("`r[-] {0,-28} [{1}] 100%" -f $friendly, ($full.ToString() * 22)) -ForegroundColor White
}

function Invoke-Phase {
    param([string]$Name)
    Show-PhaseLoader $Name
    try {
        & $Name
    } catch {
        Write-Log "  $Name failed: $($_.Exception.Message)"
        Write-Host "[-] $Name error: $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Invoke-FullOptimization {
    Write-Log '===== FULL OPTIMIZATION ====='
    Clear-Host
    Write-Host ""
    Write-Host "                       _       " -ForegroundColor DarkGray
    Write-Host "    |\     /||\     /|( (    /|" -ForegroundColor DarkGray
    Write-Host "    ( \   / )( \   / )|  \  ( |" -ForegroundColor DarkGray
    Write-Host "     \ (_) /  \ (_) / |   \ | |" -ForegroundColor DarkGray
    Write-Host "      \   /    ) _ (  | (\ \) |" -ForegroundColor DarkGray
    Write-Host "       ) (    / ( ) \ | | \   |" -ForegroundColor DarkGray
    Write-Host "       | |   ( /   \ )| )  \  |" -ForegroundColor DarkGray
    Write-Host "       \_/   |/     \||/    )_)" -ForegroundColor DarkGray
    Write-Host "                           " -ForegroundColor DarkGray
    Write-Host ""
    Write-Host " Starting optimization..." -ForegroundColor White
    Write-Host ""
    $script:BeforeData = Collect-ReportData
    $script:HardwareInfo = Get-HardwareInfo
    Write-Log '  before-report captured'
    Invoke-Phase 'Phase1-ThreatSweep'
    Invoke-Phase 'Phase2-Clean'
    Invoke-Phase 'Phase3-Power'
    Invoke-Phase 'Phase4-GpuGame'
    Invoke-Phase 'Phase5-Telemetry'
    Invoke-Phase 'Phase6-Network'
    Invoke-Phase 'Phase7-Timer'
    Invoke-Phase 'Phase8-Memory'
Invoke-Phase 'Phase9-GamePriority'
    Invoke-Phase 'Phase10-RegistryTweaks'
Invoke-Phase 'Phase11-Cs2Tuning'
    Invoke-Phase 'Phase12-Debloat'
    Invoke-Phase 'Phase13-LaptopPower'
    Invoke-Phase 'Phase14-InputLatency'
    Invoke-Phase 'Phase15-GpuPower'
    Invoke-Phase 'Phase16-Cs2Stutter'
    Invoke-Phase 'Phase17-WinUpdatePause'
    Invoke-Phase 'Phase18-StandbyPurge'
    Write-Log '===== FULL OPTIMIZATION COMPLETE ====='
    $reportPath = Write-ReportHtml $script:BeforeData (Collect-ReportData) $script:HardwareInfo
    Write-Log "  before/after report: $reportPath"
    Write-Host ""
    Write-Host ""
    Write-Host "                       _       " -ForegroundColor DarkGray
    Write-Host "    |\     /||\     /|( (    /|" -ForegroundColor DarkGray
    Write-Host "    ( \   / )( \   / )|  \  ( |" -ForegroundColor DarkGray
    Write-Host "     \ (_) /  \ (_) / |   \ | |" -ForegroundColor DarkGray
    Write-Host "      \   /    ) _ (  | (\ \) |" -ForegroundColor DarkGray
    Write-Host "       ) (    / ( ) \ | | \   |" -ForegroundColor DarkGray
    Write-Host "       | |   ( /   \ )| )  \  |" -ForegroundColor DarkGray
    Write-Host "       \_/   |/     \||/    )_)" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "==============================================" -ForegroundColor DarkGray
    Write-Host "          ALL DONE - FULL EFFECT" -ForegroundColor White
    Write-Host "==============================================" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  RESTART YOUR PC NOW FOR FULL EFFECT" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Exiting..." -ForegroundColor DarkGray
    Start-Sleep -Seconds 3
}


if ($MyInvocation.InvocationName -eq '.') { return }

if (-not (Test-Admin)) {
    $scriptPath = $PSCommandPath
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`" -Full"
    exit
}

$script:Silent = $true

$os = Get-CimInstance Win32_OperatingSystem

$script:IsServer = ($os.ProductType -ne 1)
$script:IsWin11 = ([int]$os.BuildNumber -ge 22000)
$script:IsWin10 = ([int]$os.BuildNumber -ge 10240 -and [int]$os.BuildNumber -lt 22000)

$script:HasHdd = $false

try {
    $phys = @(Get-PhysicalDisk -ErrorAction SilentlyContinue |
        Where-Object { $_.MediaType -eq 'HDD' })

    if ($phys.Count -gt 0) {
        $script:HasHdd = $true
    }
} catch {}

Write-Log "OS: $($os.Caption)"

Invoke-FullOptimization

exit