Run sequence:

# Scripts root:  <root> = folder with 3d_playlist_local\, py_venv1\, setup_venv.bat, AutoHotkey\. Any drive/path;
#                found as in 3d_playlist_local\Readme.txt (ALL_SCRIPTS_ROOT env var, then this project's parent
#                folders, then the other places listed there). The batch prints "Scripts root: ...".
#                Commands below run from this project's folder, so they work on any drive.
#                No root found: this project's own synced individual_transcode\ is used.
# Another PC:    what to install, the per-PC environment variables and the encoder choice (first that works: Intel,
#                NVIDIA, AMD, then CPU) are in 3d_playlist_local\Readme.txt, "Running on another PC". Where this
#                file says av1_qsv, read "the chosen encoder".
# Canonical:     <root>\global_rand_3d_playlist  (run here)
# Transcode:     robocopy from <root>\3d_playlist_local\individual_transcode on batch start
# PowerShell:    pwsh 7 when installed, else Windows PowerShell 5.1. Started from a 5.1 window, the run_batch_*_rand.ps1
#                launchers continue in pwsh in the same window; all child scripts use pwsh too.
# Other deps:    <root>\py_venv1, <root>\setup_venv.bat, <root>\AutoHotkey
#                Skybox PC client: no longer used (not started, mapped or quit by any workflow).
# selective_stdize / faststart: not run from this tree. Media-folder 3d_playlist_local batches
#   remux MP4/MOV/M4V in place only when codecs are AVFoundation-incompatible (not H.264/HEVC
#   + AAC; MPEG-4 Visual/mp4v counts as incompatible, H.264/avc1 does not) and moov is at EOF, and encode vertical clips to standardized\. No IPA needed.
# DLNA output:   M:\m1_media\3d_fullsbs_trans  (dummy subst M: during run via
#                Ensure-DlnaSegmentRoot; never a real M: volume; quit clears dummy letter)
#   If a real M: (or subst to some other folder) is already mapped, a free D-Z letter is used
#   ({letter}:\m1_media\3d_fullsbs_trans).
#   Explorer context-menu quit obfuscates AppData before the close pause and skips
#     that obfuscate only when a follow-up batch process actually started.
#   Leftover dummy f1_media\ / k1_media\ parents under the subst mount are removed when empty.
#   av1_qsv GPU encode stays on for all minute-segment exports (flat DLNA, fisheye pass-1+2,
#     hybrid routes). Encoder is still -c:v av1_qsv CBR; only fps resample was removed.
#     Integer CFR 24/25/30/50/60. NTSC 29.97/23.976/59.94 tagged 30/24/60 via AVS AssumeFPS
#     (no DirectShow fps=/convertfps, no ffmpeg -vf fps= — those blend via AviSynth/QSV VPP
#     and look soft). QSV rejects NTSC rates.
#   Run start (fisheye + hybrid batches): Ensure-DlnaSegmentRoot -Force recreates trees and restores
#     any <sha256>.tmp media and .avs (via .dlna_obf_map.json) from a prior quit. If a leftover
#     clear dest already exists (crashed run / 0-byte 3d_op), overwrite it with the mapped .tmp.
#     Unmapped .tmp (empty/missing map) stay hashed — Cleanup-DlnaSegmentRoot.ps1 to delete.
#   Run quit (both batches finally): Invoke-DlnaWorkflowQuitCleanup obfuscates media and .avs to
#     <sha256(relativePath)>.tmp (scrambled .dlna_obf_map.json; includes fisheye_temp\avs\*.avs),
#     then Remove-DlnaSegmentRootSubst (clears dummy subst M: + junction).
#   On error: same obfuscate, but -KeepLogs retains *.log / logs\ (including fisheye_temp\logs).
#     Triggers: clip/child failures, fatal batch stop (exit 1).
#     Batch timeout (124) and user cancel (130) purge DLNA-root logs like clean success.
#   Manual delete (former quit clear): Cleanup-DlnaSegmentRoot.ps1 (beside this Readme)
#     -> Clear-DlnaSegmentRootContents in individual_transcode\Invoke-LeafFfmpegControl.ps1
#   Hard-kill of the batch console skips finally (no obfuscate/subst cleanup until next normal quit
#     or manual Cleanup-DlnaSegmentRoot.ps1).

# Open PowerShell in this project's folder (Set-Location also changes drive):
Set-Location '<root>\global_rand_3d_playlist'

# 1.
# overwrites 2d_media_paths.txt in this folder (double-click .py or: python select_rand_media_per_category.py; pauses 5s then exits)
#   python select_rand_media_per_category.py --no-pause   (for scripts / automation)
# Media folders: a folder missing on its listed drive is looked up at the same path on every other drive.
#   Folders laid out differently on this PC: put media_sources.json beside the script (git-ignored). It replaces
#   both built-in lists; run1 = folders with rand_combo files, run2 = folders to pick any mp4/wmv from:
#   {"run1": ["D:\\media\\combos"], "run2": ["D:\\media\\clips", "%USERPROFILE%\\Videos"]}
# 2d_media_paths.txt holds this PC's full paths: run this step again after moving to another PC.

