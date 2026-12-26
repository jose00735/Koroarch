<#
  Koroarch engine. The Koroarch app runs this script; you can also run it yourself from an administrator PowerShell:
    .\Engine.ps1 -Mode Check
    Get-Content request.json -Raw | .\Engine.ps1 -Mode Install
    .\Engine.ps1 -Mode Upgrade
    .\Engine.ps1 -Mode Undo
  Install reads one JSON object from KOROARCH_REQUEST or standard input, so your password is never written to disk in clear text.
#>
param(
    [Parameter(Mandatory = $true)][ValidateSet('Check', 'Install', 'Upgrade', 'Undo', 'Hash')][string]$Mode,
    [int]$SizeGB = 60
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false); [Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
$Kit = Split-Path -Parent $MyInvocation.MyCommand.Path
$Work = Split-Path -Parent $Kit
$StateFile = Join-Path $Work 'state.json'
. (Join-Path $Kit 'lib.ps1')
. (Join-Path $Kit 'Existing.ps1')

$MB = 1MB; $GB = 1GB
$StageBytes = 4 * $GB
$LinuxGuid = '{0fc63daf-8483-4772-8e79-3d69d8477de4}'
$EspGuid = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'

function Send { param([hashtable]$Data) [Console]::Out.WriteLine('@@' + ($Data | ConvertTo-Json -Compress -Depth 5)); [Console]::Out.Flush() }
function Step { param([string]$Text, [int]$Percent) Send @{ type = 'step'; text = $Text; percent = $Percent } }
function Note { param([string]$Text) Send @{ type = 'log'; text = $Text } }
function Check { param([string]$Id, [string]$Title, [ValidateSet('ok', 'warn', 'fail')][string]$Status, [string]$Detail) Send @{ type = 'check'; id = $Id; title = $Title; status = $Status; detail = $Detail } }
function Invoke-Native { param([string]$Exe, [string[]]$Arguments)
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = & $Exe @Arguments 2>&1 | ForEach-Object { "$_" }; $code = $LASTEXITCODE } finally { $ErrorActionPreference = $old }
    if ($code -ne 0) { throw "$Exe failed ($code): $($out -join ' ')" }
    return $out
}
function Save-State { param($State) $State | ConvertTo-Json -Depth 5 | Set-Content -Path $StateFile -Encoding UTF8 }

function Get-Layout {
    $letter = $env:SystemDrive.TrimEnd(':')
    $c = Get-Partition -DriveLetter $letter
    $disk = Get-Disk -Number $c.DiskNumber
    $esp = @(Get-Partition | Where-Object { $_.IsSystem -and "$($_.GptType)" -eq $EspGuid })
    return @{ C = $c; Disk = $disk; Esp = $esp; Letter = $letter; Volume = (Get-Volume -DriveLetter $letter) }
}
function Test-SecureBootOn { try { return [bool](Confirm-SecureBootUEFI) } catch { return $false } }

