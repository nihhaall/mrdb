# Low-Data Fast-Seek Adaptive HLS Streaming System

Production-ready adaptive HLS streaming stack designed to minimize mobile data usage, eliminate full-file pre-buffering, and provide sub-second seeking with instant request cancellation.

## Folder Structure

```text
streaming_system/
├── package.json            # Minimal Node.js manifest (zero external npm dependencies)
├── README.md               # Setup guide & verification checklist
├── scripts/
│   ├── transcode.js        # FFmpeg HLS transcoder (360p/480p/720p, 2s keyframe segments)
│   └── transcode.sh        # Portable bash wrapper
├── server/
│   ├── server.js           # Node.js HLS/UI HTTP server (CORS, Byte-Range, immutable segment caching)
│   └── mime.js             # MIME & Cache-Control resolver
├── public/
│   ├── index.html          # Adaptive player page & telemetry bar
│   ├── styles.css          # Dark responsive UI styling
│   └── player.js           # hls.js controller + AbortController Fetch loader + 10s buffer cap
├── media/
│   ├── input/              # Raw uploaded source videos
│   └── hls/                # Transcoded HLS output folders (<videoId>/master.m3u8)
└── test/
    └── server.test.js      # Automated HTTP server, caching, Range, and CORS tests
```

## Prerequisites

- **Node.js >= 18** (no `npm install` needed — zero external Node dependencies)
- **FFmpeg & FFprobe** on `PATH`:
  - Windows: `winget install Gyan.FFmpeg`
  - macOS: `brew install ffmpeg`
  - Linux (Debian/Ubuntu): `sudo apt-get install -y ffmpeg`

## Setup & Usage Commands

1. **Transcode an uploaded video into 2-second HLS tiers (`360p`, `480p`, `720p`):**
   ```bash
   cd streaming_system
   node scripts/transcode.js media/input/movie.mp4 demo
   ```
   Optional high-efficiency codecs (`hevc` / `av1`) with H.264 fallback:
   ```bash
   node scripts/transcode.js media/input/movie.mp4 demo --codec=hevc --dual-fallback
   ```

2. **Start the streaming server:**
   ```bash
   node server/server.js
   ```
   Open **http://localhost:3080** in your browser.

3. **Run automated server tests:**
   ```bash
   node test/server.test.js
   ```

## Verification Checklist (Chrome DevTools)

1. **Strict 10-Second Buffer Cap**
   - Open DevTools -> **Network** (filter `.ts` or `.m4s`) and start playback.
   - Confirm requests pause automatically once the **Buffered Ahead** counter reaches `10.0s` (`Paused @ 10s Cap`), and zero additional segment requests occur while paused.
2. **Rapid Seeking & Instant Cancellation**
   - Jump to `05:00`, then immediately jump to `25:00` before `05:00` finishes.
   - Confirm in-flight `.ts`/`.m4s` requests for `05:00` show `(canceled)` in DevTools, **Cancelled / Aborted** increments, and only the `25:00` segment + 10s window loads (starting with a fast `360p` chunk in `Auto` mode).
3. **Instant Quality Switching & Data Saver**
   - Switch from `720p` to `360p` or toggle **Data Saver: ON**.
   - Confirm `Active Quality` updates immediately and the very next `.ts`/`.m4s` request in DevTools downloads from `/360p/` at noticeably smaller byte size without stalling playback.
4. **Immutable Segment Caching**
   - Rewind to an already-watched 10s range and confirm DevTools serves cached `.ts`/`.m4s` segments from browser cache (`200 OK (from disk cache)`) due to `Cache-Control: public, max-age=31536000, immutable`.