# 2.
# StreamTo3D > Settings > Conversion > Ffmpeg Options: -h 
# StreamTo3D > Convert > 'Select 2D Video...' dialog > Filter: List (.txt) > <root>\global_rand_3d_playlist\2d_media_paths.txt
# StreamTo3D > Convert > 'Select Dest. Dir...' dialog > <root>\global_rand_3d_playlist\op_logs
# if no 'Converting: ...' process loop, restart app and retry!
# wait for batch to finish with error logs saved to .\op_logs (ignore them)

# 3.
# moves new avs files from '%ProgramData%\StreamTo3D\...' to .\avs (creates .\avs if missing)
# sorts avs file list newest first (newest 'rand_combo' first, up to custom max count 30)
#   + writes playlist.m3u and playlist_potplayer.dpl (PotPlayer, remembers play position)
python .\gen_m3u.py

# 4.
# optional/as-needed
python .\purge_old_data.py

# =============================================================================
# HYBRID batch (per-clip flat vs fisheye from bitrate + codec; uses 2d_media_paths.txt)
# =============================================================================
# Recommended automated path when mixed flat/fisheye DLNA is wanted:
.\run_batch_vr_hybrid_rand.ps1
#   Same PotPlayer gate / -ResumeAfter / DPL seek / -BatchTimeoutSec 5400 as fisheye-only.
#   Syncs individual_transcode from <root>\3d_playlist_local; Purge-OldAvs -KeepCount 50 under .\avs
#     (purge skips if .\avs is missing; hybrid recreates it on first flat AVS write)
#   Fixed 2d_media_paths.txt queue (no live media_files watcher).
#   av1_qsv integer CFR (flat + fisheye routes): 24/25/30/50/60; NTSC 29.97 tagged 30 via AssumeFPS.
#   Per clip probes resolution + format/stream bitrate + v:0 codec_name (Resolve-HybridWorkflowRoute.ps1),
#     thresholds from .\hybrid_workflow.json (else 3d_playlist_local's copy, else built-in defaults):
#     asis when: reference px > asisAboveReferencePx (default 2048 = over 2K) -> stream copy
#       2K < ref <= sbsContentCheckMaxReferencePx (default 3840 = 4K, 0 = off): the picture decides -
#       left/right and top/bottom halves compared with SSIM (128x72, ~6 s from 40% in); best >=
#       sbsContentMinSsim (default 0.75) -> 3D -> asis, else 2D -> flat/fisheye by bitrate; check fails -> asis
#     flat when: (<5 Mbps AND not hevc/av1) OR (<2.5 Mbps AND hevc/av1); otherwise fisheye
#         These only pick the projection; they are not a quality bar. Source bitrate to aim for so 2D->3D shows little
#         pixelation in the headset (rules of thumb, not measured here; 24-30 fps, H.264 | HEVC/AV1):
#           720p 4-5 | 2.5-3 Mbps, 1080p 8 | 4-5 Mbps, 1440p 14-16 | 8-10 Mbps, 4K 35-40 | 18-25 Mbps
#         About 50% more for 50/60 fps, and again for grain, dark scenes or fast motion. A higher segment bitrate does not
#         remove blocks already in the source, nor does a high-bitrate re-encode of a poor original.
#         Clips between the threshold and these numbers go to fisheye: if they look blocky there, raise
#         flatNonHevcAv1MaxKbps (e.g. 6000-8000) so they go to flat.
#   Per clip: if already-3D (Test-Skip3dFormattedMediaName / Test-RandSkipStreamTo3DMediaName)
#     -> Run-SegmentCopyAsIs (-c copy -re) into ...\hybrid\ (Get-AsIsDlnaSegmentSuffix). As-is remux
#     ignores encode bitrate / -maxrate caps; -BatchTimeoutSec still applies. Else:
#   Routes:
#     fisheye -> Run-V360PrepareFisheye -AutoChaseTranscode -ChaseSync -SegmentNameSuffix LR_180_FISHEYE
#               -> M:\m1_media\3d_fullsbs_trans\hybrid\3d_op_%02d_LR_180_FISHEYE.mkv
#     flat    -> Per-clip .avs from individual_transcode\StreamTo3D.gui.template.avs (StreamTo3D GUI
#               2D->3D / MDepan; see 3d_playlist_local Readme "StreamTo3D GUI template"), path + fps filled in.
#               Already full SBS or no GUI template -> passthrough_sbs.template.avs:
#               DirectShowSource + AssumeFPS integer + StackHorizontal if 2D.
#               The console echoes the child's "AVS template: ..." line.
#               -> Run-TranscodeFfmpeg -SegmentNameSuffix Full_SBS
#               -> M:\m1_media\3d_fullsbs_trans\hybrid\3d_op_%02d_Full_SBS.mkv
#   Minute segments multiplexed to one folder; Sync-DlnaHybridSegmentHandoff retires prior-suffix leaves
#     gradually after the new wrap pair starts writing (keep ~two playable); clip end -Finalize cleans up.
#   Flat AVS written as .\avs\StreamTo3D.flat_temp.{source}.avs (mkdir if needed)
#   Fisheye pass-2 AVS is under fisheye_temp\avs (created by prepare; not the project .\avs folder)
#   Console (batch control window): Space=pause/resume leaf 3d_op_* ffmpeg (mezzanine keeps running);
#     Enter=cancel clip/batch; batch deadline keeps ticking while paused
#   Start paused (hybrid + fisheye): pass-1 / prepare / as-is copy run; the leaf export pauses as soon as it
#     starts, Space resumes. Off with -DryRun, no interactive keyboard, or $env:PLAYLIST_START_PAUSED = '0'.
#   -SkipPotPlayer / -DryRun / -SkipPotPlayerSeek / -ResumeAfter same as fisheye batch
#   Ref: https://skybox.xyz/support/How-to-Adjust-2D&3D&VR-Video-Formats
#   Logs: individual_transcode\LOGS.md (after sync) + transcode_logs\hybrid_batch\
#   Start: restores mapped <sha256>.tmp (overwrite leftover clear dest); Quit: obfuscates + clears dummy M:

