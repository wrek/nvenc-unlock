# NVENC session-cap unlock for the Katana (RTX 5070 Laptop, driver 610.62)
# App-local road: patches a COPY of nvEncodeAPI64.dll and places it beside ffmpeg.
# System32 is never touched. Rollback = delete the DLL from the ffmpeg bin folder.
# BEFORE numbers already measured on this box (2026-12-02, stock): cap 12 sessions;
# concurrency 1/6/12/20 aggregate fps 342.1 / 452.3 / 457.8 / 434.8 (20 opened only 12).
# This script patches, then runs the AFTER benchmark with the same workload.
#
# Run:  powershell -ExecutionPolicy Bypass -File .\nvenc-unlock-610.62.ps1

$ErrorActionPreference = 'Stop'

# --- Facts measured on this machine (2026-12-02) ---
$DriverFolder   = '610.62'
$ExpectedVer    = '32.0.16.1062'
$DllName        = 'nvEncodeAPI64.dll'
$SystemDll      = "C:\Windows\System32\$DllName"
# Paths derive from the current user's profile, so the script works
# on any machine: ffmpeg and the work folder live under
# %USERPROFILE%\desk-work by default. Override $FfmpegBin or
# $WorkDir here (or set NVENC_FFMPEG_BIN / NVENC_WORK_DIR in the
# environment) if yours live somewhere else.
$DeskWork       = Join-Path $env:USERPROFILE 'desk-work'
$FfmpegBin      = if ($env:NVENC_FFMPEG_BIN) { $env:NVENC_FFMPEG_BIN } else { Join-Path $DeskWork 'ffmpeg\bin' }
$Ffmpeg         = Join-Path $FfmpegBin 'ffmpeg.exe'
$WorkDir        = if ($env:NVENC_WORK_DIR) { $env:NVENC_WORK_DIR } else { Join-Path $DeskWork 'nvenc-unlock' }
$BackupDir      = Join-Path $WorkDir 'backup'
$PatchUrl       = "https://raw.githubusercontent.com/keylase/nvidia-patch/master/win/win10_x64/$DriverFolder/nvencodeapi64.1337"
$PatchFile      = Join-Path $WorkDir "nvencodeapi64-$DriverFolder.1337"
$AppLocalDll    = Join-Path $FfmpegBin $DllName

function Fail($msg) { Write-Host "STOP: $msg" -ForegroundColor Red; exit 1 }

# --- Benchmark: fixed 1080p workload at several concurrency levels ---
# Each encode: 300 frames of testsrc2 1920x1080 @30fps via h264_nvenc.
function Run-Benchmark($label, $tag) {
    Write-Host ""
    Write-Host "=== BENCHMARK: $label ===" -ForegroundColor Cyan
    $logDir = Join-Path $WorkDir "bench-$tag"
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    $results = @()
    foreach ($conc in 1, 6, 12, 20) {
        $procs = @()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        for ($n = 1; $n -le $conc; $n++) {
            $log = Join-Path $logDir "c$conc-$n.log"
            $args = '-hide_banner -y -f lavfi -i testsrc2=duration=10:size=1920x1080:rate=30 -frames:v 300 -c:v h264_nvenc -f null -'
            $procs += Start-Process -FilePath $Ffmpeg -ArgumentList $args -RedirectStandardError $log -PassThru -NoNewWindow
        }
        $procs | Wait-Process
        $sw.Stop()
        $ok = 0; $refused = 0
        for ($n = 1; $n -le $conc; $n++) {
            $log = Join-Path $logDir "c$conc-$n.log"
            if ((Get-Content $log -Raw) -match 'OpenEncodeSessionEx failed') { $refused++ } else { $ok++ }
        }
        $secs = [math]::Round($sw.Elapsed.TotalSeconds, 2)
        $fps  = if ($sw.Elapsed.TotalSeconds -gt 0) { [math]::Round(($ok * 300) / $sw.Elapsed.TotalSeconds, 1) } else { 0 }
        Write-Host ("  concurrency {0,2}: opened {1,2}, refused {2,2}, wall {3,6}s, aggregate {4} fps" -f $conc, $ok, $refused, $secs, $fps)
        $results += [pscustomobject]@{ Concurrency = $conc; Opened = $ok; Refused = $refused; WallSeconds = $secs; AggregateFps = $fps }
    }
    return $results
}

# --- 1. Sanity checks ---
if (-not (Test-Path $SystemDll)) { Fail "Not found: $SystemDll" }
if (-not (Test-Path $Ffmpeg))    { Fail "Not found: $Ffmpeg" }

$ver = (Get-Item $SystemDll).VersionInfo.FileVersion
Write-Host "System DLL version: $ver (expected $ExpectedVer)"
if ($ver -ne $ExpectedVer) { Fail 'Driver version mismatch. This patch is version-specific; do not proceed.' }

New-Item -ItemType Directory -Force -Path $WorkDir, $BackupDir | Out-Null