function Invoke-Checks { param([int]$Size)
    $bad = 0
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($admin) { Check 'admin' 'Administrator rights' 'ok' 'Granted' } else { Check 'admin' 'Administrator rights' 'fail' 'Start the app as administrator.'; return 1 }

    if ("$env:firmware_type" -eq 'UEFI') { Check 'uefi' 'UEFI start-up' 'ok' 'This PC starts in UEFI mode.' }
    else { Check 'uefi' 'UEFI start-up' 'fail' 'Windows starts in legacy BIOS mode. This installer needs UEFI.'; $bad++ }

    if (Test-SecureBootOn) {
        $db = [System.Text.Encoding]::ASCII.GetString([byte[]](Get-SecureBootUEFI -Name db).Bytes)
        if ($db.Contains('Microsoft Corporation UEFI CA 2011')) { Check 'sb' 'Secure Boot' 'ok' 'On, and it accepts Linux loaders signed by Microsoft. It stays on.' }
        else { Check 'sb' 'Secure Boot' 'fail' "On, but the BIOS does not trust Microsoft's third-party key (UEFI CA 2011). In the BIOS, set Secure Boot to Standard and restore the factory keys."; $bad++ }
    } else { Check 'sb' 'Secure Boot' 'warn' 'Off. The installation still works, and Arch will be ready for when you turn it on.' }

    $script:Existing = Find-Existing
    $has = $script:Existing.state -ne 'none'
    $l = Get-Layout
    if ("$($l.Disk.PartitionStyle)" -eq 'GPT') { Check 'gpt' 'Disk format' 'ok' "$($l.Disk.FriendlyName), GPT" }
    else { Check 'gpt' 'Disk format' 'fail' 'The Windows disk is not GPT.'; $bad++ }

    if ($l.Esp.Count -eq 1) {
        $ev = $l.Esp[0] | Get-Volume
        $el = Mount-Esp
        try { $other = (Test-Path "${el}:\EFI\ubuntu") -or (Test-Path "${el}:\EFI\ArchLinux") } finally { Dismount-Esp $el }
        if ($other -and -not $has) { Check 'esp' 'Boot partition' 'fail' 'Another Linux (EFI\ubuntu or EFI\ArchLinux) is already set up on this PC. Koroarch would overwrite its boot menu, so it stops here.'; $bad++ }
        elseif ($ev -and $ev.SizeRemaining -gt 12MB) { Check 'esp' 'Boot partition' 'ok' "$([math]::Round($ev.SizeRemaining / 1MB)) MB free, 6 MB needed" }
        else { Check 'esp' 'Boot partition' 'fail' 'Less than 12 MB is free on the EFI partition.'; $bad++ }
    } else { Check 'esp' 'Boot partition' 'fail' "Expected one EFI partition in use, found $($l.Esp.Count)."; $bad++ }

    $blOn = $false; $blText = 'Off'
    try {
        $bl = Get-CimInstance -Namespace 'root/cimv2/Security/MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -Filter "DriveLetter='$($l.Letter):'" -ErrorAction Stop
        if ($bl) {
            $conv = Invoke-CimMethod -InputObject $bl -MethodName GetConversionStatus
            if ($bl.ProtectionStatus -ne 0 -or $conv.ConversionStatus -ne 0) { $blOn = $true }
        }
    } catch { $blText = 'Not available on this edition, so not in use' }
    if ($blOn) { Check 'bl' 'BitLocker' 'fail' "Drive $($l.Letter): is encrypted. Changing the start-up would ask for your recovery key. Turn off Device Encryption or BitLocker in Settings, wait until it finishes, and check again."; $bad++ }
    else { Check 'bl' 'BitLocker' 'ok' $blText }

    $need = $Size * $GB
    $free = $l.Volume.SizeRemaining
    $freeText = "$([math]::Round($free / 1GB)) GB free on $($l.Letter):"
    if ($has) { Check 'free' 'Free space' 'ok' "$freeText. Arch already has its own space." }
    elseif ($free -lt $need + 25 * $GB) { Check 'free' 'Free space' 'fail' "$freeText. $Size GB for Arch plus 25 GB to spare are needed."; $bad++ }
    else {
        $sup = Get-PartitionSupportedSize -DriveLetter $l.Letter
        if ($l.C.Size - $sup.SizeMin -lt $need) {
            $can = [math]::Floor(($l.C.Size - $sup.SizeMin) / 1GB)
            Check 'free' 'Free space' 'warn' "$freeText, but Windows can only give up $can GB right now because some files cannot be moved. The installer turns off hibernation first, which usually fixes this."
        } else { Check 'free' 'Free space' 'ok' $freeText }
    }
    if ("$($l.Volume.HealthStatus)" -ne 'Healthy') { Check 'health' 'Disk health' 'fail' 'Windows reports a problem on this drive. Run chkdsk first.'; $bad++ }
    else { Check 'health' 'Disk health' 'ok' 'Healthy' }

    $ver = $script:Existing.version; if ($ver) { $ver = " (version $ver)" }
    switch ($script:Existing.state) {
        'unfinished' { Check 'prev' 'Earlier installation' 'warn' "Prepared$ver, but Arch has not started installing yet. The Install page can upgrade it." }
        'stopped' { Check 'prev' 'Earlier installation' 'warn' "Arch started installing$ver but did not finish. The Install page can upgrade it, so it continues with what is already downloaded." }
        'installed' { Check 'prev' 'Earlier installation' 'warn' 'Arch is installed. The Install page can upgrade the Koroarch part of it.' }
        'broken' { Check 'prev' 'Earlier installation' 'fail' 'An earlier preparation was cut off halfway. Use "Remove Arch" first; it gives the space back to Windows.'; $bad++ }
    }

    $cable = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' -and "$($_.PhysicalMediaType)" -eq '802.3' })
    $ssid = ''
    if ($cable.Count) { Check 'net' 'Internet for the installer' 'ok' 'Network cable connected' }
    else {
        $w = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' -and "$($_.PhysicalMediaType)" -match '802\.11' } | Select-Object -First 1
        if ($w) { $p = Get-NetConnectionProfile -InterfaceIndex $w.ifIndex -ErrorAction SilentlyContinue; if ($p) { $ssid = "$($p.Name)" } }
        Check 'net' 'Internet for the installer' 'warn' 'No cable found. Enter your Wi-Fi name and password on the Account page, or plug in a cable.'
    }
    $gpu = (Get-CimInstance Win32_VideoController | Select-Object -ExpandProperty Name) -join ', '
    $cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1 -ExpandProperty Name)
    if ($gpu -match 'Radeon|AMD') { Check 'gpu' 'Hardware' 'ok' "$("$cpu".Trim()), $gpu" }
    else { Check 'gpu' 'Hardware' 'warn' "$("$cpu".Trim()), $gpu. This build was prepared for AMD graphics." }
    Send @{ type = 'facts'; wired = [bool]$cable.Count; ssid = $ssid; secureboot = (Test-SecureBootOn); installed = $has; existing = $script:Existing.state; existingVersion = "$($script:Existing.version)"; newVersion = (Get-NewVersion) }
    return $bad
}

