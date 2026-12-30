# NVENC Unlock for Driver 610.62 (Windows, app-local)

A PowerShell script that removes Nvidia's artificial NVENC concurrent-session cap on consumer GeForce cards, the safe way: it patches a **copy** of `nvEncodeAPI64.dll` and places it beside ffmpeg, where Windows loads it first for that application only. `System32` is never touched. Rollback is deleting one file.

Built and verified on an MSI Katana 15 HX with an RTX 5070 Laptop GPU (8 GB), driver 610.62, DLL file version 32.0.16.1062. Patch data comes from the [keylase/nvidia-patch](https://github.com/keylase/nvidia-patch) project (`win/win10_x64/610.62/nvencodeapi64.1337`), downloaded by the script at run time.

## What the script does

1. Verifies the system DLL is exactly version 32.0.16.1062 and stops if not. This patch is version-specific.
2. Backs up the original DLL and hash-checks the backup.
3. Downloads the `.1337` patch data from the keylase repo.
4. Resolves the x64dbg RVA-to-file-offset shift from the first patch entry, then verifies **every** original byte before writing anything. Any mismatch aborts with nothing installed.
5. Installs the patched copy beside ffmpeg (app-local load order).
6. Benchmarks 300 frames of 1080p NVENC encoding at concurrency 1, 6, 12, and 20, and prints the result.

## Measured results (this machine)

Workload: 300 frames, testsrc2 1920x1080 @ 30 fps, `h264_nvenc`, per encode.

| Concurrency | Before (stock) | After (patched) |
|---|---|---|
| 1 | opened 1, 342.1 fps | opened 1, 327.9 fps |
| 6 | opened 6, 452.3 fps | opened 6, 482.7 fps |
| 12 | opened 12, 457.8 fps | opened 12, 481.3 fps |
| 20 | opened 12, 8 refused, 434.8 fps | opened 20, 0 refused, 485.9 fps |

The stock consumer cap on this driver was 12 concurrent sessions. After the patch, all 20 test sessions ran, and aggregate throughput at full concurrency rose because sessions no longer queue behind the cap.

## Run it

```
powershell -ExecutionPolicy Bypass -File .\nvenc-unlock-610.62.ps1
```

Paths in the script derive from your own user profile: ffmpeg and the work directory default to `desk-work\ffmpeg\bin` and `desk-work\nvenc-unlock` under `%USERPROFILE%`. Override the variables at the top of the script, or set `NVENC_FFMPEG_BIN` / `NVENC_WORK_DIR`, if yours live somewhere else.

## Rollback

Delete `nvEncodeAPI64.dll` from the ffmpeg `bin` folder. The original also remains in the backup folder the script creates.

## Notes

- The unlock applies to programs that load the DLL from ffmpeg's folder. A system-wide patch is a different, riskier operation and is not what this script does.
- Credit for the patch data: the keylase/nvidia-patch contributors. This script is a careful installer and benchmark around their work.