# --- 2. Backup the original (once) ---
$BackupDll = Join-Path $BackupDir "$DllName.original-$ExpectedVer"
if (-not (Test-Path $BackupDll)) {
    Copy-Item $SystemDll $BackupDll
    Write-Host "Original backed up to: $BackupDll"
} else {
    Write-Host "Backup already exists: $BackupDll"
}
if ((Get-FileHash $BackupDll).Hash -ne (Get-FileHash $SystemDll).Hash) {
    Fail 'Backup does not match the system DLL. Aborting before any change.'
}

# --- 3. Get the .1337 patch data (fresh download wins; the URL path is win/win10_x64/...) ---
Write-Host "Downloading patch data: $PatchUrl"
Invoke-WebRequest -Uri $PatchUrl -OutFile $PatchFile
if (-not (Test-Path $PatchFile)) { Fail 'Patch download failed.' }

# --- 4. Parse the .1337 and apply to a copy, verifying every original byte ---
# x64dbg .1337 addresses are RVAs, not file offsets. The right shift is found from the
# first entry by testing which candidate offset holds the expected original byte,
# then that same shift must verify for every entry. Nothing is written on a mismatch.
$entries = @()
foreach ($line in Get-Content $PatchFile) {
    $t = $line.Trim()
    if ($t -eq '' -or $t.StartsWith('>') -or $t.StartsWith(';') -or $t.StartsWith('#')) { continue }
    if ($t -notmatch '^([0-9A-Fa-f]+)\s*:\s*([0-9A-Fa-f ]+?)\s*->\s*([0-9A-Fa-f ]+?)\s*$') {
        Write-Host "Skipping unrecognized line: $t" -ForegroundColor Yellow
        continue
    }
    $entries += [pscustomobject]@{
        Addr = [Convert]::ToInt64($Matches[1], 16)
        Orig = ($Matches[2].Trim() -split '\s+') | ForEach-Object { [Convert]::ToByte($_, 16) }
        New  = ($Matches[3].Trim() -split '\s+') | ForEach-Object { [Convert]::ToByte($_, 16) }
    }
}
if ($entries.Count -eq 0) { Fail 'No patch entries parsed. Check the patch file.' }

$bytes = [System.IO.File]::ReadAllBytes($BackupDll)
$shift = $null
foreach ($cand in 0, -0xC00, 0xC00) {
    $o = $entries[0].Addr + $cand
    if ($o -ge 0 -and $o -lt $bytes.Length -and $bytes[$o] -eq $entries[0].Orig[0]) { $shift = $cand; break }
}
if ($null -eq $shift) { Fail 'Could not locate the patch bytes in this DLL at any known offset shift. Nothing written.' }
Write-Host ("Offset shift resolved: {0} (0x{1:X})" -f $shift, [math]::Abs($shift))

foreach ($e in $entries) {
    if ($e.Orig.Count -ne $e.New.Count) { Fail 'Patch entry has mismatched byte counts.' }
    $off = $e.Addr + $shift
    for ($i = 0; $i -lt $e.Orig.Count; $i++) {
        if ($bytes[$off + $i] -ne $e.Orig[$i]) {
            Fail ("Original byte mismatch at file offset 0x{0:X} (expected {1:X2}, found {2:X2}). Wrong patch for this DLL; nothing installed." -f ($off + $i), $e.Orig[$i], $bytes[$off + $i])
        }
    }
    for ($i = 0; $i -lt $e.New.Count; $i++) { $bytes[$off + $i] = $e.New[$i] }
}
Write-Host "Patch entries applied and verified: $($entries.Count)"

$PatchedDll = Join-Path $WorkDir "$DllName.patched-$ExpectedVer"
[System.IO.File]::WriteAllBytes($PatchedDll, $bytes)
Write-Host "Patched copy written: $PatchedDll"

# --- 5. Install app-local beside ffmpeg ---
Copy-Item $PatchedDll $AppLocalDll -Force
Write-Host "Installed app-local: $AppLocalDll"
Write-Host 'Rollback any time: delete that file from the ffmpeg bin folder.'

# --- 6. AFTER benchmark, same workload as the recorded BEFORE run ---
$after = Run-Benchmark 'AFTER (patched DLL app-local)' 'after'

Write-Host ''
Write-Host '=== BEFORE (recorded 2026-12-02, stock) vs AFTER ===' -ForegroundColor Cyan
Write-Host '  concurrency  1: BEFORE opened  1 at 342.1 fps'
Write-Host '  concurrency  6: BEFORE opened  6 at 452.3 fps'
Write-Host '  concurrency 12: BEFORE opened 12 at 457.8 fps'
Write-Host '  concurrency 20: BEFORE opened 12 at 434.8 fps (8 refused, the cap)'
foreach ($a in $after) {
    Write-Host ("  AFTER concurrency {0,2}: opened {1,2} at {2} fps" -f $a.Concurrency, $a.Opened, $a.AggregateFps)
}
$capAfter = ($after | Where-Object { $_.Concurrency -eq 20 }).Opened
if ($capAfter -eq 20) {
    Write-Host 'UNLOCK CONFIRMED: all 20 concurrent NVENC sessions ran (stock cap was 12).' -ForegroundColor Green
} else {
    Write-Host "Concurrency-20 opened $capAfter of 20. The table above is the record; logs are under bench-after." -ForegroundColor Yellow
}
