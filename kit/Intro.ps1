<#
  Koroarch intro studio: records start-up animations from YOUR emulators, improves them on YOUR graphics card,
  and packs them for Arch. It never downloads a console's BIOS or boot ROM; those must come from your own consoles.
#>
param(
    [Parameter(Mandatory = $true)][ValidateSet('Status', 'Get', 'Put', 'SetRom', 'SetBios', 'SetDisc', 'NoDisc', 'Record', 'Make', 'Import', 'Forget', 'Export')][string]$Mode,
    [string]$Item = '',
    [string]$File = '',
    [double]$Start = -1,
    [double]$Length = 0
)
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
$Kit = Split-Path -Parent $MyInvocation.MyCommand.Path
$Dir = Join-Path (Split-Path -Parent $Kit) 'intro'
$Inv = [System.Globalization.CultureInfo]::InvariantCulture
$F = "$Dir\files"; $Clips = "$Dir\clips"; $Raw = "$Dir\raw"
foreach ($d in $Dir, $F, $Clips, $Raw) { New-Item -ItemType Directory -Force $d | Out-Null }
$Tool = @{ ffmpeg = "$Dir\ffmpeg\ffmpeg.exe"; rife = "$Dir\rife\rife-ncnn-vulkan.exe" }
# least and most: how long the animation can last. The real length is measured in each recording.
$Console = [ordered]@{
    xbox = @{ name = 'Xbox'; emu = "$Dir\xemu\xemu.exe"; bios = "$F\bios.bin"; rate = 48000; float = 0; least = 5; most = 14; seconds = 22; first = 14 }
    ps1  = @{ name = 'PlayStation'; emu = "$Dir\duckstation\duckstation-qt-x64-ReleaseLTCG.exe"; bios = "$F\ps1-bios.bin"; rate = 44100; float = 0; least = 5; most = 16; seconds = 26; first = 16 }
    ps2  = @{ name = 'PlayStation 2'; emu = "$Dir\pcsx2\pcsx2-qt.exe"; bios = "$F\ps2-bios.bin"; rate = 48000; float = 1; least = 5; most = 18; seconds = 30; first = 20 }
}
$Rom = "$F\mcpx.bin"; $Disk = "$F\xbox_hdd.qcow2"
# A clip from version 0.2 is kept and offered for improvement.
if ((Test-Path "$Dir\recording.mp4") -and -not (Test-Path "$Raw\xbox.mkv") -and -not (Test-Path "$Raw\old-xbox.txt")) { Copy-Item "$Dir\recording.mp4" "$Raw\xbox.mkv"; Set-Content "$Raw\old-xbox.txt" 'recorded by 0.2, without sound' }
$Opt = $null; if ($env:KOROARCH_REQUEST) { $Opt = $env:KOROARCH_REQUEST | ConvertFrom-Json }; $env:KOROARCH_REQUEST = $null
function Get-Opt { param([string]$Name, $Default) if ($Opt -and $null -ne $Opt.$Name) { return $Opt.$Name }; return $Default }
function Get-Shape { param([string]$Id) if ($Opt -and $Opt.shape -and $Opt.shape.$Id) { return "$($Opt.shape.$Id)" }; return 'fill' }

function Send { param([hashtable]$Data) [Console]::Out.WriteLine('@@' + ($Data | ConvertTo-Json -Compress -Depth 5)); [Console]::Out.Flush() }
function Step { param([string]$Text, [int]$Percent) Send @{ type = 'step'; text = $Text; percent = $Percent } }

$Curl = Join-Path $env:SystemRoot 'System32\curl.exe'
$GitHub = 'https://github.com'

