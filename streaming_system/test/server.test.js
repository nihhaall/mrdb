'use strict';

const assert = require('assert');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { createStreamingServer } = require('../server/server');

function request(port, reqPath, { method = 'GET', headers = {} } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        hostname: '127.0.0.1',
        port,
        path: reqPath,
        method,
        headers,
      },
      (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => {
          resolve({
            status: res.statusCode,
            headers: res.headers,
            body: Buffer.concat(chunks),
          });
        });
      }
    );
    req.on('error', reject);
    req.end();
  });
}

async function runTests() {
  const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'hls-srv-test-'));
  const publicDir = path.join(tmpRoot, 'public');
  const hlsVideoDir = path.join(tmpRoot, 'media', 'hls', 'demo', '360p');
  fs.mkdirSync(publicDir, { recursive: true });
  fs.mkdirSync(hlsVideoDir, { recursive: true });

  fs.writeFileSync(path.join(publicDir, 'index.html'), '<html>ok</html>');
  fs.writeFileSync(
    path.join(tmpRoot, 'media', 'hls', 'demo', 'master.m3u8'),
    '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=564000,RESOLUTION=640x360\n360p/index.m3u8\n'
  );
  fs.writeFileSync(
    path.join(hlsVideoDir, 'index.m3u8'),
    '#EXTM3U\n#EXTINF:2.0,\nseg_00000.ts\n#EXT-X-ENDLIST\n'
  );
  const segPayload = Buffer.from('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ');
  fs.writeFileSync(path.join(hlsVideoDir, 'seg_00000.ts'), segPayload);

  const server = createStreamingServer({ rootDir: tmpRoot });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  try {
    // 1. /api/videos discovers master.m3u8 cleanly
    const apiRes = await request(port, '/api/videos');
    assert.strictEqual(apiRes.status, 200);
    const catalog = JSON.parse(apiRes.body.toString('utf8'));
    assert.strictEqual(catalog.videos.length, 1);
    assert.strictEqual(catalog.videos[0].manifestUrl, '/hls/demo/master.m3u8');

    // 2. .m3u8 served with application/vnd.apple.mpegurl + Cache-Control: no-cache + CORS
    const m3u8Res = await request(port, '/hls/demo/master.m3u8');
    assert.strictEqual(m3u8Res.status, 200);
    assert.strictEqual(
      m3u8Res.headers['content-type'],
      'application/vnd.apple.mpegurl'
    );
    assert.strictEqual(m3u8Res.headers['cache-control'], 'no-cache');
    assert.strictEqual(m3u8Res.headers['access-control-allow-origin'], '*');

    // 3. .ts segment served with video/mp2t + immutable long-lived Cache-Control
    const segRes = await request(port, '/hls/demo/360p/seg_00000.ts');
    assert.strictEqual(segRes.status, 200);
    assert.strictEqual(segRes.headers['content-type'], 'video/mp2t');
    assert.strictEqual(
      segRes.headers['cache-control'],
      'public, max-age=31536000, immutable'
    );
    assert.strictEqual(segRes.headers['accept-ranges'], 'bytes');
    assert.deepStrictEqual(segRes.body, segPayload);

    // 4. HTTP Byte-Range 206 partial content works cleanly
    const rangeRes = await request(port, '/hls/demo/360p/seg_00000.ts', {
      headers: { Range: 'bytes=10-19' },
    });
    assert.strictEqual(rangeRes.status, 206);
    assert.strictEqual(
      rangeRes.headers['content-range'],
      `bytes 10-19/${segPayload.length}`
    );
    assert.strictEqual(rangeRes.body.toString('utf8'), 'ABCDEFGHIJ');

    // 5. Invalid range returns 416
    const badRangeRes = await request(port, '/hls/demo/360p/seg_00000.ts', {
      headers: { Range: 'bytes=999-1200' },
    });
    assert.strictEqual(badRangeRes.status, 416);

    // 6. CORS preflight OPTIONS returns 204
    const optRes = await request(port, '/hls/demo/master.m3u8', {
      method: 'OPTIONS',
    });
    assert.strictEqual(optRes.status, 204);

    // 7. Encoded path traversal is blocked with 403
    const travRes = await request(port, '/hls/%2e%2e/%2e%2e/package.json');
    assert.strictEqual(travRes.status, 403);

    console.log('All 7 streaming_system server tests passed!');
  } finally {
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(tmpRoot, { recursive: true, force: true });
  }
}

runTests().catch((err) => {
  console.error(err);
  process.exit(1);
});
