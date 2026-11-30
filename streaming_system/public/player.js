/* global Hls */
(() => {
  'use strict';

  const MAX_BUFFER_AHEAD_SEC = 10.0;
  const RESUME_BUFFER_BELOW_SEC = 8.5;
  const SEEK_DEBOUNCE_MS = 120;

  const video = document.getElementById('video');
  const videoSelect = document.getElementById('videoSelect');
  const manifestInput = document.getElementById('manifestInput');
  const loadBtn = document.getElementById('loadBtn');
  const qualityButtons = document.getElementById('qualityButtons');
  const dataSaverBtn = document.getElementById('dataSaverBtn');
  const dataSaverLabel = document.getElementById('dataSaverLabel');
  const resetStatsBtn = document.getElementById('resetStatsBtn');

  const statQuality = document.getElementById('statQuality');
  const statBuffer = document.getElementById('statBuffer');
  const statFetchState = document.getElementById('statFetchState');
  const statData = document.getElementById('statData');
  const statAborted = document.getElementById('statAborted');
  const emptyHint = document.getElementById('emptyHint');

  const telemetry = {
    totalBytesLoaded: 0,
    abortedRequests: 0,
    activeControllers: new Set(),
    pausedAtCap: false,
    fastStartPending: false,
    qualityMode: 'auto', // 'auto' | '360' | '480' | '720'
    dataSaver: window.matchMedia('(max-width: 768px), (pointer: coarse)').matches,
  };

  let hls = null;
  let seekDebounceTimer = null;
  let telemetryTimer = null;

  function formatMb(bytes) {
    return `${(Math.max(0, bytes) / (1024 * 1024)).toFixed(2)} MB`;
  }

  function getBufferedAhead(mediaEl) {
    const t = mediaEl.currentTime || 0;
    const ranges = mediaEl.buffered;
    for (let i = 0; i < ranges.length; i += 1) {
      if (t >= ranges.start(i) - 0.25 && t <= ranges.end(i)) {
        return Math.max(0, ranges.end(i) - t);
      }
    }
    return 0;
  }

  function abortAllInFlight() {
    for (const entry of Array.from(telemetry.activeControllers)) {
      if (!entry.aborted) {
        entry.aborted = true;
        telemetry.abortedRequests += 1;
        entry.controller.abort();
      }
    }
    telemetry.activeControllers.clear();
  }

  /**
   * Custom hls.js loader backed by fetch() + AbortController so:
   * 1. Exact bytes received over the network are counted live.
   * 2. Calling stopLoad() or seeking aborts the real browser request cleanly.
   */
  class TrackedFetchLoader {
    constructor(config) {
      this.config = config;
      this.context = null;
      this.callbacks = null;
      this.activeEntry = null;
      this.stats = {
        aborted: false,
        loaded: 0,
        total: 0,
        retry: 0,
        chunkCount: 0,
        bwEstimate: 0,
        loading: { start: 0, first: 0, end: 0 },
        parsing: { start: 0, end: 0 },
        buffering: { start: 0, first: 0, end: 0 },
      };
    }

    destroy() {
      this.abort();
    }

    abort() {
      if (this.activeEntry && !this.activeEntry.aborted) {
        this.activeEntry.aborted = true;
        this.stats.aborted = true;
        telemetry.abortedRequests += 1;
        this.activeEntry.controller.abort();
      }
      if (this.activeEntry) {
        telemetry.activeControllers.delete(this.activeEntry);
        this.activeEntry = null;
      }
      renderTelemetry();
    }

    async load(context, config, callbacks) {
      this.context = context;
      this.callbacks = callbacks;
      this.stats.loading.start = performance.now();

      const controller = new AbortController();
      const entry = { controller, aborted: false };
      this.activeEntry = entry;
      telemetry.activeControllers.add(entry);
      renderTelemetry();

      const headers = new Headers();
      if (
        Number.isFinite(context.rangeStart) &&
        Number.isFinite(context.rangeEnd) &&
        context.rangeEnd >= context.rangeStart
      ) {
        headers.set('Range', `bytes=${context.rangeStart}-${context.rangeEnd}`);
      }

      try {
        const res = await fetch(context.url, {
          method: 'GET',
          headers,
          signal: controller.signal,
          mode: 'cors',
        });

        if (!res.ok) {
          throw new Error(`HTTP ${res.status}`);
        }

        const contentLen = Number(res.headers.get('content-length') || 0);
        this.stats.total = contentLen;
        this.stats.loading.first = performance.now();

        const isBinary = context.responseType === 'arraybuffer';
        if (!res.body) {
          const data = isBinary ? await res.arrayBuffer() : await res.text();
          const byteLen = isBinary
            ? data.byteLength
            : new TextEncoder().encode(data).byteLength;
          this.stats.loaded = byteLen;
          this.stats.total = this.stats.total || byteLen;
          this.stats.loading.end = performance.now();
          telemetry.totalBytesLoaded += byteLen;
          telemetry.activeControllers.delete(entry);
          this.activeEntry = null;
          callbacks.onSuccess(
            { url: res.url || context.url, data },
            this.stats,
            context,
            res
          );
          renderTelemetry();
          return;
        }

        const reader = res.body.getReader();
        const chunks = [];
        let received = 0;

        while (true) {
          const { done, value } = await reader.read();
          if (done) break;
          if (value && value.byteLength > 0) {
            chunks.push(value);
            received += value.byteLength;
            this.stats.loaded = received;
            this.stats.chunkCount += 1;
            telemetry.totalBytesLoaded += value.byteLength;
            if (typeof callbacks.onProgress === 'function') {
              callbacks.onProgress(this.stats, context, value, res);
            }
          }
        }

        this.stats.loading.end = performance.now();
        this.stats.total = this.stats.total || received;
        telemetry.activeControllers.delete(entry);
        this.activeEntry = null;

        const merged = new Uint8Array(received);
        let offset = 0;
        for (const c of chunks) {
          merged.set(c, offset);
          offset += c.byteLength;
        }

        const data = isBinary
          ? merged.buffer
          : new TextDecoder('utf-8').decode(merged);

        callbacks.onSuccess(
          { url: res.url || context.url, data },
          this.stats,
          context,
          res
        );
        renderTelemetry();
      } catch (err) {
        telemetry.activeControllers.delete(entry);
        this.activeEntry = null;
        if (entry.aborted || controller.signal.aborted) {
          if (typeof callbacks.onAbort === 'function') {
            callbacks.onAbort(this.stats, context, err);
          }
          renderTelemetry();
          return;
        }
        callbacks.onError(
          { code: 0, text: err ? err.message : 'Network error' },
          context,
          err,
          this.stats
        );
        renderTelemetry();
      }
    }
  }

  function findLevelIndexByHeight(targetHeight) {
    if (!hls || !hls.levels || hls.levels.length === 0) return -1;
    let bestIdx = 0;
    let bestDiff = Infinity;
    for (let i = 0; i < hls.levels.length; i += 1) {
      const h = hls.levels[i].height || 0;
      const diff = Math.abs(h - targetHeight);
      if (diff < bestDiff) {
        bestDiff = diff;
        bestIdx = i;
      }
    }
    return bestIdx;
  }

  function getLowestLevelIndex() {
    if (!hls || !hls.levels || hls.levels.length === 0) return 0;
    let lowIdx = 0;
    let lowBw = Infinity;
    for (let i = 0; i < hls.levels.length; i += 1) {
      const bw = hls.levels[i].bitrate || Infinity;
      if (bw < lowBw) {
        lowBw = bw;
        lowIdx = i;
      }
    }
    return lowIdx;
  }

  function applyEffectiveQuality() {
    if (!hls) return;

    if (telemetry.dataSaver) {
      const lowIdx = getLowestLevelIndex();
      hls.autoLevelCapping = lowIdx;
      hls.currentLevel = lowIdx; // Immediate flush of unplayed forward buffer
    } else if (telemetry.qualityMode === 'auto') {
      hls.autoLevelCapping = -1;
      hls.currentLevel = -1;
    } else {
      const targetH = Number(telemetry.qualityMode);
      const idx = findLevelIndexByHeight(targetH);
      hls.autoLevelCapping = -1;
      if (idx >= 0) {
        hls.currentLevel = idx; // Instant quality switch
      }
    }

    // Abort any older resolution fetch in progress and resume from playhead if below buffer cap.
    abortAllInFlight();
    if (!telemetry.pausedAtCap) {
      hls.startLoad(video.currentTime || 0);
    }
    renderQualityUi();
    renderTelemetry();
  }

  function renderQualityUi() {
    const buttons = qualityButtons.querySelectorAll('.pill');
    for (const btn of buttons) {
      const isSelected = btn.dataset.quality === telemetry.qualityMode && !telemetry.dataSaver;
      btn.classList.toggle('active', isSelected);
    }
    dataSaverBtn.setAttribute('aria-pressed', String(telemetry.dataSaver));
    dataSaverLabel.textContent = telemetry.dataSaver ? 'ON (360p)' : 'OFF';
  }

  function activeLevelLabel() {
    if (!hls || !hls.levels || hls.levels.length === 0) return '—';
    const idx =
      hls.currentLevel >= 0
        ? hls.currentLevel
        : hls.loadLevel >= 0
          ? hls.loadLevel
          : 0;
    const lvl = hls.levels[idx];
    const hLabel = lvl && lvl.height ? `${lvl.height}p` : `L${idx}`;
    if (telemetry.dataSaver) return `${hLabel} (Data Saver)`;
    if (telemetry.qualityMode === 'auto') return `${hLabel} (Auto)`;
    return `${hLabel} (Manual)`;
  }

  function renderTelemetry() {
    const ahead = getBufferedAhead(video);
    statQuality.textContent = activeLevelLabel();
    statBuffer.textContent = `${ahead.toFixed(1)}s / ${MAX_BUFFER_AHEAD_SEC.toFixed(1)}s`;
    statData.textContent = formatMb(telemetry.totalBytesLoaded);
    statAborted.textContent = String(telemetry.abortedRequests);

    if (telemetry.activeControllers.size > 0) {
      statFetchState.textContent = `Fetching (${telemetry.activeControllers.size})`;
      statFetchState.className = 'badge badge-fetching';
    } else if (telemetry.pausedAtCap) {
      statFetchState.textContent = 'Paused @ 10s Cap';
      statFetchState.className = 'badge badge-paused';
    } else {
      statFetchState.textContent = 'Idle';
      statFetchState.className = 'badge badge-idle';
    }
  }

  /**
   * Enforces the strict 10-second forward buffer cap by stopping segment
   * loading when >= 10s is buffered and resuming only when buffer drops < 8.5s.
   */
  function enforceStrictBufferCap() {
    if (!hls || video.seeking) return;
    const ahead = getBufferedAhead(video);

    if (!telemetry.pausedAtCap && ahead >= MAX_BUFFER_AHEAD_SEC) {
      telemetry.pausedAtCap = true;
      hls.stopLoad();
      abortAllInFlight();
    } else if (telemetry.pausedAtCap && ahead < RESUME_BUFFER_BELOW_SEC) {
      telemetry.pausedAtCap = false;
      hls.startLoad();
    }
    renderTelemetry();
  }

  function handleSeekStart() {
    if (!hls) return;
    telemetry.pausedAtCap = false;
    hls.stopLoad();
    abortAllInFlight();

    if (seekDebounceTimer) clearTimeout(seekDebounceTimer);
    seekDebounceTimer = setTimeout(() => {
      seekDebounceTimer = null;
      if (!hls) return;
      const targetTime = video.currentTime || 0;

      // Fast-start seek: load first 2s segment at lowest tier in Auto mode for instant playback
      if (telemetry.qualityMode === 'auto' && !telemetry.dataSaver) {
        telemetry.fastStartPending = true;
        hls.nextLoadLevel = getLowestLevelIndex();
      }
      hls.startLoad(targetTime);
      renderTelemetry();
    }, SEEK_DEBOUNCE_MS);
  }

  function loadStream(manifestUrl) {
    const cleanUrl = (manifestUrl || '').trim();
    if (!cleanUrl) return;

    if (seekDebounceTimer) {
      clearTimeout(seekDebounceTimer);
      seekDebounceTimer = null;
    }
    abortAllInFlight();

    if (hls) {
      hls.destroy();
      hls = null;
    }

    telemetry.pausedAtCap = false;
    telemetry.fastStartPending = false;

    if (typeof Hls !== 'undefined' && Hls.isSupported()) {
      hls = new Hls({
        loader: TrackedFetchLoader,
        maxBufferLength: 10,
        maxMaxBufferLength: 12,
        backBufferLength: 10,
        maxBufferSize: 30 * 1000 * 1000,
        startFragPrefetch: false,
        capLevelToPlayerSize: true,
        abrEwmaDefaultEstimate: 500000,
        enableWorker: true,
        autoStartLoad: false,
      });

      hls.on(Hls.Events.MANIFEST_PARSED, () => {
        if (telemetry.dataSaver) {
          const lowIdx = getLowestLevelIndex();
          hls.autoLevelCapping = lowIdx;
          hls.startLevel = lowIdx;
        } else if (telemetry.qualityMode !== 'auto') {
          const idx = findLevelIndexByHeight(Number(telemetry.qualityMode));
          if (idx >= 0) hls.startLevel = idx;
        }
        hls.startLoad(0);
        video.play().catch(() => {});
        renderQualityUi();
        renderTelemetry();
      });

      hls.on(Hls.Events.LEVEL_SWITCHED, () => {
        renderTelemetry();
      });

      hls.on(Hls.Events.FRAG_LOADED, () => {
        if (telemetry.fastStartPending && telemetry.qualityMode === 'auto' && !telemetry.dataSaver) {
          telemetry.fastStartPending = false;
          hls.nextLoadLevel = -1; // Hand control back to ABR after first 2s seek chunk
        }
        enforceStrictBufferCap();
      });

      hls.on(Hls.Events.ERROR, (_, data) => {
        if (data && data.fatal) {
          if (data.type === Hls.ErrorTypes.NETWORK_ERROR) {
            hls.startLoad();
          } else if (data.type === Hls.ErrorTypes.MEDIA_ERROR) {
            hls.recoverMediaError();
          }
        }
      });

      hls.loadSource(cleanUrl);
      hls.attachMedia(video);
    } else if (video.canPlayType('application/vnd.apple.mpegurl')) {
      video.src = cleanUrl;
      video.play().catch(() => {});
    }

    renderQualityUi();
    renderTelemetry();
  }

  async function loadCatalog() {
    try {
      const res = await fetch('/api/videos');
      if (!res.ok) return;
      const data = await res.json();
      const videos = Array.isArray(data.videos) ? data.videos : [];
      emptyHint.hidden = videos.length > 0;

      for (const item of videos) {
        const opt = document.createElement('option');
        opt.value = item.manifestUrl;
        opt.textContent = item.title;
        videoSelect.appendChild(opt);
      }

      if (videos.length > 0) {
        videoSelect.value = videos[0].manifestUrl;
        manifestInput.value = videos[0].manifestUrl;
        loadStream(videos[0].manifestUrl);
      }
    } catch {
      emptyHint.hidden = false;
    }
  }

  qualityButtons.addEventListener('click', (e) => {
    const btn = e.target.closest('.pill');
    if (!btn) return;
    telemetry.qualityMode = btn.dataset.quality || 'auto';
    telemetry.dataSaver = false;
    applyEffectiveQuality();
  });

  dataSaverBtn.addEventListener('click', () => {
    telemetry.dataSaver = !telemetry.dataSaver;
    applyEffectiveQuality();
  });

  resetStatsBtn.addEventListener('click', () => {
    telemetry.totalBytesLoaded = 0;
    telemetry.abortedRequests = 0;
    renderTelemetry();
  });

  videoSelect.addEventListener('change', () => {
    if (!videoSelect.value) return;
    manifestInput.value = videoSelect.value;
    loadStream(videoSelect.value);
  });

  loadBtn.addEventListener('click', () => {
    loadStream(manifestInput.value);
  });

  video.addEventListener('seeking', handleSeekStart);
  video.addEventListener('timeupdate', enforceStrictBufferCap);
  video.addEventListener('progress', enforceStrictBufferCap);

  telemetryTimer = setInterval(() => {
    enforceStrictBufferCap();
  }, 500);

  window.addEventListener('beforeunload', () => {
    clearInterval(telemetryTimer);
    abortAllInFlight();
    if (hls) hls.destroy();
  });

  renderQualityUi();
  renderTelemetry();
  loadCatalog();
})();
