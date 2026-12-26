// Ported from ios_3d_loop_segments ios/LoopSegments/Resources/xr-app.js (3d_playlist_local
// individual_transcode/xr, served by serve_xr_page.py). Playlists are the DLNA segment folders
// (hybrid / fisheye / flat, 3d_op_NN[_Suffix].mkv, segment_wrap 2) instead of the phone's
// Loop / Working / Archive (that app's archive picker and sparse _working.mp4 resume seek are not
// ported); each clip picks its projection from the Skybox suffix.
(function () {
  var CFG = window.__XR_CONFIG__ || {};
  var FOLDERS = CFG.folders || { hybrid: "hybrid/", fisheye: "fisheye/", flat: "flat/" };
  var MODES = ["hybrid", "fisheye", "flat"];
  var MODE_LABELS = { hybrid: "Hybrid", fisheye: "Fisheye", flat: "Flat" };
  var PROJ_KEY = "playlistlocal.xr.projection.v1";
  // A file written to within this long is still being muxed (segment_wrap 2 rewrites a slot in place).
  var GROWING_MS = 2500;
  var RATE_KEY = "loopsegments.lan.xrChromaRate.v1";
  var VOL_KEY = "loopsegments.lan.xrVolume.v1";
  var KEY_KEY = "loopsegments.lan.xrChromaKey.v1";
  var MODE_KEY = "playlistlocal.xr.mode.v1";
  var RATES = [0.7, 0.8, 0.85, 0.9, 1, 1.1, 1.2, 1.3];
  var HEX_RE = /^#[0-9a-fA-F]{6}$/;
  var DEFAULT_KEY = "#00ff00";
  var playlists = { hybrid: [], fisheye: [], flat: [] };
  var mode = normalizeMode(CFG.defaultMode);
  var loadedModifiedMs = 0;
  var loadedGrowing = false;  // that version was still being muxed when loaded
  var listsLoaded = false;
  var index = 0;
  var wantPlay = false;
  var video = document.getElementById("chroma-stream");
  var overlay = document.getElementById("overlay");
  var label = document.getElementById("xr-label");
  var rateSel = document.getElementById("xr-rate");
  var volumeEl = document.getElementById("xr-volume");
  var volumeLaunchEl = document.getElementById("xr-volume-launch");
  var launchBtn = document.getElementById("xr-launch");
  var prevBtn = document.getElementById("xr-prev");
  var nextBtn = document.getElementById("xr-next");
  var modeBtns = {
    hybrid: document.getElementById("xr-mode-hybrid"),
    fisheye: document.getElementById("xr-mode-fisheye"),
    flat: document.getElementById("xr-mode-flat")
  };
  var projSel = document.getElementById("xr-projection");
  var fileListEl = document.getElementById("xr-file-list");
  var refreshBtn = document.getElementById("xr-refresh-list");
  var reopenBtn = document.getElementById("xr-reopen");
  var transport = document.getElementById("xr-transport");
  var playPauseBtn = document.getElementById("xr-playpause");
  var seekEl = document.getElementById("xr-seek");
  var seekBackBtn = document.getElementById("xr-seek-back");
  var fullscreenBtn = document.getElementById("xr-fullscreen");
  var seekFwdBtn = document.getElementById("xr-seek-fwd");
  var timeEl = document.getElementById("xr-time");
  var chromaToggle = document.getElementById("xr-chroma-toggle");
  var chromaKeyEl = document.getElementById("xr-chroma-key");
  var chromaKeyPlayEl = document.getElementById("xr-chroma-key-play");
  var sbsToggle = document.getElementById("xr-sbs-toggle");
  var seekDragging = false;
  // Why the page last played / paused ("left pinch", "tap", "load", "nudge"...): the play / pause
  // listeners log it, and anything older than 1.5 s counts as not ours (Quest / browser / ended).
  var playIntent = "";
  var playIntentMs = 0;
  function markPlayIntent(source) {
    playIntent = source;
    playIntentMs = Date.now();
  }
  if (!video || !overlay) return;
  // Same-origin LAN files must not use crossOrigin=anonymous (no CORS headers → black WebGL + audio OK).
  try {
    video.crossOrigin = null;
    video.removeAttribute("crossorigin");
  } catch (e) {}

  function sphereEls() {
    return [
      document.getElementById("chroma-screen"),
      document.getElementById("chroma-sphere"),
      document.getElementById("chroma-sphere-right")
    ].filter(Boolean);
  }
  function eachSphereComp(fn) {
    sphereEls().forEach(function (el) {
      var comp = el.components && el.components["chroma-stereo-sbs"];
      if (comp) try { fn(comp); } catch (e) {}
    });
  }
  function refreshSphereShader() {
    eachSphereComp(function (comp) { comp.applyShader(); });
  }
  // Projection / FOV changed: rebuild the dome geometry and eye layers.
  function rebuildDomes() {
    eachSphereComp(function (comp) {
      comp._domeGeoReady = false;
      comp.ensureDomeGeometry();
      comp.syncEyeLayers();
    });
  }
  // AV1 path: the engine's VideoTexture only re-uploads on request, so a seek must ask for a frame.
  function kickAv1Texture() {
    try {
      if (typeof __xrVideoTex !== "undefined" && __xrVideoTex && __xrDs.av1Known && __xrDs.av1 === true) __xrVideoTex.needsUpdate = true;
    } catch (e) {}
  }
  function normalizeKey(hex) {
    return HEX_RE.test(hex || "") ? hex.toLowerCase() : DEFAULT_KEY;
  }
  function chromaKeyColor() {
    return normalizeKey(chromaKeyEl && chromaKeyEl.value);
  }
  function syncShaderToggles() {
    var chromaOn = !!(chromaToggle && chromaToggle.checked);
    var sbsOn = !sbsToggle || !!sbsToggle.checked;
    var key = chromaKeyColor();
    sphereEls().forEach(function (el) {
      try {
        el.setAttribute("chroma-stereo-sbs", "chroma", chromaOn);
        el.setAttribute("chroma-stereo-sbs", "sbs", sbsOn);
        el.setAttribute("chroma-stereo-sbs", "keyColor", key);
      } catch (e) {}
    });
  }
  function applyChromaKey(hex) {
    hex = normalizeKey(hex);
    if (chromaKeyEl) chromaKeyEl.value = hex;
    if (chromaKeyPlayEl) chromaKeyPlayEl.value = hex;
    Array.prototype.forEach.call(document.querySelectorAll(".xr-key-swatches button"), function (b) {
      b.classList.toggle("active", (b.getAttribute("data-key") || "").toLowerCase() === hex);
    });
    try { localStorage.setItem(KEY_KEY, hex); } catch (e) {}
    syncShaderToggles();
    refreshSphereShader();
  }

  function setLabel(msg) {
    if (label) label.textContent = msg || "";
  }
  function normalizeMode(m) {
    if (MODES.indexOf(m) >= 0) return m;
    return MODES.indexOf(CFG.defaultMode) >= 0 ? CFG.defaultMode : "hybrid";
  }
  function activePlaylist() {
    return playlists[mode] || [];
  }
  function emptyLabel() {
    return "No " + FOLDERS[mode] + "3d_op_*.mkv from this run yet — start the " + MODE_LABELS[mode].toLowerCase()
      + " workflow (or wait for its first 60 s segment); the list fills in by itself";
  }
  function clipLabel(item, proj) {
    return "[" + mode + " · " + proj + "] " + (index + 1) + "/" + activePlaylist().length + ": " + leafName(item.name);
  }
  function listGroupTitle() {
    return MODE_LABELS[mode] + " segments (" + FOLDERS[mode] + ", oldest first"
      + (staleLoop[mode] ? "; previous run, until this run writes one" : "") + ")";
  }
  // Projection from the Skybox name suffix (3d_op_NN_<suffix>.mkv), unless the picker forces one.
  function autoProjection(name) {
    var n = String(name || "");
    if (/FISHEYE/i.test(n)) return "fisheye";
    if (/_(LR|TB)?_?180\.[a-z0-9]+$/i.test(n)) return "vr180";
    return "flat";
  }
  function projectionFor(item) {
    var forced = projSel && projSel.value;
    if (forced === "vr180" || forced === "fisheye" || forced === "flat") return forced;
    return autoProjection(item && item.name);
  }
  function applyProjection(item) {
    var p = projectionFor(item);
    window.__xrProjection = p;
    rebuildDomes();
    return p;
  }
  function leafName(path) {
    var n = normPath(path);
    var i = n.lastIndexOf("/");
    return i >= 0 ? n.slice(i + 1) : n;
  }
  function formatBytes(n) {
    var b = Number(n) || 0;
    if (b <= 0) return "";
    if (b < 1024) return b + " B";
    if (b < 1024 * 1024) return Math.round(b / 1024) + " KB";
    return (b / (1024 * 1024)).toFixed(1) + " MB";
  }
  function formatClock(sec) {
    var s = Math.max(0, Math.floor(Number(sec) || 0));
    var h = Math.floor(s / 3600);
    var m = Math.floor((s % 3600) / 60);
    var r = s % 60;
    var mm = (h > 0 ? String(m).padStart(2, "0") : String(m));
    var ss = String(r).padStart(2, "0");
    return h > 0 ? (h + ":" + mm + ":" + ss) : (mm + ":" + ss);
  }
  function syncPlayPauseLabel() {
    if (!playPauseBtn) return;
    playPauseBtn.textContent = video.paused ? "Play" : "Pause";
  }
  function mediaDuration() {
    var dur = Number(video.duration);
    if (isFinite(dur) && dur > 0) return dur;
    try {
      if (video.seekable && video.seekable.length > 0) {
        var end = video.seekable.end(video.seekable.length - 1);
        if (isFinite(end) && end > 0) return end;
      }
    } catch (e) {}
    return 0;
  }
  function clampSeekTime(t) {
    t = Number(t);
    if (!isFinite(t) || t < 0) t = 0;
    var dur = mediaDuration();
    if (dur > 0) t = Math.min(dur, t);
    try {
      if (video.seekable && video.seekable.length > 0) {
        for (var i = 0; i < video.seekable.length; i++) {
          var a = video.seekable.start(i);
          var b = video.seekable.end(i);
          if (t >= a && t <= b) return t;
        }
        // Snap to nearest seekable edge (sparse _working holes, partial buffers).
        var best = video.seekable.start(0);
        var bestDist = Math.abs(t - best);
        for (var j = 0; j < video.seekable.length; j++) {
          var s = video.seekable.start(j);
          var e = video.seekable.end(j);
          if (Math.abs(t - s) < bestDist) { best = s; bestDist = Math.abs(t - s); }
          if (Math.abs(t - e) < bestDist) { best = e; bestDist = Math.abs(t - e); }
        }
        return best;
      }
    } catch (e) {}
    return t;
  }
  function applySeekTime(t) {
    t = clampSeekTime(t);
    if (!isFinite(t)) return;
    try {
      if (typeof video.fastSeek === "function") video.fastSeek(t);
      else video.currentTime = t;
    } catch (e) {
      try { video.currentTime = t; } catch (e2) {}
    }
    kickAv1Texture();
    refreshSphereShader();
    syncTransportUI();
  }
  function endSeekDrag() {
    if (!seekDragging) return;
    seekDragging = false;
    if (seekEl) applySeekTime(parseFloat(seekEl.value));
    else syncTransportUI();
  }
  function syncTransportUI() {
    if (!seekEl || !timeEl) return;
    var dur = mediaDuration();
    var cur = Number(video.currentTime) || 0;
    var max = dur > 0 ? dur : Math.max(cur, 1);
    // Keep max current even while dragging so the thumb can travel the full bar.
    seekEl.min = "0";
    seekEl.max = String(max);
    if (!seekDragging) {
      seekEl.value = String(Math.min(cur, max));
    }
    timeEl.textContent = formatClock(seekDragging ? (parseFloat(seekEl.value) || cur) : cur)
      + " / " + formatClock(dur);
    syncPlayPauseLabel();
  }
  function showTransport(show) {
    if (!transport) return;
    transport.style.display = show ? "block" : "none";
    if (show) transport.removeAttribute("hidden");
    else transport.setAttribute("hidden", "");
    if (show) syncTransportUI();
  }
  function exitImmersiveIfNeeded() {
    try {
      var scene = document.querySelector("a-scene");
      if (scene && scene.is && (scene.is("vr-mode") || scene.is("ar-mode")) && scene.exitVR) {
        scene.exitVR();
      }
    } catch (e) {}
  }
  function stopPlaybackForHome() {
    // Pause alone can leave Quest WebXR decoding / audio running under the overlay.
    // Suspend AV1 first, exit XR, then dispose GPU — never dispose while presenting.
    wantPlay = false;
    replay.active = null;
    try { xrSuspendAv1Pipeline(); } catch (eSus) {}
    __xrDs.exiting = false;
    markPlayIntent("home");
    try { video.pause(); } catch (e) {}
    exitImmersiveIfNeeded();
    try {
      video.removeAttribute("src");
      video.load();
    } catch (e2) {}
    try { syncPlayPauseLabel(); } catch (e3) {}
    try { refreshSphereShader(); } catch (e4) {}
    try { xrScheduleDisposeAv1Gpu(); } catch (eDisp) {}
    try { xrLog("files-home", { sawAv1Tex: !!__xrDs.sawAv1Tex }); } catch (eL) {}
  }
  function showOverlay(show) {
    overlay.style.display = show ? "flex" : "none";
    if (reopenBtn) reopenBtn.style.display = show ? "none" : "block";
    showTransport(!show);
    if (show) {
      stopPlaybackForHome();
    } else {
      __xrDs.exiting = false;
      __xrDs.suspendBlit = false;
      refreshSphereShader();
      try { xrLog("launch-engine", { sawAv1Tex: !!__xrDs.sawAv1Tex }); } catch (eL) {}
    }
  }
  function seekBy(delta) {
    applySeekTime((Number(video.currentTime) || 0) + delta);
  }
  function renderFileList() {
    if (!fileListEl) return;
    fileListEl.innerHTML = "";
    var playlist = activePlaylist();
    if (!playlist.length) {
      var empty = document.createElement("div");
      empty.className = "xr-file-empty";
      empty.textContent = emptyLabel();
      fileListEl.appendChild(empty);
      return;
    }
    var group = document.createElement("div");
    group.className = "xr-file-group";
    group.textContent = listGroupTitle();
    fileListEl.appendChild(group);
    playlist.forEach(function (item, idx) {
      var btn = document.createElement("button");
      btn.type = "button";
      btn.className = "xr-file-item" + (idx === index ? " selected" : "");
      btn.setAttribute("role", "option");
      btn.setAttribute("aria-selected", idx === index ? "true" : "false");
      btn.dataset.index = String(idx);
      var nameEl = document.createElement("span");
      nameEl.className = "xr-file-name";
      nameEl.textContent = leafName(item.name);
      var meta = document.createElement("span");
      meta.className = "xr-file-meta";
      var sz = formatBytes(item.bytes);
      meta.textContent = [mode].concat(sz ? [sz] : [], [item.name]).join(" · ");
      btn.appendChild(nameEl);
      if (isAvs3dFirst(item)) {
        btn.className += " xr-file-new3d";
        var tag = document.createElement("span");
        tag.className = "xr-file-3d";
        tag.textContent = avs3dTag();
        btn.appendChild(tag);
      }
      btn.appendChild(meta);
      btn.onclick = function () {
        loadIndex(idx, wantPlay && !video.paused);
      };
      fileListEl.appendChild(btn);
    });
  }
  function snapRate(v) {
    var r = Math.round(Number(v) * 20) / 20;
    if (!isFinite(r)) return 1;
    for (var i = 0; i < RATES.length; i++) {
      if (Math.abs(RATES[i] - r) < 0.001) return RATES[i];
    }
    return 1;
  }
  function readRate() {
    var v = 1;
    try {
      var raw = localStorage.getItem(RATE_KEY);
      if (raw != null) v = parseFloat(raw);
    } catch (e) {}
    return snapRate(v);
  }
  function writeRate(v) {
    try { localStorage.setItem(RATE_KEY, String(snapRate(v))); } catch (e) {}
  }
  function readMode() {
    try {
      var saved = localStorage.getItem(MODE_KEY);
      if (saved && MODES.indexOf(saved) >= 0) return saved;
    } catch (e) {}
    return normalizeMode("");
  }
  function writeMode(m) {
    try { localStorage.setItem(MODE_KEY, normalizeMode(m)); } catch (e) {}
  }
  function applyRate() {
    var v = readRate();
    if (rateSel) rateSel.value = String(v);
    try { video.playbackRate = v; } catch (e) {}
  }
  function readVolume() {
    var v = 1;
    try {
      var raw = localStorage.getItem(VOL_KEY);
      if (raw != null) v = parseFloat(raw);
    } catch (e) {}
    if (!isFinite(v)) v = 1;
    return Math.max(0, Math.min(1, Math.round(v * 10) / 10));
  }
  function applyVolume(v) {
    v = Math.max(0, Math.min(1, Math.round(Number(v) * 10) / 10));
    if (!isFinite(v)) v = 1;
    try { localStorage.setItem(VOL_KEY, String(v)); } catch (e) {}
    try {
      video.volume = v;
      video.muted = v <= 0;
    } catch (e2) {}
    if (volumeEl) volumeEl.value = String(v);
    if (volumeLaunchEl) volumeLaunchEl.value = String(v);
  }
  function syncModeButtons() {
    MODES.forEach(function (m) {
      if (modeBtns[m]) modeBtns[m].classList.toggle("active", mode === m);
    });
  }
  function normPath(name) {
    return String(name || "").replace(/\\/g, "/");
  }
  function isVideoExt(name) {
    return /\.(mp4|m4v|mov|webm|mkv)$/i.test(name);
  }
  // DLNA minute segment directly in a workflow folder: 3d_op_NN[_Suffix].mkv.
  function isSegmentName(name, prefix) {
    var n = normPath(name);
    if (n.indexOf(prefix) !== 0) return false;
    var rest = n.slice(prefix.length);
    if (!rest || rest.indexOf("/") >= 0) return false;
    return /^3d_op_\d+/i.test(rest) && isVideoExt(rest);
  }
  function cacheBust(entry) {
    var q = [];
    if (entry.bytes) q.push("b=" + encodeURIComponent(String(entry.bytes)));
    if (entry.modified) q.push("m=" + encodeURIComponent(String(entry.modified)));
    // b + t name this version: the server serves a finished one from a snapshot copy, so the wrap-2
    // rewrite of the slot (~60 s after it closed) cannot cut off its last seconds mid-playback.
    if (entry.modifiedMs) q.push("t=" + encodeURIComponent(String(entry.modifiedMs)));
    if (isGrowing(entry)) q.push("g=1");  // still being muxed: the server serves the live file
    return q.length ? ("?" + q.join("&")) : "";
  }
  // The server's flag (Windows lists an open file with 0 bytes and its open time, so ageMs alone said
  // "finished" for the slot still being written), else the age.
  function isGrowing(f) {
    return !!(f && (f.growing || (Number(f.ageMs) || 0) < GROWING_MS));
  }
  function entryFromFile(f) {
    var name = f && f.name;
    return {
      name: name,
      bytes: Number(f.bytes) || 0,
      modified: f.modified || "",
      modifiedMs: Number(f.modifiedMs) || 0,
      ageMs: Number(f.ageMs) || 0,
      growing: isGrowing(f),
      stale: !!f.stale,
      url: "/media/" + String(name).replace(/^\/+/, "").split("/").map(encodeURIComponent).join("/") + cacheBust(f)
    };
  }
  // Oldest first: with segment_wrap 2 the slot written longest ago plays first, and a hybrid folder
  // that switched route (LR_180 / LR_180_FISHEYE / Full_SBS) keeps the order it was written in.
  function buildPlaylist(files, prefix) {
    var list = Array.isArray(files) ? files : [];
    var out = [];
    var seen = {};
    list.forEach(function (f) {
      var name = f && f.name;
      if (!name || seen[name] || !isSegmentName(name, prefix)) return;
      seen[name] = true;
      out.push(entryFromFile(f));
    });
    out.sort(function (a, b) {
      if (a.modifiedMs !== b.modifiedMs) return a.modifiedMs - b.modifiedMs;
      return a.name < b.name ? -1 : a.name > b.name ? 1 : 0;
    });
    return out;
  }
  // Start on the newest finished segment (the newest one is usually still being written).
  function liveStartIndex(list) {
    for (var i = list.length - 1; i >= 0; i--) {
      if (!list[i].growing) return i;
    }
    return 0;
  }
  function loadIndex(i, autoplay) {
    var playlist = activePlaylist();
    if (!playlist.length) {
      setLabel(emptyLabel());
      renderFileList();
      return;
    }
    index = ((i % playlist.length) + playlist.length) % playlist.length;
    var item = playlist[index];
    replay.active = null;
    if (!item.growing) noteRecent(item);
    startItem(item, autoplay, false);
  }
  // Replay while waiting: the last two finished chunks this page played (their URLs name the version,
  // and the server keeps a snapshot copy of each), replayed oldest first while the next slot is written.
  var replay = { recent: [], active: null, turn: 0 };
  function noteRecent(item) {
    replay.recent = replay.recent.filter(function (e) { return e.url !== item.url; });
    replay.recent.push(item);
    if (replay.recent.length > 2) replay.recent.shift();
  }
  function startReplay() {
    var list = replay.recent;
    if (!list.length) return false;
    var item = list[replay.turn++ % list.length];
    replay.active = item;
    try { xrLog("playback-replay", { name: item.name, of: list.length }); } catch (eL) {}
    startItem(item, true, true);
    return true;
  }
  function startItem(item, autoplay, isReplay) {
    wantPlay = !!autoplay;
    // New clip: soft reset in XR (keep last frame); hard reset only outside XR.
    try {
      if (xrIsPresenting()) xrPrepareNewClip();
      else xrResetPlaybackPipeline();
    } catch (eReset) {}
    var proj = applyProjection(item);
    if (!isReplay) {
      loadedModifiedMs = item.modifiedMs || 0;
      loadedGrowing = !!item.growing;
    }
    try { xrLog("loadIndex", { i: index, name: item.name, proj: proj, replay: !!isReplay, presenting: !!xrIsPresenting(), sawAv1Tex: !!__xrDs.sawAv1Tex }); } catch (eLog) {}
    markPlayIntent(isReplay ? "replay" : "load");
    video.src = item.url;
    applyRate();
    var first3d = isAvs3dFirst(item);
    if (first3d) {
      showAvs3dToast(avs3dTag());
      try { xrLog("avs3d-first-segment", { name: item.name, values: avs3d.values }); } catch (e3d) {}
    }
    setLabel(clipLabel(item, proj)
      + (first3d ? " · " + avs3dTag() : "")
      + (isReplay ? " · replay while the next segment is written" : "")
      + (item.stale ? " · previous run (looping until this run's first segment)" : ""));
    renderFileList();
    syncShaderToggles();
    var onLoaded = function () {
      video.removeEventListener("loadeddata", onLoaded);
      refreshSphereShader();
    };
    video.addEventListener("loadeddata", onLoaded);
    if (video.readyState >= 2) refreshSphereShader();
    if (wantPlay) {
      var p = video.play();
      if (p && typeof p.then === "function") {
        p.then(refreshSphereShader).catch(function (e) {
          // A failed or replaced source also rejects play(): only a real block is a stop.
          if (e && e.name && e.name !== "NotAllowedError") return;
          wantPlay = false;
          setLabel("Play blocked — tap Launch Engine");
        });
      } else {
        refreshSphereShader();
      }
    } else {
      refreshSphereShader();
    }
  }
  function setMode(next, keepPlay) {
    mode = normalizeMode(next);
    writeMode(mode);
    syncModeButtons();
    index = liveStartIndex(activePlaylist());
    if (activePlaylist().length) loadIndex(index, !!(keepPlay && wantPlay));
    else {
      try {
        video.removeAttribute("src");
        video.load();
      } catch (e) {}
      setLabel(emptyLabel());
      renderFileList();
    }
  }
  // Slots the server marks stale are left over from an earlier run. Loop them until this run has a
  // finished slot (one still being muxed would stall at the write head), then play only this run's.
  // Two slots of this run = the older one is finished: at each changeover both look "growing" for ~2.5 s
  // (one just closed, the next just opened), which must not bring the leftovers back.
  var staleLoop = { hybrid: false, fisheye: false, flat: false };
  function pickRun(list) {
    var fresh = list.filter(function (e) { return !e.stale; });
    var stale = list.filter(function (e) { return e.stale; });
    if (!stale.length || fresh.length > 1 || fresh.some(function (e) { return !e.growing; })) return { list: fresh, stale: false };
    return { list: stale, stale: true };
  }
  function setPlaylists(files) {
    MODES.forEach(function (m) {
      var r = pickRun(buildPlaylist(files, FOLDERS[m]));
      playlists[m] = r.list;
      staleLoop[m] = r.stale;
    });
  }
  function fetchLists() {
    return fetch("xr_lists.json", { cache: "no-store" })
      .then(function (r) { if (!r.ok) throw new Error("HTTP " + r.status); return r.json(); })
      .then(function (j) { noteDeadlines(j); noteAvs3d(j); return (j && j.files) || []; });
  }
  // StreamTo3D settings from the 3D conversion panel: xr_lists.json avs3d.firstSegment names the first
  // segment the export made with the current values (file name + mtime ms, like the playlist entry).
  // That entry gets a "new 3D" tag in the list, and a notice when it starts playing.
  var avs3d = null;
  var avs3dKey = "";
  var avs3dToastEl = null;
  var avs3dToastTimer = 0;
  function noteAvs3d(j) {
    var next = (j && j.avs3d && typeof j.avs3d === "object") ? j.avs3d : null;
    var key = next ? JSON.stringify([next.workflow, next.values, next.firstSegment]) : "";
    avs3d = next;
    if (key !== avs3dKey) {
      avs3dKey = key;
      renderFileList();
    }
  }
  function avs3dSummary(v) {
    if (!v) return "";
    var stab = Number(v.stabilize) ? (Number(v.stabilizeThreshold) ? (Number(v.stabilizeThreshold) / 2) + "%" : "full") : "off";
    return "stretch " + Number(v.frameStretch) + "%, scenes "
      + (Number(v.sceneDetect) ? Number(v.sceneThreshold) + "%" : "off") + ", stabilize " + stab;
  }
  // True for the playlist entry that is the first segment made with the current StreamTo3D values.
  function isAvs3dFirst(item) {
    var fs = avs3d && avs3d.firstSegment;
    if (!item || !fs || !fs.name || !avs3d.workflow) return false;
    return item.name === avs3d.workflow + "/" + fs.name
      && Math.abs((Number(item.modifiedMs) || 0) - (Number(fs.modifiedMs) || 0)) < 2000;
  }
  function avs3dTag() {
    return "new 3D from here: " + avs3dSummary(avs3d && avs3d.values);
  }
  function showAvs3dToast(text) {
    if (!avs3dToastEl) {
      avs3dToastEl = document.createElement("div");
      avs3dToastEl.id = "xr-3d-toast";
      avs3dToastEl.setAttribute("role", "status");
      document.body.appendChild(avs3dToastEl);
    }
    avs3dToastEl.textContent = text;
    avs3dToastEl.hidden = false;
    clearTimeout(avs3dToastTimer);
    avs3dToastTimer = setTimeout(function () { avs3dToastEl.hidden = true; }, 8000);
  }
  // Workflow timeout countdown: the running workflow's -BatchTimeoutSec deadline per folder (xr_lists.json
  // deadlineMs, from the session registration). Counted against the PC clock (server "now"), so a headset
  // clock that is off does not shift it. The deadline keeps running while export is paused, like the workflow's.
  var deadlineEl = document.getElementById("xr-deadline");
  var deadlines = {};       // folder -> epoch ms (PC clock)
  var clockSkewMs = 0;      // PC now - this device's now
  function noteDeadlines(j) {
    if (!j) return;
    deadlines = (j.deadlineMs && typeof j.deadlineMs === "object") ? j.deadlineMs : {};
    if (typeof j.now === "number") clockSkewMs = j.now - Date.now();
    renderDeadline();
  }
  function renderDeadline() {
    if (!deadlineEl) return;
    // This page's playlist first; else the one running workflow (the page may show another mode).
    var folder = deadlines[mode] ? mode : null;
    if (!folder) {
      var others = MODES.filter(function (m) { return deadlines[m]; });
      if (others.length === 1) folder = others[0];
    }
    if (!folder) { deadlineEl.hidden = true; return; }
    var left = (deadlines[folder] - (Date.now() + clockSkewMs)) / 1000;
    var tag = folder === mode ? "" : MODE_LABELS[folder] + " ";
    deadlineEl.textContent = left > 0
      ? tag + "workflow timeout in " + formatClock(left)
      : tag + "workflow timeout reached";
    deadlineEl.className = left <= 0 ? "over" : (left <= 600 ? "soon" : "");
    deadlineEl.hidden = false;
  }
  setInterval(renderDeadline, 1000);
  // The playback polls only run around clip ends / an empty list: refresh the deadline on its own.
  setInterval(function () { fetchLists().catch(function () {}); }, 20000);
  // Index of the entry named `name` in the active playlist (names are unique there), else -1.
  function indexOfName(name) {
    var list = activePlaylist();
    for (var i = 0; i < list.length; i++) {
      if (list[i].name === name) return i;
    }
    return -1;
  }
  function applyFiles(files) {
    var curName = (activePlaylist()[index] || {}).name;
    setPlaylists(files);
    applyRate();
    var list = activePlaylist();
    if (list.length) {
      var keep = listsLoaded && curName ? indexOfName(curName) : -1;
      listsLoaded = true;
      loadIndex(keep >= 0 ? keep : liveStartIndex(list), false);
    } else {
      setLabel(emptyLabel());
      renderFileList();
    }
  }
  function refreshPlaylists() {
    setLabel("Refreshing file list…");
    return fetchLists()
      .then(function (files) { applyFiles(files); })
      .catch(function () {
        applyFiles([]);
        setLabel("Could not refresh xr_lists.json (is the PC XR server still running?)");
      });
  }
  // Live follow of the wrap-2 slots: after a clip ends, play the next segment written after it
  // (oldest such first). Wait while it is still being muxed. The writer runs up to 1.2x, so playback can
  // fall a whole lap behind: then the next finished one is a newer version of the slot just played.
  // Falls back to name order when nothing is newer.
  var advancing = false;
  function advanceLive() {
    if (advancing) return;
    advancing = true;
    var curName = (activePlaylist()[index] || {}).name;
    var since = loadedModifiedMs;
    var sawGrowing = loadedGrowing;  // played live: its final mtime is newer, but it is the same minute
    var tries = 0;
    function pick() {
      var list = activePlaylist();
      var newer = list.filter(function (e) { return e.modifiedMs > since && (e.name !== curName || !sawGrowing); });
      if (!newer.length) return null;
      var next = newer[0];
      // Growing with a newer one after it = just closed, finished within ~2.5 s.
      return { item: next, growing: next.growing, closing: next.growing && newer.length > 1 };
    }
    function step() {
      fetchLists().then(function (files) {
        setPlaylists(files);
        // Still on the previous run's leftovers: no newer slot will come from them, so go straight to
        // the next one (oldest first, wrapping) instead of waiting.
        if (staleLoop[mode] && activePlaylist().length) {
          advancing = false;
          loadIndex(indexOfName(curName) + 1, true);
          return;
        }
        var p = pick();
        tries++;
        // A slot takes ~60 s to write: wait it out rather than play it live (that stalls at the write head).
        if (p && (!p.growing || tries >= 90)) {
          advancing = false;
          loadIndex(activePlaylist().indexOf(p.item), true);
          return;
        }
        if (!p && tries >= 90) {
          advancing = false;
          if (!activePlaylist().length) { setLabel(emptyLabel()); renderFileList(); return; }
          loadIndex(indexOfName(curName) + 1, true);
          return;
        }
        // Longer than a normal handover (~2 s): replay recent chunks instead of holding a frozen frame,
        // the next one when a replay ends or fails; the new slot cuts in as soon as it is finished.
        if (tries >= 3 && !(p && p.closing) && wantPlay && (!replay.active || video.ended) && startReplay()) {
          setTimeout(step, 1000);
          return;
        }
        if (!replay.active) setLabel(p ? ("Waiting for " + leafName(p.item.name) + " to finish writing…") : "Waiting for the next segment…");
        setTimeout(step, 1000);
      }).catch(function () {
        tries++;
        if (tries >= 20) { advancing = false; loadIndex(index + 1, true); return; }
        setTimeout(step, 1000);
      });
    }
    step();
  }
  // Launch pressed before this run wrote its first segment: start it when it appears (emptyListPoll).
  var waitingFirst = false;
  function initializePlayer() {
    var playlist = activePlaylist();
    if (!playlist.length) {
      waitingFirst = true;
      setLabel("Waiting for the first " + MODE_LABELS[mode].toLowerCase() + " segment of this run…");
      return;
    }
    waitingFirst = false;
    wantPlay = true;
    if (!video.src) loadIndex(index, true);
    else {
      applyRate();
      markPlayIntent("launch");
      var p = video.play();
      if (p && typeof p.then === "function") {
        p.then(function () { refreshSphereShader(); }).catch(function () {});
      } else {
        refreshSphereShader();
      }
    }
    showOverlay(false);
    // Give the mesh a moment after overlay hide / first paint.
    setTimeout(refreshSphereShader, 200);
    setTimeout(refreshSphereShader, 800);
  }
  if (launchBtn) launchBtn.onclick = initializePlayer;
  // An empty playlist (new run still standardizing / preparing) fills in by itself; if Launch was pressed,
  // or playback was following the slots when the list emptied, playback starts on the first segment.
  setInterval(function () {
    if (advancing || activePlaylist().length) return;
    fetchLists().then(function (files) {
      if (advancing || activePlaylist().length || !buildPlaylist(files, FOLDERS[mode]).length) return;
      var go = waitingFirst || (wantPlay && overlay.style.display === "none");
      applyFiles(files);
      if (go) initializePlayer();
    }).catch(function () {});
  }, 3000);
  MODES.forEach(function (m) {
    if (modeBtns[m]) modeBtns[m].onclick = function () { setMode(m, false); };
  });
  if (projSel) {
    try {
      var savedProj = localStorage.getItem(PROJ_KEY);
      if (savedProj) projSel.value = savedProj;
    } catch (eProj) {}
    projSel.onchange = function () {
      try { localStorage.setItem(PROJ_KEY, projSel.value); } catch (eP2) {}
      var item = activePlaylist()[index];
      var p = applyProjection(item);
      if (item) setLabel(clipLabel(item, p));
      refreshSphereShader();
    };
  }
  // Flat screen aspect is known only once the video's size is.
  video.addEventListener("loadedmetadata", function () {
    if (window.__xrProjection === "flat") applyProjection(activePlaylist()[index]);
  });
  if (refreshBtn) refreshBtn.onclick = function () { refreshPlaylists(); };
  var zoomEl = document.getElementById("xr-zoom");
  if (zoomEl) {
    window.__xrZoom = Number(zoomEl.value) || 1;
    zoomEl.addEventListener("input", function () {
      window.__xrZoom = Number(zoomEl.value) || 1;
      rebuildDomes();
    });
  }
  var distEl = document.getElementById("xr-dist");
  if (distEl) {
    window.__xrDist = Number(distEl.value) || 0;
    distEl.addEventListener("input", function () {
      window.__xrDist = Number(distEl.value) || 0;
      // followHead reads __xrDist every immersive frame; nudge once for immediate feedback.
      eachSphereComp(function (comp) { comp.followHead(); });
    });
  }
  if (chromaToggle) chromaToggle.onchange = function () { syncShaderToggles(); refreshSphereShader(); };
  if (chromaKeyEl) chromaKeyEl.oninput = function () { applyChromaKey(chromaKeyEl.value); };
  if (chromaKeyPlayEl) chromaKeyPlayEl.oninput = function () { applyChromaKey(chromaKeyPlayEl.value); };
  Array.prototype.forEach.call(document.querySelectorAll(".xr-key-swatches button"), function (b) {
    b.onclick = function () { applyChromaKey(b.getAttribute("data-key")); };
  });
  try {
    var savedKey = localStorage.getItem(KEY_KEY);
    if (savedKey && HEX_RE.test(savedKey)) applyChromaKey(savedKey);
  } catch (eKey) {}
  // Fisheye background (Resolve-FisheyeBackgroundColor.ps1): a key color means the area around the
  // fisheye circles is meant to be keyed out -> Chroma on with that key. Black = Chroma on with key
  // #000000, which xr-components.js treats as a luma key (near-black pixels -> passthrough; very dark
  // scene content shows the room too).
  (function applyBackgroundDefaults() {
    var bg = CFG.fisheyeBackground || {};
    var name = String(bg.name || "black");
    var css = String(bg.css || "");
    if (name === "black") css = "#000000";
    if (chromaToggle) chromaToggle.checked = true;
    if (HEX_RE.test(css)) applyChromaKey(css);
    else syncShaderToggles();
  })();
  if (sbsToggle) sbsToggle.onchange = function () { syncShaderToggles(); refreshSphereShader(); };
  if (reopenBtn) {
    reopenBtn.onclick = function () {
      showOverlay(true);
      setLabel("Stopped — pick a file, then Launch Engine");
      renderFileList();
    };
  }
  function togglePlayPause(source) {
    if (!video || !video.src) return;
    markPlayIntent(source || "page");
    if (video.paused) {
      wantPlay = true;
      var p = video.play();
      if (p && typeof p.then === "function") {
        p.then(function () { refreshSphereShader(); syncPlayPauseLabel(); }).catch(function () {});
      } else {
        refreshSphereShader();
        syncPlayPauseLabel();
      }
    } else {
      video.pause();
      wantPlay = false;
      syncPlayPauseLabel();
    }
  }
  // Always the <video>, Chroma on or off: the browser player has full resolution and its
  // own controls (screen size, brightness, 180/3D menu). Keying only pays off in AR.
  function toggleFullscreen() {
    if (document.fullscreenElement) {
      document.exitFullscreen();
      return;
    }
    if (xrIsPresenting()) return;
    var request = video.requestFullscreen || video.webkitRequestFullscreen;
    if (!request) return;
    var result = request.call(video);
    if (result && result.catch) {
      result.catch(function (e) {
        try { xrLog("fullscreen-failed", { error: String(e) }); } catch (eLog) {}
      });
    }
  }
  function onFullscreenChange() {
    var full = document.fullscreenElement;
    video.controls = full === video;
    if (fullscreenBtn) fullscreenBtn.textContent = full ? "Exit Fullscreen" : "Fullscreen";
    try { xrLog("fullscreen", { on: !!full }); } catch (eLog) {}
    // Back to the normal preview: rebind, or the plane stays on the fullscreen path.
    if (!full) {
      try { xrClearComponentModes(); } catch (eModes) {}
      try { refreshSphereShader(); } catch (eShader) {}
    }
  }
  document.addEventListener("fullscreenchange", onFullscreenChange);
  function isXrChromeTarget(el) {
    if (!el || !el.closest) return false;
    return !!el.closest(
      "#xr-transport, #xr-reopen, #overlay, #xr-avs-panel,"
      + " .a-enter-vr, .a-enter-ar, .a-dialog, .a-modal, button, input, select, a, label"
    );
  }
  if (playPauseBtn) playPauseBtn.onclick = function () { togglePlayPause("button"); };
  // Click / tap the scene (not chrome) toggles play/pause during playback.
  document.addEventListener("click", function (e) {
    if (overlay && overlay.style.display !== "none") return;
    if (isXrChromeTarget(e.target)) return;
    // The fullscreen <video> has native controls. A tap here would toggle twice.
    if (document.fullscreenElement === video) return;
    togglePlayPause("tap");
  });
  // Quest controller trigger (WebXR select) toggles play/pause in AR/VR.
  (function wireXrTriggerPlayPause() {
    var lastMs = 0;
    var boundSession = null;
    function onSelect(ev) {
      try {
        if (ev && ev.inputSource && ev.inputSource.targetRayMode === "gaze") return;
      } catch (eGaze) {}
      if (overlay && overlay.style.display !== "none") return;
      var now = Date.now();
      if (now - lastMs < 280) return;
      lastMs = now;
      var src = "select";
      try {
        var input = ev && ev.inputSource;
        if (input) src = (input.handedness || "?") + (input.hand ? " pinch" : " trigger");
      } catch (eSrc) {}
      togglePlayPause(src);
    }
    function unbind() {
      if (!boundSession) return;
      try { boundSession.removeEventListener("select", onSelect); } catch (eOff) {}
      boundSession = null;
    }
    function bind() {
      unbind();
      var session = null;
      try {
        var scene = document.querySelector("a-scene");
        session = scene && scene.renderer && scene.renderer.xr && scene.renderer.xr.getSession
          ? scene.renderer.xr.getSession()
          : null;
      } catch (eSess) {}
      if (!session) return;
      boundSession = session;
      try { session.addEventListener("select", onSelect); } catch (eOn) {}
    }
    var sceneEl = document.querySelector("a-scene");
    if (sceneEl) {
      sceneEl.addEventListener("enter-vr", function () { setTimeout(bind, 0); setTimeout(bind, 200); });
      sceneEl.addEventListener("exit-vr", unbind);
    }
  })();
  if (fullscreenBtn) fullscreenBtn.onclick = toggleFullscreen;
  if (seekBackBtn) seekBackBtn.onclick = function () { seekBy(-10); };
  if (seekFwdBtn) seekFwdBtn.onclick = function () { seekBy(10); };
  if (seekEl) {
    function beginSeekDrag() { seekDragging = true; }
    // Always seek on input — do not require pointerdown (Quest/PC often skip it on range).
    seekEl.addEventListener("pointerdown", beginSeekDrag);
    seekEl.addEventListener("mousedown", beginSeekDrag);
    seekEl.addEventListener("touchstart", beginSeekDrag, { passive: true });
    seekEl.addEventListener("input", function () {
      seekDragging = true;
      applySeekTime(parseFloat(seekEl.value));
    });
    seekEl.addEventListener("change", function () {
      applySeekTime(parseFloat(seekEl.value));
      seekDragging = false;
    });
    window.addEventListener("pointerup", endSeekDrag);
    window.addEventListener("pointercancel", endSeekDrag);
    window.addEventListener("mouseup", endSeekDrag);
    window.addEventListener("touchend", endSeekDrag);
    window.addEventListener("blur", endSeekDrag);
  }
  if (prevBtn) prevBtn.onclick = function () {
    if (!activePlaylist().length) return;
    loadIndex(index - 1, wantPlay && !video.paused);
  };
  if (nextBtn) nextBtn.onclick = function () {
    if (!activePlaylist().length) return;
    loadIndex(index + 1, wantPlay && !video.paused);
  };
  if (rateSel) {
    rateSel.value = String(readRate());
    rateSel.onchange = function () {
      var v = parseFloat(rateSel.value);
      if (!isFinite(v)) v = 1;
      writeRate(v);
      applyRate();
    };
  }
  function onVolumeInput(e) {
    applyVolume(e && e.target ? e.target.value : readVolume());
  }
  if (volumeEl) {
    volumeEl.value = String(readVolume());
    volumeEl.addEventListener("input", onVolumeInput);
  }
  if (volumeLaunchEl) {
    volumeLaunchEl.value = String(readVolume());
    volumeLaunchEl.addEventListener("input", onVolumeInput);
  }
  applyVolume(readVolume());
  video.addEventListener("loadedmetadata", function () { applyVolume(readVolume()); });
  video.addEventListener("timeupdate", syncTransportUI);
  video.addEventListener("durationchange", syncTransportUI);
  video.addEventListener("loadedmetadata", syncTransportUI);
  video.addEventListener("seeked", function () {
    kickAv1Texture();
    refreshSphereShader();
    syncTransportUI();
  });
  video.addEventListener("progress", syncTransportUI);
  // Play / pause record: what did it (the page's own reason within 1.5 s, else ended / exit-vr /
  // native controls / external = Quest or the browser), so a pause nobody asked for shows up in
  // playlist-xr-server.log. The native fullscreen controls are the user: they set wantPlay.
  function playPauseSource() {
    if (playIntent && Date.now() - playIntentMs < 1500) return playIntent;
    if (video.ended) return "ended";
    if (__xrDs.exiting || __xrDs.resumeAfterExit) return "exit-vr";
    if (document.fullscreenElement === video) return "native-controls";
    return "external";
  }
  function onPlayPause(e) {
    syncPlayPauseLabel();
    var source = playPauseSource();
    if (source === "native-controls") wantPlay = e.type === "play";
    try { xrLog("playback-" + e.type, playbackState({ source: source, wantPlay: wantPlay })); } catch (eL) {}
  }
  video.addEventListener("play", onPlayPause);
  video.addEventListener("pause", onPlayPause);
  video.addEventListener("ended", function () {
    if (!activePlaylist().length) return;
    advanceLive();
  });
  // Seconds buffered past the playhead (0 = the decoder is starved).
  function bufferedAhead() {
    try {
      var t = Number(video.currentTime) || 0;
      var b = video.buffered;
      for (var i = 0; i < b.length; i++) {
        if (t >= b.start(i) - 0.1 && t <= b.end(i)) return Math.round((b.end(i) - t) * 10) / 10;
      }
    } catch (e) {}
    return 0;
  }
  function playbackState(extra) {
    var s = {
      t: Math.round((Number(video.currentTime) || 0) * 10) / 10,
      dur: Math.round(mediaDuration() * 10) / 10,
      ahead: bufferedAhead(),
      readyState: video.readyState,
      networkState: video.networkState,
      name: replay.active ? replay.active.name : (activePlaylist()[index] || {}).name
    };
    if (replay.active) s.replay = true;
    for (var k in (extra || {})) s[k] = extra[k];
    return s;
  }
  // Stall record: the server copies playback-* lines into playlist-xr-server.log, so a stall can be
  // read after the run. "waiting" = the decoder ran out of data; "stalled" = the network delivered
  // nothing for ~3 s while loading; "resumed" = playing again after a wait (ms = how long it took).
  var waitStartMs = 0;
  video.addEventListener("waiting", function () {
    if (!waitStartMs) waitStartMs = Date.now();
    try { xrLog("playback-waiting", playbackState()); } catch (eL) {}
  });
  video.addEventListener("stalled", function () {
    try { xrLog("playback-stalled", playbackState({ paused: video.paused })); } catch (eL) {}
  });
  video.addEventListener("playing", function () {
    if (!waitStartMs) return;
    var ms = Date.now() - waitStartMs;
    waitStartMs = 0;
    try { xrLog("playback-resumed", playbackState({ ms: ms })); } catch (eL) {}
  });
  video.addEventListener("emptied", function () { waitStartMs = 0; });
  // Safety net. Mid-clip, Quest Browser can sit on an empty buffer at ~80 Mbit/s until the element is
  // paused and played again (that restarts its loader), so after 3 s without progress the watchdog does
  // that, and after 6 s it seeks to the same spot (a fresh Range request). A clip that still won't move
  // (slot rewritten before the server could snapshot it, short final cluster, audio/video tail mismatch)
  // never fires "ended": a 6 s stall within 8 s of the end, or 20 s anywhere, counts as the end.
  // Paused while the page still wants to play (Quest / the browser paused it, e.g. another app took
  // the audio): after 2 s, play again, at most 3 tries 2 s apart per pause. A user pause clears
  // wantPlay, so it is never undone; an ended clip or an Exit VR teardown is left alone.
  var autoResume = { sinceMs: 0, tries: 0, lastTryMs: 0 };
  function autoResumeTick(now) {
    var blocked = !wantPlay || !video.paused || video.ended || !video.src || advancing || seekDragging
      || __xrDs.exiting || __xrDs.resumeAfterExit || document.fullscreenElement === video;
    if (blocked) {
      if (!video.paused) autoResume.tries = 0;
      autoResume.sinceMs = 0;
      return;
    }
    if (!autoResume.sinceMs) autoResume.sinceMs = now;
    if (now - autoResume.sinceMs < 2000 || autoResume.tries >= 3 || now - autoResume.lastTryMs < 2000) return;
    autoResume.tries++;
    autoResume.lastTryMs = now;
    var tries = autoResume.tries;
    try { xrLog("playback-auto-resume", playbackState({ tries: tries, pausedMs: now - autoResume.sinceMs })); } catch (eL) {}
    markPlayIntent("auto-resume");
    try {
      var p = video.play();
      if (p && typeof p.catch === "function") {
        p.catch(function (e) {
          try { xrLog("playback-auto-resume-failed", playbackState({ tries: tries, error: String(e) })); } catch (eL2) {}
        });
      }
    } catch (eP) {}
  }
  (function stallWatchdog() {
    var lastT = -1;
    var lastMoveMs = Date.now();
    var nudges = 0;
    setInterval(function () {
      var now = Date.now();
      var cur = Number(video.currentTime) || 0;
      autoResumeTick(now);
      if (!wantPlay || video.paused || advancing || !video.src || seekDragging) {
        lastT = cur;
        lastMoveMs = now;
        nudges = 0;
        return;
      }
      if (Math.abs(cur - lastT) > 0.05) {
        if (nudges) try { xrLog("playback-nudge-ok", playbackState({ nudges: nudges, ms: now - lastMoveMs })); } catch (eL) {}
        lastT = cur;
        lastMoveMs = now;
        nudges = 0;
        return;
      }
      var dur = mediaDuration();
      var stalledMs = now - lastMoveMs;
      // 6 s near the end, or 20 s anywhere (unknown duration: a live slot stalled at its write head).
      var nearEnd = dur > 0 && dur - cur <= 8;
      if ((nearEnd && stalledMs >= 6000) || stalledMs >= 20000) {
        try { xrLog("stall-advance", playbackState({ nearEnd: nearEnd, nudges: nudges })); } catch (eL) {}
        lastMoveMs = now;
        nudges = 0;
        if (activePlaylist().length) advanceLive();
        return;
      }
      if (nudges < 2 && stalledMs >= 3000 * (nudges + 1)) {
        nudges++;
        var how = nudges === 1 ? "pause-play" : "seek";
        try { xrLog("playback-nudge", playbackState({ how: how, stalledMs: stalledMs })); } catch (eL) {}
        try {
          if (how === "pause-play") {
            markPlayIntent("nudge");
            video.pause();
            var p = video.play();
            if (p && typeof p.catch === "function") p.catch(function () {});
          } else {
            video.currentTime = cur;
          }
        } catch (eNudge) {}
      }
    }, 1000);
  })();
  // A clip that fails while following the live slots (the server answers 410 once a version is gone)
  // moves on to the next segment; only repeated failures drop back to the file list.
  var errorStreak = 0;
  video.addEventListener("playing", function () { errorStreak = 0; });
  video.addEventListener("error", function () {
    var playlist = activePlaylist();
    var item = playlist[index];
    var err = video.error;
    try { xrLog("media-error", { name: item && item.name, code: err && err.code, msg: err && err.message, streak: errorStreak + 1 }); } catch (eL) {}
    if (!video.getAttribute("src")) return;  // src removed on purpose (home / mode switch)
    if (replay.active) {
      // A replay that will not load (its copy was pruned: 410): drop it; the wait loop tries the other.
      var dead = replay.active;
      replay.recent = replay.recent.filter(function (e) { return e !== dead; });
      replay.active = null;
      return;
    }
    if (wantPlay && playlist.length && ++errorStreak <= 3) {
      setLabel("Could not play " + leafName(item && item.name) + " — moving to the next segment…");
      advanceLive();
      return;
    }
    errorStreak = 0;
    setLabel("Could not load " + (item && item.name ? item.name : "media")
      + (playlist.length > 1 ? " — pick another from the list" : " (no finished segment yet?)"));
    wantPlay = false;
    showOverlay(true);
    renderFileList();
  });
  mode = readMode();
  syncModeButtons();
  showOverlay(true);
  try {
    var params = new URLSearchParams(window.location.search || "");
    var qMode = params.get("mode");
    var hashMode = String(window.location.hash || "").replace(/^#/, "");
    if (qMode) mode = normalizeMode(qMode);
    else if (hashMode) mode = normalizeMode(hashMode);
    writeMode(mode);
    syncModeButtons();
  } catch (e) {}
  (function probeWebXR() {
    var el = document.getElementById("xr-webxr-status");
    if (!el) return;
    var secure = !!(window.isSecureContext);
    var origin = String(location.origin || "");
    function setStatus(msg) { el.textContent = msg; }
    if (!navigator.xr) {
      setStatus("WebXR API missing — origin " + origin
        + (secure ? " (secure context OK)" : " (NOT a secure context — need https:// tunnel or Quest flags)"));
      return;
    }
    var done = false;
    function finish(vr, ar) {
      if (done) return;
      done = true;
      setStatus("WebXR @ " + origin
        + " — immersive-vr: " + (vr ? "yes" : "no")
        + ", immersive-ar (passthrough): " + (ar ? "yes — use Enter AR" : "no")
        + (secure ? "" : " — insecure context"));
    }
    var timeout = setTimeout(function () {
      if (done) return;
      done = true;
      setStatus("WebXR probe timed out @ " + origin
        + (secure ? "" : " — insecure context; PC preview still works after Launch"));
    }, 2500);
    Promise.all([
      navigator.xr.isSessionSupported("immersive-vr").catch(function () { return false; }),
      navigator.xr.isSessionSupported("immersive-ar").catch(function () { return false; })
    ]).then(function (bits) {
      clearTimeout(timeout);
      finish(!!bits[0], !!bits[1]);
    }).catch(function () {
      clearTimeout(timeout);
      finish(false, false);
    });
  })();
  refreshPlaylists();
})();

// StreamTo3D conversion settings (IPD frame stretch, detect scenes, stabilize eye views). The server keeps
// them in streamto3d-avs-settings.json; Run-TranscodeFfmpeg.ps1 rewrites the clip's AVS and restarts the
// export at the next minute segment, so a change shows from the segment after the one being written.
(function () {
  var panel = document.getElementById("xr-avs-panel");
  if (!panel) return;
  var URL_ = "xr_avs_settings.json";
  var el = {
    stretch: document.getElementById("xr-avs-stretch"),
    stretchVal: document.getElementById("xr-avs-stretch-val"),
    scene: document.getElementById("xr-avs-scene"),
    sceneThr: document.getElementById("xr-avs-scene-thr"),
    sceneThrVal: document.getElementById("xr-avs-scene-thr-val"),
    stab: document.getElementById("xr-avs-stab"),
    stabThr: document.getElementById("xr-avs-stab-thr"),
    stabThrVal: document.getElementById("xr-avs-stab-thr-val"),
    reset: document.getElementById("xr-avs-reset"),
    close: document.getElementById("xr-avs-close"),
    status: document.getElementById("xr-avs-status")
  };
  var state = null;
  var editing = false;   // a slider is held: do not overwrite it from a poll
  var saveTimer = 0;
  var pollTimer = 0;
  var sending = 0;

  function stabText(v) { return v <= 0 ? "Full" : (v / 2) + "%"; }
  function summary(v) {
    if (!v) return "";
    return "stretch " + v.frameStretch + "%, scenes "
      + (v.sceneDetect ? v.sceneThreshold + "%" : "off") + ", stabilize "
      + (v.stabilize ? stabText(v.stabilizeThreshold).toLowerCase() : "off");
  }
  function same(a, b) {
    if (!a || !b) return false;
    return ["frameStretch", "sceneDetect", "sceneThreshold", "stabilize", "stabilizeThreshold"].every(function (k) {
      return Number(a[k]) === Number(b[k]);
    });
  }
  // Times in the PC's local zone (server pcTimezone), not the headset's: a Quest left on UTC showed UTC.
  function clock(t) {
    var ms = typeof t === "number" ? t : new Date(t).getTime();
    if (!isFinite(ms) || ms <= 0) return "";
    var tz = (state && state.pcTimezone) || null;
    if (!tz || typeof tz.offsetMin !== "number") return new Date(ms).toLocaleTimeString();
    var s = new Date(ms + tz.offsetMin * 60000).toLocaleTimeString([], { timeZone: "UTC" });
    return tz.name ? s + " " + tz.name : s;
  }
  function mmss(sec) {
    sec = Math.max(0, Math.floor(Number(sec) || 0));
    return Math.floor(sec / 60) + ":" + String(sec % 60).padStart(2, "0");
  }
  function labels() {
    el.stretchVal.textContent = el.stretch.value + "%";
    el.sceneThrVal.textContent = el.sceneThr.value + "%";
    el.stabThrVal.textContent = stabText(Number(el.stabThr.value));
    el.sceneThr.parentNode.classList.toggle("off", !el.scene.checked);
    el.stabThr.parentNode.classList.toggle("off", !el.stab.checked);
  }
  function setStatus(text, cls) {
    el.status.textContent = text;
    el.status.className = cls || "";
  }
  function render() {
    if (!state) return;
    if (!state.available) {
      setStatus("StreamTo3D.gui.template.avs has no settings labels: rebuild it from StreamTo3D 6.0.8+ GUI output.", "bad");
      return;
    }
    var v = state.effective;
    if (!editing && !saveTimer && !sending) {
      el.stretch.value = v.frameStretch;
      el.scene.checked = !!v.sceneDetect;
      el.sceneThr.value = v.sceneThreshold;
      el.stab.checked = !!v.stabilize;
      el.stabThr.value = v.stabilizeThreshold;
      labels();
    }
    var st = state.status || {};
    var custom = Object.keys(state.overrides || {}).length > 0;
    var lines = ["Template: " + summary(state.template) + (custom ? "" : " (in use)") + "."];
    var cls = "";
    if (!st.running) {
      lines.push("No export running: applies when the next clip's export starts.");
    } else if (st.state === "pending") {
      lines.push("Saved. " + (st.workflow || "Export") + " restarts at the next minute segment with the new settings…");
      cls = "warn";
    } else if (same(st.values, v)) {
      var fs = st.firstSegment;
      lines.push((st.workflow || "Export") + " uses this from " + mmss(st.fromSec) + " of the clip"
        + (st.slot >= 0 ? " (slot " + String(st.slot).padStart(2, "0") + ")" : "") + ", since " + clock(st.updatedUtc) + "."
        + (fs && fs.name
          ? " First segment with it: " + fs.name + " (finished " + clock(Number(fs.modifiedMs)) + "; tagged in the list)."
          : (st.change ? " Its first segment is still being written." : "")));
    } else {
      lines.push("Saved. The export picks it up within a few seconds and switches at the next minute segment.");
      cls = "warn";
    }
    setStatus(lines.join(" "), cls);
  }
  function load() {
    return fetch(URL_, { cache: "no-store" }).then(function (r) { return r.json(); }).then(function (j) {
      state = j;
      render();
    }).catch(function (e) { setStatus("Could not load settings: " + e, "bad"); });
  }
  function post(body) {
    sending++;
    return fetch(URL_, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })
      .then(function (r) { return r.json(); })
      .then(function (j) {
        sending--;
        if (j && j.ok) { state = j; render(); }
        else setStatus("Not saved: " + ((j && j.error) || "server error"), "bad");
      })
      .catch(function (e) { sending--; setStatus("Not saved: " + e, "bad"); });
  }
  function current() {
    return {
      frameStretch: Number(el.stretch.value),
      sceneDetect: el.scene.checked ? 1 : 0,
      sceneThreshold: Number(el.sceneThr.value),
      stabilize: el.stab.checked ? 1 : 0,
      stabilizeThreshold: Number(el.stabThr.value)
    };
  }
  function queueSave() {
    labels();
    clearTimeout(saveTimer);
    setStatus("Saving…", "warn");
    saveTimer = setTimeout(function () {
      saveTimer = 0;
      // All back at the template's values = a reset (no overrides), so a later template rebuild applies.
      var cur = current(), tpl = (state && state.template) || {};
      var allTemplate = Object.keys(cur).every(function (k) { return Number(tpl[k]) === cur[k]; });
      post(allTemplate ? { action: "reset" } : cur);
    }, 500);
  }
  [el.stretch, el.sceneThr, el.stabThr].forEach(function (r) {
    r.addEventListener("input", function () { editing = true; labels(); });
    r.addEventListener("change", function () { editing = false; queueSave(); });
    r.addEventListener("pointerup", function () { editing = false; });
  });
  [el.scene, el.stab].forEach(function (c) { c.addEventListener("change", queueSave); });
  // -/+ : one step per tap (easier than dragging with a Quest controller); taps within 0.5 s save once.
  Array.prototype.forEach.call(panel.querySelectorAll(".xr-avs-step"), function (b) {
    b.addEventListener("click", function () {
      var r = document.getElementById(b.getAttribute("data-for"));
      if (!r) return;
      var v = Number(r.value) + Number(b.getAttribute("data-step")) * (Number(r.step) || 1);
      v = Math.min(Number(r.max), Math.max(Number(r.min), v));
      if (v === Number(r.value)) return;
      r.value = String(v);
      editing = false;
      queueSave();
    });
  });
  el.reset.addEventListener("click", function () { clearTimeout(saveTimer); saveTimer = 0; editing = false; post({ action: "reset" }); });

  function poll() {
    clearTimeout(pollTimer);
    if (panel.hidden) return;
    load().then(function () { pollTimer = setTimeout(poll, 3000); });
  }
  function show(on) {
    panel.hidden = !on;
    if (on) poll(); else clearTimeout(pollTimer);
  }
  el.close.addEventListener("click", function () { show(false); });
  Array.prototype.forEach.call(document.querySelectorAll(".xr-avs-open"), function (b) {
    b.addEventListener("click", function (e) { e.stopPropagation(); show(panel.hidden); });
  });
  panel.addEventListener("click", function (e) { e.stopPropagation(); });
  // A click outside the open panel closes it and goes no further (no play/pause toggle, no button under it).
  // Capture phase, so it runs before the page's own click handlers. A pending save still goes out.
  document.addEventListener("click", function (e) {
    if (panel.hidden || panel.contains(e.target)) return;
    e.stopPropagation();
    e.preventDefault();
    show(false);
  }, true);
})();