# =============================================================================
# FISHEYE-only batch (v360 mezzanine + DLNA chase; uses 2d_media_paths.txt, not local media_files)
# =============================================================================
#   Syncs transcode scripts from <root>\3d_playlist_local\individual_transcode
#   AutoHotkey: <root>\AutoHotkey -> .\AutoHotkey\ beside project
#   Opens PotPlayer on fisheye_batch_potplayer.dpl (all 2d paths, including offline pointers)
#   Browse to your start clip; triple-left-click in video area (or File > Exit) closes PotPlayer -> batch runs
#   PotPlayer-only gate (no transcode): fisheye_batch\Invoke-RandPotPlayerGateOnly.ps1
#   Console: Space=pause/resume leaf DLNA export; Enter=cancel (same as hybrid)
.\run_batch_fisheye_rand.ps1
#   -SkipPotPlayer to skip gate; -DryRun to preview queue; -SkipPotPlayerSeek for 0s start on every clip
#   Already-3D (Test-RandSkipStreamTo3DMediaName): Run-SegmentCopyAsIs -> ...\hybrid\ (not skipped; no prepare/chase)
#     As-is remux ignores encode bitrate / -maxrate caps; batch deadline still applies.
#   Start: restores mapped <sha256>.tmp (overwrite leftover clear dest); Quit: obfuscates + clears dummy M:
#
# DLNA output (same 60-second segment rules as 3d_playlist_local; see that Readme + individual_transcode\LOGS.md):
#   M:\m1_media\3d_fullsbs_trans\fisheye\3d_op_%02d_LR_180_FISHEYE.mkv  (two rotating ~60s buffers)
#   As-is already-3D: M:\m1_media\3d_fullsbs_trans\hybrid\3d_op_%02d_LR_180.mkv (-c copy -re)
#   Pass 1: fisheye_temp\{base}.fisheye.frag.mp4  (Run-FisheyeV360.ps1, av1_qsv 50M)
#     integer CFR 24/25/30/50/60; NTSC 29.97 tagged 30 via AssumeFPS (QSV rejects 29.97)
#   Pass 2: Run-V360PrepareFisheye.ps1 chase -> Run-TranscodeFfmpeg.ps1 on fisheye_temp\avs\*.avs
#     ffmpeg: -segment_time 60 -segment_wrap 2 -reset_timestamps 1 -readrate 1 (viewing pace)
#     Chase rounds alternate -segment_start_number 0/1 + -t 60 per round
#       so short rounds at the mezzanine edge still refresh both slots
#     End of clip: optional tail refresh (~120s segment mux, no -t 60) if last round <60s progress
#   Source extension (.mkv/.mp4/...) does not change segment behavior; all clips use the paths above


# FLAT DLNA (orchestrator on playlist .avs — classic path; hybrid flat uses the GUI template AVS instead):
#   <root>\3d_playlist_local\Run-TranscodeOrchestrator.ps1 -> Run-TranscodeFfmpeg.ps1 per .avs
#   (not in this repo; no rand flat batch)
#   av1_qsv integer CFR (24/25/30/50/60); NTSC 29.97 tagged 30 via AssumeFPS (QSV rejects 29.97).
#   Classic/Skybox flat slots: M:\m1_media\3d_fullsbs_trans\flat\3d_op_%02d_Full_SBS.mkv
#   Hybrid multiplex slots:    M:\m1_media\3d_fullsbs_trans\hybrid\3d_op_%02d_Full_SBS.mkv (shared with fisheye route)
#   -segment_time 60 -segment_wrap 2 (one invocation per clip; no chase alternation)