# Uses GitHub's ordinary download links. Its API is limited to 60 requests an hour per internet address and then answers 403.
function Get-LatestTag { param([string]$Repo)
    $u = & $Curl -sIL --max-time 30 -o NUL -w '%{url_effective}' "$GitHub/$Repo/releases/latest"
    if ("$u" -match '/releases/tag/([^/?#\s]+)$') { return $Matches[1] }
    return ''
}
function Get-Published { param([string]$Repo, [string]$Tag, [string]$Name)
    # The release page lists each file with its SHA-256. If the page changes, the file is still checked by opening it.
    $html = (& $Curl -sL --max-time 30 "$GitHub/$Repo/releases/expanded_assets/$Tag") -join "`n"
    $i = $html.IndexOf("/$Name`"")
    if ($i -lt 0) { return '' }
    $rest = $html.Substring($i, [math]::Min(6000, $html.Length - $i)); $next = $rest.IndexOf('/releases/download/', 1)
    if ($next -gt 0) { $rest = $rest.Substring(0, $next) }
    if ($rest -match 'sha256:([0-9a-f]{64})') { return $Matches[1] }
    return ''
}
function Get-File { param([string[]]$Urls, [string]$Out, [string]$Label, [string]$Sha = '')
    $why = ''
    foreach ($url in $Urls) {
        Remove-Item $Out -Force -ErrorAction SilentlyContinue
        $head = (& $Curl -sIL --max-time 30 $url) -join "`n"; $size = 0
        $lm = [regex]::Matches($head, '(?im)^content-length:\s*(\d+)'); if ($lm.Count) { $size = [int64]$lm[$lm.Count - 1].Groups[1].Value }
        $code = Join-Path $Dir 'http.txt'
        $proc = Start-Process $Curl -ArgumentList "-fL -sS --retry 3 -w %{http_code} -o `"$Out`" `"$url`"" -PassThru -NoNewWindow -RedirectStandardOutput $code
        $null = $proc.Handle
        while (-not $proc.HasExited) {
            Start-Sleep -Milliseconds 400
            if (Test-Path $Out) {
                $h = (Get-Item $Out).Length; $of = ''; $pc = 50
                if ($size -gt 0) { $of = " of $([math]::Round($size / 1MB))"; $pc = [int](95 * [math]::Min(1, $h / $size)) }
                Step "Downloading ${Label}: $([math]::Round($h / 1MB))$of MB" $pc
            }
        }
        $http = "$(Get-Content $code -ErrorAction SilentlyContinue)".Trim()
        if ($proc.ExitCode -eq 0 -and (Test-Path $Out)) {
            if ($Sha -and (Get-FileHash $Out -Algorithm SHA256).Hash -ne $Sha) { Remove-Item $Out -Force; throw "$Label does not match its published checksum. Try again." }
            return
        }
        $why = "answer $http from $(([uri]$url).Host), curl code $($proc.ExitCode)"
    }
    throw "$Label could not be downloaded ($why). Open its web page, download it in your browser, then use 'Choose file' here."
}
function Assert-Disk { param([string]$Path)
    $b = New-Object byte[] 4; $fs = [System.IO.File]::OpenRead((Resolve-Path -LiteralPath $Path).ProviderPath)
    try { [void]$fs.Read($b, 0, 4) } finally { $fs.Dispose() }
    if ($b[0] -ne 0x51 -or $b[1] -ne 0x46 -or $b[2] -ne 0x49 -or $b[3] -ne 0xFB) { throw 'This is not a qcow2 hard disk image.' }
}
function Get-Item2 { param([string]$Name)
    switch ($Name) {
        'xemu' {
            $repo = 'xemu-project/xemu'; $tag = Get-LatestTag $repo
            if (-not $tag) {
                $page = (& $Curl -sL --max-time 30 'https://xemu.app/docs/download/') -join "`n"
                if ($page -match 'xemu-(\d+(?:\.\d+)+)-windows-x86_64\.zip') { $tag = "v$($Matches[1])" } else { $tag = 'v0.8.141' }
            }
            $n = "xemu-$($tag.TrimStart('v'))-windows-x86_64.zip"
            Get-File @("$GitHub/$repo/releases/download/$tag/$n", "$GitHub/$repo/releases/latest/download/$n", "$GitHub/$repo/releases/download/$tag/xemu-win-x86_64-release.zip") "$Dir\xemu.zip" 'xemu' (Get-Published $repo $tag $n)
            Expand-To "$Dir\xemu.zip" 'xemu.exe' "$Dir\xemu"
        }
        'disk' {
            $repo = 'xemu-project/xemu-dashboard'; $tag = Get-LatestTag $repo; $sha = ''
            if ($tag) { $sha = Get-Published $repo $tag 'xbox_hdd.qcow2' }
            Get-File @("$GitHub/$repo/releases/latest/download/xbox_hdd.qcow2") "$F\disk.part" 'Hard disk image' $sha
            Assert-Disk "$F\disk.part"; Move-Item "$F\disk.part" $Disk -Force
        }
        'ps1' {
            $repo = 'stenzek/duckstation'; $n = 'duckstation-windows-x64-release.zip'
            Get-File @("$GitHub/$repo/releases/download/latest/$n", "$GitHub/$repo/releases/latest/download/$n") "$Dir\duckstation.zip" 'DuckStation' (Get-Published $repo 'latest' $n)
            Expand-To "$Dir\duckstation.zip" 'duckstation-qt-x64-ReleaseLTCG.exe' "$Dir\duckstation"
        }
        'ps2' {
            $repo = 'PCSX2/pcsx2'; $tag = Get-LatestTag $repo; if (-not $tag) { $tag = 'v2.8.2' }
            $n = "pcsx2-$tag-windows-x64-Qt.7z"
            Get-File @("$GitHub/$repo/releases/download/$tag/$n", "$GitHub/$repo/releases/download/v2.8.2/pcsx2-v2.8.2-windows-x64-Qt.7z") "$Dir\pcsx2.7z" 'PCSX2' (Get-Published $repo $tag $n)
            Expand-To "$Dir\pcsx2.7z" 'pcsx2-qt.exe' "$Dir\pcsx2"
        }
        'ffmpeg' {
            $repo = 'BtbN/FFmpeg-Builds'; $n = 'ffmpeg-master-latest-win64-gpl.zip'
            Get-File @("$GitHub/$repo/releases/download/latest/$n") "$Dir\ffmpeg.zip" 'Video tool' (Get-Published $repo 'latest' $n)
            Expand-To "$Dir\ffmpeg.zip" 'ffmpeg.exe' "$Dir\ffmpeg"
        }
        'rife' {
            Get-File @("$GitHub/nihui/rife-ncnn-vulkan/releases/download/20221029/rife-ncnn-vulkan-20221029-windows.zip") "$Dir\rife.zip" 'Frame creator' ''
            Expand-To "$Dir\rife.zip" 'rife-ncnn-vulkan.exe' "$Dir\rife"
        }
        default { throw "Unknown download: $Name" }
    }
}
function Set-Item2 { param([string]$Name, [string]$Path)
    $exe = @{ xemu = 'xemu.exe'; ps1 = 'duckstation-qt-x64-ReleaseLTCG.exe'; ps2 = 'pcsx2-qt.exe'; ffmpeg = 'ffmpeg.exe'; rife = 'rife-ncnn-vulkan.exe' }
    $to = @{ xemu = 'xemu'; ps1 = 'duckstation'; ps2 = 'pcsx2'; ffmpeg = 'ffmpeg'; rife = 'rife' }
    if ($Name -eq 'disk') { Assert-Disk $Path; Copy-Item -LiteralPath $Path $Disk -Force; return }
    if (-not $exe[$Name]) { throw "Unknown file: $Name" }
    $copy = "$Dir\chosen$([System.IO.Path]::GetExtension($Path))"
    Copy-Item -LiteralPath $Path $copy -Force
    Expand-To $copy $exe[$Name] "$Dir\$($to[$Name])"
}
function Expand-To { param([string]$Zip, [string]$Exe, [string]$Target)
    Step "Unpacking" 97
    $t = "$Dir\unpack"; Remove-Item $t -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $t | Out-Null
    if ([System.IO.Path]::GetExtension($Zip) -eq '.zip') { Expand-Archive -LiteralPath $Zip -DestinationPath $t -Force }
    else {
        # Windows' own tar also opens .7z files.
        & (Join-Path $env:SystemRoot 'System32\tar.exe') -xf $Zip -C $t
        if ($LASTEXITCODE -ne 0) { throw 'Windows could not open the .7z file. Unpack it yourself, make a .zip of the folder, and pick that with Choose file.' }
    }
    $e = Get-ChildItem $t -Recurse -Filter $Exe | Select-Object -First 1
    if (-not $e) { throw "$Exe was not inside the download." }
    Remove-Item $Target -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $Target | Out-Null
    Copy-Item "$($e.Directory.FullName)\*" $Target -Recurse -Force
    Remove-Item $t, $Zip -Recurse -Force
}
function Get-Disc { param([string]$Id) $p = "$F\$Id-disc.txt"; if (Test-Path $p) { $d = "$(Get-Content -LiteralPath $p -Encoding UTF8 -TotalCount 1)"; if ($d -and (Test-Path -LiteralPath $d)) { return $d } }; return '' }
function Send-Status {
    $s = @{ type = 'intro'; ffmpeg = (Test-Path $Tool.ffmpeg); rife = (Test-Path $Tool.rife); rom = (Test-Path $Rom); disk = (Test-Path $Disk); consoles = @{}; clips = @() }
    foreach ($id in $Console.Keys) {
        $c = $Console[$id]
        $s.consoles[$id] = @{ emu = (Test-Path $c.emu); bios = (Test-Path $c.bios); raw = (Test-Path "$Raw\$id.mkv"); rawPath = "$Raw\$id.mkv"; disc = [System.IO.Path]::GetFileName((Get-Disc $id)) }
    }
    foreach ($c in @(Get-ChildItem $Clips -Filter *.mp4 | Sort-Object Name)) {
        $info = ''; if (Test-Path "$Clips\$($c.BaseName).txt") { $info = "$(Get-Content "$Clips\$($c.BaseName).txt" -TotalCount 1)" }
        $s.clips += @{ id = $c.BaseName; path = $c.FullName; info = $info }
    }
    Send $s
}
# Runs the studio inside Koroarch.exe and passes its messages on. Returns the last message of the wanted type.
function Invoke-Studio { param([string]$Command, [hashtable]$Set, [string]$Want)
    if (-not $env:KOROARCH_EXE) { throw 'Start this from the Koroarch window.' }
    $line = @('--studio', $Command) + @($Set.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" })
    $quoted = ($line | ForEach-Object { '"' + ("$_" -replace '\\$', '\\') + '"' }) -join ' '
    $psi = New-Object System.Diagnostics.ProcessStartInfo $env:KOROARCH_EXE, $quoted
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.CreateNoWindow = $true; $psi.StandardOutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $p = [System.Diagnostics.Process]::Start($psi); $found = $null; $bad = ''
    while ($null -ne ($l = $p.StandardOutput.ReadLine())) {
        if (-not $l.StartsWith('@@')) { continue }
        $m = $l.Substring(2) | ConvertFrom-Json
        if ($m.type -eq 'studio-error') { $bad = $m.text; continue }
        if ($m.type -eq $Want) { $found = $m }
        if ($m.type -eq 'step') { [Console]::Out.WriteLine($l); [Console]::Out.Flush() }
    }
    $p.WaitForExit()
    if ($bad) { throw $bad }
    if ($p.ExitCode -ne 0 -or ($Want -and -not $found)) { throw "The studio stopped without a result (code $($p.ExitCode))." }
    return $found
}
function Num { param([double]$n) return $n.ToString('0.######', $Inv) }
function Write-Text { param([string]$Path, [string]$Text) New-Item -ItemType Directory -Force (Split-Path -Parent $Path) | Out-Null; [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false))) }

