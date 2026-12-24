---
name: ram-leak-investigation
description: "CASE CLOSED 2026-08-19 - The 2023 AMD 780M driver caused a zombie process leak. Adrenalin 26.7.1 fixed it. Remaining work includes restoring OEM drivers and Vanguard and lowering the Docker cap."
metadata: 
  node_type: memory
  type: project
  originSessionId: 497128f3-349d-4f26-964b-e6246fb60619
  modified: 2026-08-19T15:36:09.356Z
---

CONCLUSION (2026-08-19, CASE CLOSED). The cause was AMD Radeon 780M driver v31.0.14005.22001 (2023-11-08). This was the latest version in Lenovo Vantage. Lenovo stopped updating it. Installing AMD Adrenalin 26.7.1 directly from amd.com gave driver 32.0.31035.1003 (2026-07-24). In leak-check, frees tracked allocs (699/442 → 778/486). A Framework Community case confirmed that the 2023 AMD Adrenalin driver caused this exact issue. For Lenovo machines, get AMD iGPU drivers from amd.com. Vantage alone is insufficient.
RESTORE COMPLETE (2026-08-19). Ran and verified the OEM driver rollback and vgk start=system (Nahimic ×3 + FBNetFilter = Manual, pwdrvio = Boot, vgk = System). All take effect again at the next reboot. The pwdrvio driver (left over from MiniTool) is back to Boot-start. It does not affect the leak. You can disable it permanently for cleanup.
REMAINING WORK. DockerRamTrack is still running. After a few days of heavy-load data, use the report (`docker-ram-track.ps1 -Report`) to lower the .wslconfig cap. Then remove the task (`Unregister-ScheduledTask -TaskName DockerRamTrack -Confirm:$false`).

--- Investigation details ---
RAM investigation on Line's machine (Lenovo 82Y9 Legion Slim 5, 16GB, Win11 25H2 build 26200):

- RAM was full with only Docker and 1 Claude session open. Nonpaged Pool 1.6GB, Page Table 1.9GB.
- Poolmon (2026-08-19) showed 102,311 leaked process objects (366MB) under tag `Proc`. `MiP2` matched at 102,312. `Toke` was 110k (205MB). Frees stayed at 7. EVERY process became a zombie on exit. A kernel driver held a reference. User-mode handles could not explain it because the whole machine had only 148k handles.
- A live test confirmed the leak. Starting 20 cmd processes raised allocs but left frees unchanged.
- Suspect #1 was Riot Vanguard `vgk.sys` (boot-start, StartMode=System, always running). Other suspects were the Nahimic driver (old DDK 10.0.10011) and a bug in preview build 26200. In a similar case on MS Q&A, ASUS Armoury Crate caused this exact Proc tag leak.
- Test in rounds. Leave Vanguard until last because Line plays games while coding. Use Poolmon x64 at `C:\Program Files (x86)\Windows Kits\10\Tools\10.0.28000.0\x64\poolmon.exe`. The arm64 version in the same directory does not run. Poolmon does NOT require admin rights. `poolmon -n file` APPENDS to the file. Delete the old file or take the last match.
- Round A (2026-08-19, DONE). Stopped NahimicService + LenovoVantageService + LenovoFnAndFunctionKeys and started 20 processes. Allocs +176, frees +0. Ruled out user-mode OEM services.
- Round A2 (2026-08-19, DONE). Exited Docker Desktop completely and ran `wsl --shutdown` (vmmemWSL exited). Started 20 processes. Allocs +87, frees +0. Ruled out Docker/WSL. Docker restarted on its own afterward.
- Round B (2026-08-19, DONE). Disabled 5 OEM drivers (verified StartMode=Disabled State=Stopped after reboot). On a fresh boot leak-check showed Allocs=579 Frees=1. Starting 20 processes gave +53/+0. Ruled out OEM kernel drivers. The 2 remaining suspects were Vanguard (round C) and Windows preview 26200 (round D). The OEM drivers are still disabled. Restore them with the rollback script when the investigation ends.
- Round C (2026-08-19, DONE). Verified vgk Disabled/Stopped. At 3 minutes after a fresh boot, leak-check showed allocs rising from 558 to 644 while frees=1 stayed fixed. Ruled out VANGUARD.
- CURRENT MAIN SUSPECT. AMD Radeon 780M driver v31.0.14005.22001 dated 2023-11-08 (3 years old, while the NVIDIA driver is recent, 2026-07). An identical Framework Community case had ~100k zombie processes. A 2023 AMD Adrenalin driver caused it. Changing versions fixed it. Tag DAL3 (AMD DAL) once used 112MB of nonpaged memory. PLAN. Line updates the AMD 780M driver (Lenovo Vantage System Update or AMD Adrenalin). Run leak-check again. If the leak stops, close the case. Run leak-roundB-rollback.ps1 (admin) + `sc.exe config vgk start= system`. Use 1 reboot for both to restore Nahimic/FBNetFilter/pwdrvio/Vanguard to their original state.
- The 5 OEM drivers (round B) and Vanguard (round C) are temporarily disabled. Restore them when the case closes.
- Round B (script details). Disable 5 OEM drivers at boot (Nahimic_Mirroring, NahimicBTLink, NahimicXVAD, FBNetFilter, pwdrvio). Reboot and measure again. Scripts in `~/.claude/bin/` include `leak-roundB-disable.ps1` (admin), `leak-check.ps1` (measure, no admin needed) and `leak-roundB-rollback.ps1` (restore from `~/.claude/logs/roundB-backup.txt`). If the result is "STILL LEAKING", test Vanguard in round C (`sc config vgk start= disabled` + reboot, re-enable with `start= system`, Vanguard requires a reboot before you can play). If the leak persists after round C, suspect a Windows preview 26200 bug. Update the build or use Feedback Hub.
- The Claude session lacks elevated rights. Line must run all sc/Stop-Service commands in an admin PowerShell.
- Docker does NOT leak. Actual VM usage is ~880MB, containers ~85MB, with a 2GB cap in .wslconfig. The tracker uses task `DockerRamTrack` and script [[docker-ram-track]] `~/.claude/bin/docker-ram-track.ps1` (fixed [int] overflow by switching to [long]). It logs to `~/.claude/logs/docker-ram.csv`. Report mode suggests lowering the cap to ~1536MB once heavy-load data is available.
- Ruled out the earlier suspect, Wi-Fi RZ616/MT7922 driver 25.40.2.579. Updating it through Lenovo Vantage is still advisable.