# =============================================================================
# QUEST session (hybrid + fisheye rand batches; synced from 3d_playlist_local, uses quest_tools)
# =============================================================================
#   Right after the duplicate-run check, before the PotPlayer gate (not with -DryRun), both rand batches call
#   individual_transcode\Start-PlaylistQuestSession.ps1 -WorkflowPid <batch window> -WorkflowName hybrid|fisheye,
#   so the Quest side comes up while you pick the start clip.
#   Needs <root>\quest_tools (or QUEST_TOOLS_REPO) and pwsh 7; missing either only prints a line.
#   The batch sets ALL_SCRIPTS_ROOT to <root> (see the top of this file) so the synced helpers find quest_tools and py_venv1.
#   What it does (details: individual_transcode\quest\README.md and the quest_tools README):
#     - RGB webcam off (Windows Hello face unlock uses the IR camera in low light) and no PC sleep on lid
#       close or when idle, battery or plugged in, while the batch runs, whether or not the Quest session
#       is on: Invoke-PlaylistPcHolds.ps1, through the shared windows_tools repo
#       (github.com/dsouzaankit/windows_tools, <scripts root>\windows_tools; details in its README.md).
#       Released at quit cleanup; once no workflow or companion holds them, sleep is back at once and the
#       webcam 30 min later. The same call keeps hotspot_hold.txt on the phone up to date (by Bluetooth): the
#       iPhone's unplug automation then leaves Personal Hotspot on while a batch runs and the PC's Wi-Fi is
#       on it (iPhone setup: windows_tools README.md). By hand: Toggle-RgbWebcam.cmd /
#       Toggle-PcAwake.cmd / Toggle-HotspotHold.cmd in windows_tools (a hotspot hold toggled by hand lasts
#       90 minutes or until toggled again, also through End session).
#       Webcam one-time setup: Set-RgbWebcam.ps1 -Register.
#       Off: $env:PLAYLIST_RGB_WEBCAM = '0' / $env:PLAYLIST_PC_AWAKE = '0', or "rgbWebcamOff": false /
#       "pcAwake": false in individual_transcode\quest\playlist-quest.json.
#     - Quest proximity sensor off while the batch runs; Quest control page opened in Quest Browser
#       (PC sign-in link printed in the console). End session presses Enter in this window and
#       cleans up the Quest (tabs, history, sensor on, Wi-Fi off). A batch already in its own quit cleanup
#       gets 600 s (cleanupExitSec) instead of 180 s before it is killed.
#     - The control page warns when the encode runs well below real time, or when the laptop is on battery
#       with its lid closed (likely cause of a drop to about 1/6 speed): plug it in, or open the lid.
#     - XR player page served from this PC (xr\serve_xr_page.py, port 18768) playing the DLNA minute
#       segments; batch-timeout countdown (-BatchTimeoutSec), stall nudge, loops the previous run's
#       segments until this run writes one; playback recorded in quest_tools' media activity file.
#     - PC locks when the XR page enters VR / AR, or when the headset moves after a URL push.
#     - XR page "3D conversion" panel: StreamTo3D IPD frame stretch / detect scenes / stabilize eye views,
#       applied from the next minute segment (GUI-template AVS: flat and fisheye pass-2; StreamTo3DLiveSettings.ps1).
#     - Every encode reads the latest PC -> Quest LAN test from the control page:
#       DLNA bitrate = 80% of measured Mbps (5..80 M; av1_qsv CBR goes blocky near 100M), else ~30M.
#   Off: $env:PLAYLIST_QUEST_SESSION = '0' (or "session": false in individual_transcode\quest\playlist-quest.json).
#   -FisheyeBackgroundColor black|green|red|blue (or $env:FISHEYE_BACKGROUND_COLOR): area around
#     the fisheye circle; a key color lets the XR page's chroma key (Enter AR) show passthrough.

Notes:
.\avs is not a required empty fixture: hybrid/gen_m3u recreate it when writing; fisheye-only does not need the project folder.
Adding new media:
  Manually move them to top of 2d_media_paths.txt so their avs file gets created earlier by StreamTo3d (+skip re-converting existing)
Changing folder paths:
  Missing/obsolete avs links are auto-skipped in 10s during playback, or can be manually skipped earlier!

Issues:
of_media\**rand_combo.m* new entry may get added (unlike fixed \rand_combo.m* slots) to playlist after each full refresh
