'use strict';

const path = require('path');

const MIME_MAP = {
  '.m3u8': 'application/vnd.apple.mpegurl',
  '.ts': 'video/mp2t',
  '.m4s': 'video/iso.segment',
  '.mp4': 'video/mp4',
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
};

const IMMUTABLE_SEGMENT_EXTS = new Set(['.ts', '.m4s', '.mp4']);

function getMimeType(filePath) {
  const ext = path.extname(filePath).toLowerCase();
  return MIME_MAP[ext] || 'application/octet-stream';
}

function getCacheControl(filePath) {
  const ext = path.extname(filePath).toLowerCase();
  if (ext === '.m3u8') {
    return 'no-cache';
  }
  if (IMMUTABLE_SEGMENT_EXTS.has(ext)) {
    return 'public, max-age=31536000, immutable';
  }
  return 'no-cache';
}

module.exports = {
  getMimeType,
  getCacheControl,
};
