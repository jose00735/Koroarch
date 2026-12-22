# Finding and upgrading an earlier Koroarch installation. Loaded by Engine.ps1.

function Get-PartitionByGuid { param([int]$DiskNumber, [string]$Guid)
    if (-not $Guid) { return $null }
    return Get-Partition -DiskNumber $DiskNumber | Where-Object { "$($_.Guid)" -eq $Guid } | Select-Object -First 1
}

function Use-Stage { param($Partition, [scriptblock]$Do)   # runs $Do with a drive path to the installer partition
    if ("$($Partition.DriveLetter)" -match '^[A-Za-z]$') { return & $Do "$($Partition.DriveLetter):" }
    $x = Get-FreeLetter
    Add-PartitionAccessPath -DiskNumber $Partition.DiskNumber -PartitionNumber $Partition.PartitionNumber -AccessPath "${x}:\"
    try { return & $Do "${x}:" }
    finally { Remove-PartitionAccessPath -DiskNumber $Partition.DiskNumber -PartitionNumber $Partition.PartitionNumber -AccessPath "${x}:\" -ErrorAction SilentlyContinue }
}

function Test-Stage { param($Partition)
    if (-not $Partition) { return $false }
    $v = $Partition | Get-Volume -ErrorAction SilentlyContinue
    return [bool]($v -and "$($v.FileSystemLabel)" -eq 'ARCHSTAGE')
}

function Copy-Clips { param($Request, [string]$To)
    $n = 0
    foreach ($c in @($Request.clips)) { if ("$c" -and (Test-Path -LiteralPath $c)) { New-Item -ItemType Directory -Force "$To\clips" | Out-Null; Copy-Item -LiteralPath $c "$To\clips\" -Force; $n++ } }
    if ($n) { Note "$n intro clips were included." }
}
function Get-NewVersion { return "$(Get-Content (Join-Path $Kit 'payload\arch\VERSION') -TotalCount 1)".Trim() }

# Recognises Koroarch on the disk when this Windows has no record of it, and only if there is no doubt.
function Get-RecordFromDisk { param($Layout)
    if ($Layout.Esp.Count -ne 1) { return $null }
    $el = Mount-Esp
    try {
        $shim = "${el}:\EFI\ArchLinux\shimx64.efi"
        $ours = (Test-Path $shim) -and ((Get-FileHash $shim).Hash -eq (Get-FileHash (Join-Path $Kit 'payload\boot\shimx64.efi')).Hash)
    } finally { Dismount-Esp $el }
    if (-not $ours) { return $null }
    $after = @(Get-Partition -DiskNumber $Layout.C.DiskNumber | Where-Object { $_.Offset -gt $Layout.C.Offset } | Sort-Object Offset)
    $linux = @($after | Where-Object { "$($_.GptType)" -eq $LinuxGuid })
    if ($linux.Count -ne 1) { return $null }
    $next = $after | Where-Object { $_.Offset -eq $linux[0].Offset + $linux[0].Size } | Select-Object -First 1
    if (-not $next) { return $null }
    if (-not (Test-Stage $next) -and "$($next.GptType)" -ne '{0657fd6d-a4ab-43c4-84e5-0933c84b4f4f}') { return $null }
    return [pscustomobject]@{ version = 1; diskNumber = $Layout.C.DiskNumber; diskId = "$($Layout.Disk.UniqueId)"; oldSize = $Layout.C.Size + $linux[0].Size + $next.Size
        root = "$($linux[0].Guid)"; stage = "$($next.Guid)"; entry = ''; esp = $true }
}

function Find-Existing {
    # state: none | unfinished (never started) | stopped (started, not finished) | installed | broken
    $none = @{ state = 'none'; version = '' }
    $l = Get-Layout
    if (Test-Path $StateFile) { $st = Get-Content $StateFile -Raw | ConvertFrom-Json }
    else {
        $st = Get-RecordFromDisk $l
        if (-not $st) { return $none }
        Save-State $st
    }
    $root = Get-PartitionByGuid $l.C.DiskNumber $st.root
    $stage = Get-PartitionByGuid $l.C.DiskNumber $st.stage
    if (-not $st.root -and -not $st.stage -and -not $st.entry -and $l.C.Size -ge $st.oldSize) {
        # Shrinking failed and the disk was never changed, so the record is worthless.
        Remove-Item $StateFile -Force
        return $none
    }
    if (-not $root -or -not $st.esp) { return @{ state = 'broken'; version = ''; record = $st } }
    $res = @{ state = 'installed'; version = ''; record = $st; root = $root; stage = $stage; layout = $l }
    if (Test-Stage $stage) {
        $info = Use-Stage $stage { param($d)
            $v = ''; if (Test-Path "$d\archinst\VERSION") { $v = "$(Get-Content "$d\archinst\VERSION" -TotalCount 1)".Trim() }
            @{ answers = (Test-Path "$d\archinst\answers.env"); started = (Test-Path "$d\archinst\STARTED"); version = $v } }
        if ($info.answers) { if ($info.started) { $res.state = 'stopped' } else { $res.state = 'unfinished' } }
        $res.version = $info.version
    }
    return $res
}

function Set-BashValue { param([string]$Text, [string]$Name, [string]$Value)
    $keep = @($Text -split "`n" | Where-Object { $_ -and -not $_.StartsWith("$Name=") })
    return ((@($keep) + "$Name=$(ConvertTo-BashValue $Value)") -join "`n") + "`n"
}

function Copy-Kit { param([string]$To)
    New-Item -ItemType Directory -Force "$To\theme" | Out-Null
    Get-ChildItem (Join-Path $Kit 'payload\arch') -Force | Copy-Item -Destination $To -Recurse -Force
    Copy-Item (Join-Path $Kit 'payload\theme\matrix') "$To\theme" -Recurse -Force
}

function Update-Installer { param($Existing, $Request)   # the installation has not finished: refresh the installer, keep the decisions
    Step 'Upgrading the installer and keeping your decisions' 30
    $id = Use-Stage $Existing.stage { param($d)
        $ai = "$d\archinst"
        foreach ($f in 'answers.env', 'mok.key', 'mok.crt', 'ENROLL_THIS_KEY.cer') { if (-not (Test-Path "$ai\$f")) { throw "The earlier installer is incomplete ($f is missing). Use Remove Arch and prepare it again." } }
        Copy-Kit $ai
        if ($Request -and "$($Request.wifiName)") {
            $answers = [System.IO.File]::ReadAllText("$ai\answers.env")
            $answers = Set-BashValue $answers 'WIFI_SSID' "$($Request.wifiName)"
            $answers = Set-BashValue $answers 'WIFI_PASS' "$($Request.wifiPassword)"
            Write-Unix "$ai\answers.env" $answers
            Note 'The Wi-Fi details were updated.'
        }
        if ($Request) { Copy-Clips $Request $ai }
        (Get-ChildItem $ai -Filter '*.id' | Select-Object -First 1).BaseName }
    if (-not $id) { throw 'The earlier installer has no identifier. Use Remove Arch and prepare it again.' }

    Step 'Upgrading the start menu' 75
    $el = Mount-Esp
    try {
        $cfg = [System.IO.File]::ReadAllText((Join-Path $Kit 'payload\boot\stage-grub.cfg'))
        Write-Unix "${el}:\EFI\ubuntu\grub.cfg" $cfg.Replace('@ID@', $id).Replace('@STAGE@', "$($Existing.record.stage)".Trim('{}').ToLower())
    } finally { Dismount-Esp $el }
    if ($Existing.record.entry) {
        try { Invoke-Native (Join-Path $env:SystemRoot 'System32\bcdedit.exe') @('/set', '{fwbootmgr}', 'displayorder', $Existing.record.entry, '/addfirst') | Out-Null }
        catch { Note "The start-up order was left as it is: $_" }
    }
}

function Send-UpgradeToArch { param($Existing)   # Windows cannot write to the Arch partition, so the files wait on the EFI partition
    Step 'Copying the upgrade where Arch can find it' 40
    $size = (Get-ChildItem (Join-Path $Kit 'payload\arch'), (Join-Path $Kit 'payload\theme') -Recurse -Force -File | Measure-Object Length -Sum).Sum
    if ((Get-Volume -Partition $Existing.layout.Esp[0]).SizeRemaining -lt $size * 2 + 5MB) { throw 'The EFI partition does not have enough free space for the upgrade files.' }
    $el = Mount-Esp
    try { Copy-Kit "${el}:\EFI\ArchLinux\upgrade" } finally { Dismount-Esp $el }
}

function Update-Arch {
    $json = $env:KOROARCH_REQUEST; $env:KOROARCH_REQUEST = $null
    $request = $null; if ($json) { $request = $json | ConvertFrom-Json }; $json = $null
    Step 'Looking at the existing installation' 5
    $ex = Find-Existing
    switch ($ex.state) {
        'none' { throw 'No Koroarch installation was found on this PC.' }
        'broken' { throw 'The earlier preparation was cut off halfway. Use Remove Arch first.' }
        'installed' { Send-UpgradeToArch $ex }
        default { Update-Installer $ex $request }
    }
    Step "Version $(Get-NewVersion) is in place." 100
    Send @{ type = 'done'; mode = 'upgrade'; existing = $ex.state }
}