# Each emulator gets its own settings beside its program (portable mode), so your normal emulator settings are not touched.
# "edges" is how many times sharper than the console the picture is drawn before it is reduced to your screen: that removes jagged edges.
function Get-Start { param([string]$Id)
    $c = $Console[$Id]; $home2 = Split-Path -Parent $c.emu; $wide = (Get-Shape $Id) -eq 'wide'
    $level = [int](Get-Opt 'edges' 2); if ($level -lt 0 -or $level -gt 2) { $level = 2 }
    $disc = Get-Disc $Id
    switch ($Id) {
        'xbox' {
            $scale = (4, 7, 10)[$level]; $aspect = '4x3'; if ($wide) { $aspect = '16x9' }
            Write-Text "$home2\xemu.toml" @"
[general]
show_welcome = false
skip_boot_anim = false
[general.updates]
check = false
[display.quality]
surface_scale = $scale
[display.window]
fullscreen_on_startup = true
fullscreen_exclusive = false
vsync = true
[display.ui]
show_menubar = false
show_notifications = false
hide_cursor = true
fit = 'scale'
aspect_ratio = '$aspect'
[sys.files]
bootrom_path = '$Rom'
flashrom_path = '$($c.bios)'
hdd_path = '$Disk'
"@
            return @()
        }
        'ps1' {
            # ShowOSDMessages hides only information. Warnings, such as the one about anti-aliasing, need a duration of 0.
            $scale = (5, 9, 16)[$level]; $msaa = (2, 4, 8)[$level]; $aspect = '4:3'; if ($wide) { $aspect = '16:9' }
            Write-Text "$home2\portable.txt" ''
            New-Item -ItemType Directory -Force "$home2\bios" | Out-Null; Copy-Item $c.bios "$home2\bios\bios.bin" -Force
            Write-Text "$home2\settings.ini" @"
[Main]
SettingsVersion = 3
SetupWizardIncomplete = false
EmulationSpeed = 1
StartFullscreen = true
ConfirmPowerOff = false
SaveStateOnExit = false
EnableDiscordPresence = false
HideCursorInFullscreen = true
InhibitScreensaver = true
[AutoUpdater]
CheckAtStartup = false
[BIOS]
SearchDirectory = bios
PathNTSCU = bios.bin
PathNTSCJ = bios.bin
PathPAL = bios.bin
PatchFastBoot = false
[GPU]
Renderer = Automatic
ResolutionScale = $scale
Multisamples = $msaa
PerSampleShading = true
DitheringMode = TrueColor
TextureFilter = JINC2
PGXPEnable = true
WidescreenHack = $("$wide".ToLower())
[Display]
AspectRatio = $aspect
CropMode = Overscan
Scaling = Lanczos
VSync = true
ShowOSDMessages = false
ShowStatusIndicators = false
OSDErrorDuration = 0
OSDWarningDuration = 0
OSDInfoDuration = 0
OSDQuickDuration = 0
[Audio]
Backend = SDL
OutputVolume = 100
"@
            if ($disc) { return @('-batch', '-fullscreen', '-slowboot', '--', $disc) }
            return @('-batch', '-fullscreen', '-bios')
        }
        'ps2' {
            $scale = (4, 7, 12)[$level]; $aspect = '4:3'; if ($wide) { $aspect = '16:9' }
            Write-Text "$home2\portable.ini" ''; Write-Text "$home2\portable.txt" ''
            New-Item -ItemType Directory -Force "$home2\bios" | Out-Null; Copy-Item $c.bios "$home2\bios\ps2-bios.bin" -Force
            # Parts of a BIOS dump that belong together: PCSX2 finds them by name.
            foreach ($x in 'rom1', 'rom2', 'erom', 'mec') { if (Test-Path "$F\ps2-bios.$x") { Copy-Item "$F\ps2-bios.$x" "$home2\bios\ps2-bios.$x" -Force } }
            Invoke-Studio 'memory' @{ bios = $c.bios; out = "$home2\bios\ps2-bios.nvm" } '' | Out-Null
            Write-Text "$home2\inis\PCSX2.ini" @"
[UI]
SettingsVersion = 1
SetupWizardIncomplete = false
StartFullscreen = true
ConfirmShutdown = false
HideMouseCursor = true
InhibitScreensaver = true
PauseOnFocusLoss = false
[AutoUpdater]
CheckAtStartup = false
[Folders]
Bios = bios
[Logging]
EnableFileLogging = true
EnableTimestamps = true
EnableEEConsole = true
EnableIOPConsole = true
[Filenames]
BIOS = ps2-bios.bin
[EmuCore]
EnableFastBoot = false
WarnAboutUnsafeSettings = false
[Framerate]
NominalScalar = 1
[SPU2/Output]
Backend = SDL
ExpansionMode = Disabled
OutputVolume = 100
StandardVolume = 100
[EmuCore/GS]
Renderer = -1
upscale_multiplier = $scale
AspectRatio = $aspect
VsyncEnable = true
linear_present_mode = 1
OsdMessagesPos = 0
OsdPerformancePos = 0
OsdShowIndicators = false
"@
            if ($disc) { return @('-portable', '-batch', '-nogui', '-logfile', "$Raw\ps2-log.txt", '-fullscreen', '-slowboot', '--', $disc) }
            return @('-portable', '-batch', '-nogui', '-fullscreen', '-bios')
        }
    }
}
# AMD's software shows "press ALT+R" in a corner each time a game starts, on top of the picture being recorded.
# It is closed with AMD's own command and started again afterwards. The display driver itself keeps running.
$AmdMark = "$Dir\amd-paused.txt"; $AmdNames = 'RadeonSoftware', 'AMDRSServ', 'AMDRSSrcExt'
function Get-AmdProcess { return @(Get-Process -Name $AmdNames -ErrorAction SilentlyContinue) }
function Suspend-Amd {
    $run = @(Get-AmdProcess); if (-not $run.Count) { return }
    $tool = Join-Path $env:ProgramFiles 'AMD\CNext\CNext\cncmd.exe'
    $at = $run | Where-Object { $_.Path } | Select-Object -First 1
    if ($at) { $near = Join-Path (Split-Path -Parent $at.Path) 'cncmd.exe'; if (Test-Path -LiteralPath $near) { $tool = $near } }
    if (-not (Test-Path -LiteralPath $tool)) { return }   # without it, AMD's software could not be started again
    Step "Pausing AMD's notifications" 4
    Set-Content -LiteralPath $AmdMark $tool -Encoding UTF8
    try { Start-Process -FilePath $tool -ArgumentList 'exit' -WindowStyle Hidden } catch { }
    for ($i = 0; $i -lt 16 -and @(Get-AmdProcess).Count; $i++) { Start-Sleep -Milliseconds 500 }
    Get-AmdProcess | Stop-Process -Force -ErrorAction SilentlyContinue
}
function Resume-Amd {
    if (-not (Test-Path -LiteralPath $AmdMark)) { return }
    $tool = "$(Get-Content -LiteralPath $AmdMark -Encoding UTF8 -TotalCount 1)"
    Remove-Item -LiteralPath $AmdMark -Force
    if ($tool -and (Test-Path -LiteralPath $tool)) { try { Start-Process -FilePath $tool -ArgumentList 'restart' -WindowStyle Hidden } catch { } }
}
function Invoke-Record { param([string]$Id)
    $c = $Console[$Id]; if (-not $c) { throw "Unknown console: $Id" }
    if (-not (Test-Path $Tool.ffmpeg)) { throw 'Missing: the video tool.' }
    if (-not (Test-Path $c.emu)) { throw 'Missing: the emulator.' }
    if (-not (Test-Path $c.bios)) { throw "Missing: the BIOS of your $($c.name)." }
    if ($Id -eq 'xbox') { foreach ($k in @($Rom, 'your boot ROM'), @($Disk, 'the hard disk image')) { if (-not (Test-Path $k[0])) { throw "Missing: $($k[1])." } } }
    # With a game disc, the console shows its own logo after the first screen, so everything lasts longer.
    $screens = 1; $seconds = $c.seconds; $most = $c.most; $first = $c.first
    if (Get-Disc $Id) { $screens = 2; $seconds += 14; $most = 28; $first += 10 }
    $a = @(Get-Start $Id); $home2 = Split-Path -Parent $c.emu
    Suspend-Amd
    try {
    # The first run prepares the graphics card's programs. Without it, the recording itself would stutter.
    Step "Practice run, so the emulator stutters now and not later ($first seconds). Do not touch the PC." 8
    $run = @{ exe = $c.emu; dir = $home2; args = ($a -join '|') }
    # The emulator's sound comes straight to Koroarch, so no speaker has to be on.
    $line = @{ rate = $c.rate; float = $c.float }; if ($Id -eq 'xbox') { $line.sdl = "$Kit\tools\SDL3.dll" }
    $t = Invoke-Studio 'practice' ($run + $line + @{ seconds = $first }) 'practiced'
    if (-not $t.direct) { $line = @{} }   # then it is recorded from the Windows output
    Start-Sleep -Seconds 2
    $r = Invoke-Studio 'record' ($run + $line + @{ ffmpeg = $Tool.ffmpeg; out = "$Raw\$Id.new.mkv"; work = $Raw; seconds = $seconds }) 'recorded'
    $silent = $r.silent
    } finally { Resume-Amd }
    Move-Item "$Raw\$Id.new.mkv" "$Raw\$Id.mkv" -Force; Remove-Item "$Raw\old-$Id.txt" -Force -ErrorAction SilentlyContinue
    Set-Content "$Raw\$Id.shape.txt" (Get-Shape $Id)
    $t = Invoke-Studio 'cut' @{ ffmpeg = $Tool.ffmpeg; in = "$Raw\$Id.mkv"; shape = (Get-Shape $Id); after = (Num $r.after); least = $c.least; most = $most; screens = $screens; console = $Id } 'trim'
    $why = ''
    if (-not $t.logo) {
        $why = 'The logo did not appear after the first screen. Check that the game and the BIOS are from the same region, and record again.'
        if ($Id -eq 'ps2' -and (Test-Path "$Raw\ps2-log.txt") -and -not (Select-String -LiteralPath "$Raw\ps2-log.txt" -Pattern 'ELF Loading: .*(cdrom|PS2LOGO)' -Quiet)) {
            $why = "The PlayStation 2 did not start the game. PCSX2 wrote down why in $Raw\ps2-log.txt"
        }
    }
    if ($silent) { $why = "No sound was recorded. Turn a speaker on, make sure Windows is not muted, and record again. $why".Trim() }
    Send @{ type = 'trim'; why = $why; console = $Id; start = $t.start; length = $t.length; sure = $t.sure; logo = $t.logo }
    Invoke-Make $Id $t.start $t.length
}
function Invoke-Make { param([string]$Id, [double]$From, [double]$For, [string]$Source = '')
    $screen = 1; $in = "$Raw\$Id.mkv"; if ($Source) { $in = $Source; $screen = 0 }
    if (-not (Test-Path -LiteralPath $in)) { throw 'There is no recording yet.' }
    if (-not $Source -and (Test-Path "$Raw\$Id.shape.txt")) {
        # A widescreen recording and a 4:3 one hold different pictures, so one cannot be turned into the other.
        $was = "$(Get-Content "$Raw\$Id.shape.txt" -TotalCount 1)"
        if (($was -eq 'wide') -ne ((Get-Shape $Id) -eq 'wide')) { throw 'This picture shape needs a new recording.' }
    }
    $set = @{ ffmpeg = $Tool.ffmpeg; in = $in; out = "$Clips\$Id.mp4"; work = $Raw; start = (Num $From); length = (Num $For); width = 0; height = 0
        fps = [int](Get-Opt 'fps' 60); shape = (Get-Shape $Id); smooth = [int][bool](Get-Opt 'smooth' $true); gpu = [int][bool](Get-Opt 'gpu' $true); screen = $screen; console = $Id }
    if (Test-Path $Tool.rife) { $set.rife = $Tool.rife }
    $r = Invoke-Studio 'make' $set 'clip'
    $sound = 'with sound'; if (-not $r.sound) { $sound = 'no sound' }
    $made = ''; if ($r.created) { $made = ", $($r.created) in-between pictures created" }; if ($r.repaired) { $made += ", $($r.repaired) stutters repaired" }
    Set-Content "$Clips\$Id.txt" "$($r.width)x$($r.height), $($r.fps) fps, $((Num $r.seconds)) seconds, $sound$made" -Encoding UTF8
}
function Get-SafeName { param([string]$Name) $n = ($Name -replace '[^A-Za-z0-9_-]+', '-').Trim('-').ToLower(); if (-not $n) { $n = 'intro' }; if ($n.Length -gt 30) { $n = $n.Substring(0, 30) }; return $n }
function Export-Intros { param([string]$To)
    $all = @(Get-ChildItem $Clips -Filter *.mp4); if (-not $all.Count) { throw 'There are no finished clips to export yet.' }
    if (-not (Test-Path -LiteralPath $To -PathType Container)) { throw 'That folder does not exist.' }
    Step 'Packing the installer for Arch' 30
    $b = "$Dir\export\koroarch-intros"; Remove-Item "$Dir\export" -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force "$b\clips" | Out-Null
    Copy-Item "$Kit\payload\arch\intro\*" $b -Recurse -Force
    foreach ($c in $all) { Copy-Item $c.FullName "$b\clips\" }
    $vol = [int](Get-Opt 'volume' 60); $vol = [math]::Max(0, [math]::Min(100, $vol)); $on = [int][bool](Get-Opt 'sound' $true)
    $st = [System.IO.File]::ReadAllText("$b\settings") -replace '(?m)^volume=.*$', "volume=$vol" -replace '(?m)^sound=.*$', "sound=$on"
    Write-Text "$b\settings" $st
    $sums = Get-ChildItem $b -Recurse -File | ForEach-Object { "$((Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower())  ./$($_.FullName.Substring($b.Length + 1).Replace('\', '/'))" }
    Write-Text "$b\SHA256SUMS" (($sums -join "`n") + "`n")
    Step 'Packing the installer for Arch' 60
    $out = Join-Path $To 'koroarch-intros.tar.gz'
    & (Join-Path $env:SystemRoot 'System32\tar.exe') -czf $out -C "$Dir\export" 'koroarch-intros'
    if ($LASTEXITCODE -ne 0) { throw 'The package could not be written. Check the free space in that folder.' }
    Remove-Item "$Dir\export" -Recurse -Force
    Send @{ type = 'exported'; path = $out; count = $all.Count; mb = [math]::Round((Get-Item -LiteralPath $out).Length / 1MB) }
}

try {
    Resume-Amd   # only does something if Koroarch was closed in the middle of a recording
    switch ($Mode) {
        'Get' { Get-Item2 $Item }
        'Put' { Set-Item2 $Item $File }
        'SetRom' {
            $md5 = (Get-FileHash -LiteralPath $File -Algorithm MD5).Hash.ToLower()
            if ($md5 -eq '196a5f59a13382c185636e691d6c323d') { throw 'This boot ROM dump is a few bytes off (a known bad dump). Dump it again.' }
            if ((Get-Item -LiteralPath $File).Length -ne 512) { throw 'A boot ROM is exactly 512 bytes. This file is something else.' }
            if ($md5 -ne 'd49c52a4102f6df7bcf8d0617ac475ed') { throw 'This is not a good MCPX 1.0 boot ROM dump, which is the one xemu needs.' }
            Copy-Item -LiteralPath $File $Rom -Force
        }
        'SetBios' {
            $n = (Get-Item -LiteralPath $File).Length
            switch ($Item) {
                'xbox' { if ($n -ne 256KB -and $n -ne 512KB -and $n -ne 1MB) { throw 'An Xbox BIOS file is 256 KB, 512 KB or 1 MB. This file is something else.' } }
                'ps1' { if ($n -ne 512KB) { throw 'A PlayStation BIOS is exactly 512 KB. This file is something else.' } }
                'ps2' { if ($n -lt 2MB -or $n -gt 8MB) { throw 'A PlayStation 2 BIOS is usually 4 MB. This file is something else.' } }
                default { throw "Unknown console: $Item" }
            }
            Copy-Item -LiteralPath $File $Console[$Item].bios -Force
            if ($Item -eq 'ps2') {
                $stem = Join-Path (Split-Path -Parent $File) ([System.IO.Path]::GetFileNameWithoutExtension($File))
                foreach ($x in 'rom1', 'rom2', 'erom', 'mec') {
                    Remove-Item -LiteralPath "$F\ps2-bios.$x" -Force -ErrorAction SilentlyContinue
                    foreach ($from in "$stem.$x", "$File.$x") { if (Test-Path -LiteralPath $from) { Copy-Item -LiteralPath $from "$F\ps2-bios.$x" -Force; break } }
                }
            }
        }
        'SetDisc' { if ($Item -notin 'ps1', 'ps2') { throw "Unknown console: $Item" }; Set-Content -LiteralPath "$F\$Item-disc.txt" $File -Encoding UTF8 }
        'NoDisc' { if ($Item -notin 'ps1', 'ps2') { throw "Unknown console: $Item" }; Set-Content -LiteralPath "$F\$Item-disc.txt" '' }
        'Record' { Invoke-Record $Item }
        'Make' { Invoke-Make $Item $Start $Length }
        'Import' {
            if (-not (Test-Path $Tool.ffmpeg)) { throw 'Download the video tool first.' }
            $id = $Item; if (-not $id) { $id = Get-SafeName ([System.IO.Path]::GetFileNameWithoutExtension($File)) }
            Invoke-Make $id 0 0 $File
        }
        'Forget' { $id = Get-SafeName $Item; New-Item -ItemType Directory -Force "$Dir\removed" | Out-Null; foreach ($x in 'mp4', 'txt') { if (Test-Path "$Clips\$id.$x") { Move-Item "$Clips\$id.$x" "$Dir\removed\" -Force } } }
        'Export' { Export-Intros $File }
    }
    Send-Status
    Send @{ type = 'done'; mode = 'intro' }
    exit 0
} catch {
    Send @{ type = 'error'; text = "$($_.Exception.Message)"; where = "line $($_.InvocationInfo.ScriptLineNumber)" }
    Send-Status
    exit 1
}
