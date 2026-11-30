'use strict';

const http = require('http');
const fs = require('fs');
const path = require('path');
const { getMimeType, getCacheControl } = require('./mime');

const DEFAULT_ROOT = path.resolve(__dirname, '..');

function applyCorsHeaders(res) {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Range, Content-Type');
  res.setHeader(
    'Access-Control-Expose-Headers',
    'Content-Length, Content-Range, Accept-Ranges'
  );
}

function parseByteRange(rangeHeader, fileSize) {
  if (!rangeHeader || !rangeHeader.startsWith('bytes=')) return null;
  const spec = rangeHeader.slice('bytes='.length).split(',')[0].trim();
  const dash = spec.indexOf('-');
  if (dash === -1) return { invalid: true };

  const startPart = spec.slice(0, dash).trim();
  const endPart = spec.slice(dash + 1).trim();

  if (startPart === '') {
    // Suffix byte range: bytes=-N
    const suffix = Number(endPart);
    if (!Number.isInteger(suffix) || suffix <= 0) return { invalid: true };
    const start = Math.max(0, fileSize - suffix);
    return { start, end: fileSize - 1 };
  }

  const start = Number(startPart);
  const end = endPart === '' ? fileSize - 1 : Number(endPart);
  if (
    !Number.isInteger(start) ||
    !Number.isInteger(end) ||
    start < 0 ||
    end < start ||
    start >= fileSize
  ) {
    return { invalid: true };
  }
  return { start, end: Math.min(end, fileSize - 1) };
}

function safeResolve(baseDir, relPath) {
  const cleanRel = decodeURIComponent(relPath).replace(/^\/+/, '');
  const resolved = path.resolve(baseDir, cleanRel);
  const prefix = baseDir.endsWith(path.sep) ? baseDir : `${baseDir}${path.sep}`;
  if (resolved !== baseDir && !resolved.startsWith(prefix)) {
    return null;
  }
  return resolved;
}

function listHlsVideos(hlsDir) {
  if (!fs.existsSync(hlsDir)) return [];
  const entries = fs.readdirSync(hlsDir, { withFileTypes: true });
  const videos = [];
  for (const entry of entries) {
    if (!entry.isDirectory()) continue;
    const masterPath = path.join(hlsDir, entry.name, 'master.m3u8');
    if (fs.existsSync(masterPath)) {
      videos.push({
        id: entry.name,
        title: entry.name.replace(/[-_]+/g, ' '),
        manifestUrl: `/hls/${encodeURIComponent(entry.name)}/master.m3u8`,
      });
    }
  }
  return videos.sort((a, b) => a.id.localeCompare(b.id));
}

function streamFileWithRange(req, res, filePath) {
  let stat;
  try {
    stat = fs.statSync(filePath);
    if (!stat.isFile()) {
      res.writeHead(404);
      res.end('Not found');
      return;
    }
  } catch {
    res.writeHead(404);
    res.end('Not found');
    return;
  }

  const fileSize = stat.size;
  const mime = getMimeType(filePath);
  const cacheControl = getCacheControl(filePath);
  const isHead = req.method === 'HEAD';

  res.setHeader('Content-Type', mime);
  res.setHeader('Cache-Control', cacheControl);
  res.setHeader('Accept-Ranges', 'bytes');

  const rangeHeader = req.headers.range;
  if (rangeHeader) {
    if (fileSize === 0) {
      res.writeHead(416, { 'Content-Range': 'bytes */0' });
      res.end();
      return;
    }
    const parsed = parseByteRange(rangeHeader, fileSize);
    if (!parsed || parsed.invalid) {
      res.writeHead(416, { 'Content-Range': `bytes */${fileSize}` });
      res.end();
      return;
    }

    const chunkLen = parsed.end - parsed.start + 1;
    res.writeHead(206, {
      'Content-Range': `bytes ${parsed.start}-${parsed.end}/${fileSize}`,
      'Content-Length': chunkLen,
    });
    if (isHead) {
      res.end();
      return;
    }
    const stream = fs.createReadStream(filePath, {
      start: parsed.start,
      end: parsed.end,
    });
    const cleanup = () => stream.destroy();
    req.on('close', cleanup);
    res.on('close', cleanup);
    stream.pipe(res);
    return;
  }

  res.writeHead(200, { 'Content-Length': fileSize });
  if (isHead) {
    res.end();
    return;
  }
  const stream = fs.createReadStream(filePath);
  const cleanup = () => stream.destroy();
  req.on('close', cleanup);
  res.on('close', cleanup);
  stream.pipe(res);
}

function createStreamingServer({ rootDir = DEFAULT_ROOT } = {}) {
  const publicDir = path.join(rootDir, 'public');
  const hlsDir = path.join(rootDir, 'media', 'hls');

  return http.createServer((req, res) => {
    applyCorsHeaders(res);

    if (req.method === 'OPTIONS') {
      res.writeHead(204);
      res.end();
      return;
    }
    if (req.method !== 'GET' && req.method !== 'HEAD') {
      res.writeHead(405, { Allow: 'GET, HEAD, OPTIONS' });
      res.end('Method Not Allowed');
      return;
    }

    const rawPath = (req.url || '/').split('?')[0];
    try {
      if (decodeURIComponent(rawPath).includes('..')) {
        res.writeHead(403);
        res.end('Forbidden');
        return;
      }
    } catch {
      res.writeHead(400);
      res.end('Bad Request');
      return;
    }

    const reqUrl = new URL(req.url || '/', 'http://localhost');
    const pathname = reqUrl.pathname;

    if (pathname === '/api/videos') {
      const payload = JSON.stringify({ videos: listHlsVideos(hlsDir) });
      res.writeHead(200, {
        'Content-Type': 'application/json; charset=utf-8',
        'Cache-Control': 'no-cache',
        'Content-Length': Buffer.byteLength(payload),
      });
      if (req.method === 'HEAD') res.end();
      else res.end(payload);
      return;
    }

    if (pathname.startsWith('/hls/')) {
      const rel = pathname.slice('/hls/'.length);
      const target = safeResolve(hlsDir, rel);
      if (!target) {
        res.writeHead(403);
        res.end('Forbidden');
        return;
      }
      streamFileWithRange(req, res, target);
      return;
    }

    const publicRel = pathname === '/' ? 'index.html' : pathname.slice(1);
    const target = safeResolve(publicDir, publicRel);
    if (!target) {
      res.writeHead(403);
      res.end('Forbidden');
      return;
    }
    streamFileWithRange(req, res, target);
  });
}

if (require.main === module) {
  const port = Number(process.env.PORT || 3080);
  const host = process.env.HOST || '0.0.0.0';
  const server = createStreamingServer();
  server.listen(port, host, () => {
    console.log(`HLS streaming server running at http://localhost:${port}`);
    console.log(`Serving HLS assets from ${path.join(DEFAULT_ROOT, 'media', 'hls')}`);
  });
}

module.exports = {
  createStreamingServer,
  parseByteRange,
  listHlsVideos,
};