function ConvertTo-BashValue { param([string]$Text) return "'" + $Text.Replace("'", "'\''") + "'" }
function Write-Unix { param([string]$Path, [string]$Text) [System.IO.File]::WriteAllText($Path, $Text.Replace("`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false))) }

function Get-ArchIso { param([string]$Dir)
    $base = 'https://geo.mirror.pkgbuild.com/iso/latest'
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    $sums = (Invoke-Native $curl @('-fsSL', '--retry', '4', "$base/sha256sums.txt")) -join "`n"
    $m = [regex]::Match($sums, '(?m)^([0-9a-f]{64})\s+(archlinux-\d{4}\.\d{2}\.\d{2}-x86_64\.iso)\s*$')
    if (-not $m.Success) { throw 'The Arch download list could not be read.' }
    $hash = $m.Groups[1].Value; $name = $m.Groups[2].Value; $iso = Join-Path $Dir $name
    for ($try = 1; $try -le 2; $try++) {
        if (-not (Test-Path $iso)) {
            Note "Downloading $name"
            $part = "$iso.part"
            $head = (Invoke-Native $curl @('-fsSLI', "$base/$name")) -join "`n"
            $lm = [regex]::Matches($head, '(?im)^content-length:\s*(\d+)'); $len = 0
            if ($lm.Count) { $len = [int64]$lm[$lm.Count - 1].Groups[1].Value }
            $proc = Start-Process $curl -ArgumentList "-fL -sS --retry 5 -C - -o `"$part`" $base/$name" -PassThru -WindowStyle Hidden
            $null = $proc.Handle   # keeps the exit code readable
            while (-not $proc.HasExited) {
                Start-Sleep -Milliseconds 700
                if ($len -and (Test-Path $part)) { $have = (Get-Item $part).Length; Step "Downloading Arch Linux: $([math]::Round($have / 1MB)) of $([math]::Round($len / 1MB)) MB" (5 + [int](33 * [math]::Min(1, $have / $len))) }
            }
            if ($proc.ExitCode -ne 0) { throw "The download stopped (curl $($proc.ExitCode)). Check your connection and try again; it continues where it left off." }
            Move-Item $part $iso
        }
        if ((Get-FileHash $iso -Algorithm SHA256).Hash -eq $hash) { Note 'The download matches its published SHA-256 checksum.'; return $iso }
        Remove-Item $iso -Force
    }
    throw 'The Arch image is damaged after two downloads. Try again later.'
}

function Get-FreeLetter { foreach ($x in 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z', 'R', 'Q', 'P') { if (-not (Test-Path "${x}:\") -and -not (Get-Volume -DriveLetter $x -ErrorAction SilentlyContinue)) { return $x } }; throw 'No free drive letter.' }

function Mount-Esp { $x = Get-FreeLetter; Invoke-Native (Join-Path $env:SystemRoot 'System32\mountvol.exe') @("${x}:", '/S') | Out-Null; return $x }
function Dismount-Esp { param([string]$Letter) & (Join-Path $env:SystemRoot 'System32\mountvol.exe') "${Letter}:" /D | Out-Null }

function Install-Arch {
    $json = $env:KOROARCH_REQUEST; $env:KOROARCH_REQUEST = $null   # set by the app; never written to disk
    if (-not $json) { $json = [Console]::In.ReadToEnd() }
    $req = $json | ConvertFrom-Json; $json = $null
    foreach ($f in 'user', 'host', 'password', 'sizeGB', 'locale', 'keymap', 'xkb', 'kernel', 'grubDefault', 'quake') { if (-not "$($req.$f)") { throw "Missing setting: $f" } }
    if ($req.user -cnotmatch '^[a-z_][a-z0-9_-]{0,30}$') { throw 'The user name is not valid.' }
    if ($req.host -notmatch '^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$') { throw 'The computer name is not valid.' }
    $size = [int]$req.sizeGB
    if ($size -lt 40 -or $size -gt 500) { throw 'The size must be between 40 and 500 GB.' }

    Step 'Checking this PC again' 2
    if ((Invoke-Checks $size) -gt 0) { throw 'A check failed. Nothing was changed.' }
    if ($script:Existing.state -ne 'none') { throw 'Arch is already set up on this PC. Upgrade it instead, or use Remove Arch first. Nothing was changed.' }

    Step 'Downloading Arch Linux (about 1.5 GB)' 5
    $iso = Get-ArchIso $Work

    Step 'Creating your personal Secure Boot key' 40
    $key = New-OwnerKey "Koroarch key of $($req.host)"

    Step 'Turning off hibernation and Fast Startup' 42
    Invoke-Native (Join-Path $env:SystemRoot 'System32\powercfg.exe') @('/hibernate', 'off') | Out-Null

    Step "Taking $size GB from Windows" 45
    $l = Get-Layout
    $c = $l.C
    $sup = Get-PartitionSupportedSize -DriveLetter $l.Letter
    $end = [math]::Floor(($c.Offset + $c.Size - $size * $GB) / $MB) * $MB
    $newSize = $end - $c.Offset
    if ($newSize -lt $sup.SizeMin) { throw "Windows can only give up $([math]::Floor(($c.Size - $sup.SizeMin) / 1GB)) GB because some files cannot be moved. Temporarily turn off System Protection and the page file, restart, and try again. Nothing was changed." }
    $state = [ordered]@{ version = 1; diskNumber = $c.DiskNumber; diskId = "$($l.Disk.UniqueId)"; oldSize = $c.Size; root = ''; stage = ''; entry = ''; esp = $false }
    Save-State $state
    Resize-Partition -DriveLetter $l.Letter -Size $newSize

    Step 'Creating the two Arch partitions' 52
    $total = [math]::Floor(($c.Offset + $c.Size - $end) / $MB) * $MB
    $rootBytes = $total - $StageBytes
    $root = New-Partition -DiskNumber $c.DiskNumber -Offset $end -Size $rootBytes -GptType $LinuxGuid
    $state.root = "$($root.Guid)"; Save-State $state
    $stage = New-Partition -DiskNumber $c.DiskNumber -Offset ($root.Offset + $root.Size) -Size $StageBytes -GptType '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'
    $state.stage = "$($stage.Guid)"; Save-State $state
    $null = $stage | Format-Volume -FileSystem FAT32 -NewFileSystemLabel 'ARCHSTAGE' -Confirm:$false
    $sl = Get-FreeLetter
    $stage | Set-Partition -NewDriveLetter $sl
    $S = "${sl}:"

    Step 'Copying the installer' 56
    $img = Mount-DiskImage -ImagePath $iso -PassThru
    try {
        $il = ($img | Get-Volume).DriveLetter
        for ($i = 0; -not $il -and $i -lt 20; $i++) { Start-Sleep -Milliseconds 500; $il = (Get-DiskImage -ImagePath $iso | Get-Volume).DriveLetter }
        if (-not $il) { throw 'Windows did not open the Arch image.' }
        Copy-Item "${il}:\arch" "$S\" -Recurse -Force
    } finally { Dismount-DiskImage -ImagePath $iso | Out-Null }
    Get-ChildItem "$S\arch" -Recurse | Where-Object { -not $_.PSIsContainer -and $_.IsReadOnly } | ForEach-Object { $_.IsReadOnly = $false }

    Step 'Signing the installer with your key' 74
    $vm = "$S\arch\boot\x86_64\vmlinuz-linux"
    Add-EfiSignature $vm "$vm.signed" $key
    Remove-Item $vm -Force; Rename-Item "$vm.signed" 'vmlinuz-linux'
    [System.IO.File]::WriteAllBytes("$S\ENROLL_THIS_KEY.cer", $key.Der)

    Step 'Writing your decisions for the installer' 80
    $ai = "$S\archinst"
    Copy-Item (Join-Path $Kit 'payload\arch') $ai -Recurse -Force
    New-Item -ItemType Directory -Force "$ai\theme" | Out-Null
    Copy-Item (Join-Path $Kit 'payload\theme\matrix') "$ai\theme\matrix" -Recurse -Force
    Copy-Item "$S\ENROLL_THIS_KEY.cer" $ai
    Write-Unix "$ai\mok.key" (Get-RsaPrivatePem $key.Rsa)
    Write-Unix "$ai\mok.crt" (ConvertTo-Pem 'CERTIFICATE' $key.Der)
    Copy-Clips $req $ai
    $esp = $l.Esp[0]
    $vars = [ordered]@{
        ROOT_PARTUUID = $state.root.Trim('{}').ToLower(); STAGE_PARTUUID = $state.stage.Trim('{}').ToLower(); ESP_PARTUUID = "$($esp.Guid)".Trim('{}').ToLower()
        ROOT_BYTES = "$($root.Size)"; USER_NAME = $req.user; HOST_NAME = $req.host; PASS_HASH = (Get-Sha512Crypt $req.password)
        TIMEZONE = 'America/Bogota'; LOCALE = $req.locale; KEYMAP = $req.keymap; XKB_LAYOUT = $req.xkb
        KERNEL = $req.kernel; GRUB_DEFAULT = $req.grubDefault; QUAKE = $req.quake
        KOROUI = "$([int][bool]$req.koroui)"
        CLAUDE_CODE = "$([int][bool]$req.claudeCode)"; CLAUDE_DESKTOP = "$([int][bool]$req.claudeDesktop)"; CLAUDE_WEB = "$([int][bool]$req.claudeWeb)"
        WIFI_SSID = "$($req.wifiName)"; WIFI_PASS = "$($req.wifiPassword)"
    }
    Write-Unix "$ai\answers.env" ((($vars.GetEnumerator() | ForEach-Object { "$($_.Key)=$(ConvertTo-BashValue "$($_.Value)")" }) -join "`n") + "`n")
    $id = [guid]::NewGuid().ToString('N')
    Write-Unix "$ai\$id.id" "koroarch`n"

    Step 'Adding the boot menu next to Windows' 86
    $el = Mount-Esp; $E = "${el}:"
    try {
        if (Test-Path "$E\EFI\ubuntu") { throw 'Another Linux (EFI\ubuntu) is already installed on this PC. Remove it first.' }
        $state.esp = $true; Save-State $state
        New-Item -ItemType Directory -Force "$E\EFI\ArchLinux", "$E\EFI\ubuntu" | Out-Null
        foreach ($f in 'shimx64.efi', 'grubx64.efi', 'mmx64.efi') { Copy-Item (Join-Path $Kit "payload\boot\$f") "$E\EFI\ArchLinux\$f" -Force }
        $cfg = [System.IO.File]::ReadAllText((Join-Path $Kit 'payload\boot\stage-grub.cfg'))
        Write-Unix "$E\EFI\ubuntu\grub.cfg" $cfg.Replace('@ID@', $id).Replace('@STAGE@', $vars.STAGE_PARTUUID)
        foreach ($f in 'shimx64.efi', 'grubx64.efi', 'mmx64.efi') {
            if ((Get-FileHash "$E\EFI\ArchLinux\$f").Hash -ne (Get-FileHash (Join-Path $Kit "payload\boot\$f")).Hash) { throw "$f was not copied correctly." }
        }
    } finally { Dismount-Esp $el }

    Step 'Setting the start-up order' 92
    $bcd = Join-Path $env:SystemRoot 'System32\bcdedit.exe'
    Invoke-Native $bcd @('/export', (Join-Path $Work 'bcd-backup')) | Out-Null
    $out = (Invoke-Native $bcd @('/copy', '{bootmgr}', '/d', 'Arch Linux and Windows')) -join ' '
    $m = [regex]::Match($out, '\{[0-9a-fA-F-]{36}\}')
    if (-not $m.Success) { throw 'Windows did not create the boot entry.' }
    $state.entry = $m.Value; Save-State $state
    Invoke-Native $bcd @('/set', $m.Value, 'path', '\EFI\ArchLinux\shimx64.efi') | Out-Null
    Invoke-Native $bcd @('/set', '{fwbootmgr}', 'displayorder', $m.Value, '/addfirst') | Out-Null

    Remove-PartitionAccessPath -DiskNumber $stage.DiskNumber -PartitionNumber $stage.PartitionNumber -AccessPath "$S\" -ErrorAction SilentlyContinue
    Remove-Item $iso -Force -ErrorAction SilentlyContinue
    Step 'Ready. Restart to install Arch.' 100
    Send @{ type = 'done'; mode = 'install' }
}

function Undo-Arch {
    if (-not (Test-Path $StateFile)) { throw 'Nothing to remove: Koroarch has no record of an installation on this PC.' }
    $st = Get-Content $StateFile -Raw | ConvertFrom-Json
    $bcd = Join-Path $env:SystemRoot 'System32\bcdedit.exe'
    Step 'Making Windows start directly again' 10
    if ($st.entry) {
        try { Invoke-Native $bcd @('/set', '{fwbootmgr}', 'displayorder', '{bootmgr}', '/addfirst') | Out-Null } catch { Note "$_" }
        try { Invoke-Native $bcd @('/delete', $st.entry) | Out-Null } catch { Note "The boot entry was already gone." }
    }
    if ($st.esp) {
        $el = Mount-Esp
        try { foreach ($d in 'ArchLinux', 'ubuntu') { $p = "${el}:\EFI\$d"; if (Test-Path $p) { Remove-Item $p -Recurse -Force } } } finally { Dismount-Esp $el }
    }

    Step 'Deleting the Arch partitions' 40
    $letter = $env:SystemDrive.TrimEnd(':')
    $c = Get-Partition -DriveLetter $letter
    $disk = Get-Disk -Number $c.DiskNumber
    if ("$($disk.UniqueId)" -ne $st.diskId) { throw 'The Windows disk is not the one Koroarch changed. Nothing was deleted.' }
    foreach ($g in @($st.stage, $st.root)) {
        if (-not $g) { continue }
        $p = Get-Partition -DiskNumber $c.DiskNumber | Where-Object { "$($_.Guid)" -eq $g }
        if (-not $p) { Note "Partition $g was already gone."; continue }
        if ($p.IsBoot -or $p.IsSystem -or $p.Offset -le $c.Offset) { throw 'Safety stop: that partition belongs to Windows.' }
        Remove-Partition -DiskNumber $p.DiskNumber -PartitionNumber $p.PartitionNumber -Confirm:$false
    }
    Step 'Giving the space back to Windows' 75
    $max = (Get-PartitionSupportedSize -DriveLetter $letter).SizeMax
    $target = [math]::Min([uint64]$max, [uint64]$st.oldSize)
    if ($target -gt (Get-Partition -DriveLetter $letter).Size) { Resize-Partition -DriveLetter $letter -Size $target }
    Remove-Item $StateFile -Force
    Step 'Arch was removed. Windows has its space back.' 100
    Send @{ type = 'done'; mode = 'undo' }
}

try {
    switch ($Mode) {
        'Check' { $n = Invoke-Checks $SizeGB; Send @{ type = 'done'; mode = 'check'; failed = $n } }
        'Install' { Install-Arch }
        'Upgrade' { Update-Arch }
        'Undo' { Undo-Arch }
        'Hash' { [Console]::Out.WriteLine((Get-Sha512Crypt ([Console]::In.ReadToEnd().TrimEnd("`r", "`n")))) }
    }
    exit 0
} catch {
    Send @{ type = 'error'; text = "$($_.Exception.Message)"; where = "line $($_.InvocationInfo.ScriptLineNumber)" }
    exit 1
}
