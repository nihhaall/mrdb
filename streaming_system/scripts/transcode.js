#!/usr/bin/env node
'use strict';

/**
 * Automated FFmpeg HLS Transcoding Pipeline
 *
 * Converts an uploaded MP4/MKV/MOV video into 2-second keyframe-aligned HLS
 * variant streams (360p ~500k, 480p ~1000k, 720p ~2000k) plus master.m3u8.
 *
 * Usage:
 *   node scripts/transcode.js <input-file> [video-id] [--codec=h264|hevc|av1] [--dual-fallback]
 */

const fs = require('fs');
const path = require('path');
const { spawn, execFileSync } = require('child_process');

const ROOT_DIR = path.resolve(__dirname, '..');
const HLS_ROOT = path.join(ROOT_DIR, 'media', 'hls');

const TIERS = [
  {
    name: '360p',
    height: 360,
    videoKbps: 500,
    maxrateKbps: 535,
    bufsizeKbps: 750,
    audioKbps: 64,
    crf: { h264: 28, hevc: 30, av1: 36 },
  },
  {
    name: '480p',
    height: 480,
    videoKbps: 1000,
    maxrateKbps: 1070,
    bufsizeKbps: 1500,
    audioKbps: 96,
    crf: { h264: 25, hevc: 27, av1: 33 },
  },
  {
    name: '720p',
    height: 720,
    videoKbps: 2000,
    maxrateKbps: 2140,
    bufsizeKbps: 3000,
    audioKbps: 128,
    crf: { h264: 23, hevc: 25, av1: 30 },
  },
];

const CODEC_CONFIGS = {
  h264: {
    encoder: 'libx264',
    extraVideoArgs: ['-preset', 'veryfast', '-profile:v', 'main', '-pix_fmt', 'yuv420p'],
    segmentType: 'mpegts',
    ext: 'ts',
    hlsCodecString: 'avc1.4d401f',
    audioCodecString: 'mp4a.40.2',
  },
  hevc: {
    encoder: 'libx265',
    extraVideoArgs: ['-preset', 'medium', '-tag:v', 'hvc1', '-pix_fmt', 'yuv420p'],
    segmentType: 'fmp4',
    ext: 'm4s',
    hlsCodecString: 'hvc1.1.6.L93.B0',
    audioCodecString: 'mp4a.40.2',
  },
  av1: {
    encoder: 'libsvtav1',
    extraVideoArgs: ['-preset', '6', '-pix_fmt', 'yuv420p'],
    segmentType: 'fmp4',
    ext: 'm4s',
    hlsCodecString: 'av01.0.04M.08',
    audioCodecString: 'mp4a.40.2',
  },
};

function parseCliArgs(argv) {
  const positional = [];
  let codec = 'h264';
  let dualFallback = false;

  for (const arg of argv) {
    if (arg.startsWith('--codec=')) {
      codec = arg.slice('--codec='.length).trim().toLowerCase();
      if (codec === 'h265') codec = 'hevc';
    } else if (arg === '--dual-fallback') {
      dualFallback = true;
    } else if (!arg.startsWith('-')) {
      positional.push(arg);
    }
  }

  return { inputPath: positional[0], videoId: positional[1], codec, dualFallback };
}

function sanitizeVideoId(raw) {
  return raw
    .replace(/\.[^.]+$/, '')
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, '-')
    .replace(/^-+|-+$/g, '') || 'video';
}

function assertBinaryAvailable(bin) {
  try {
    execFileSync(bin, ['-version'], { stdio: 'ignore' });
  } catch {
    throw new Error(
      `Required binary "${bin}" was not found on PATH. Install FFmpeg before running transcode.`
    );
  }
}

function probeMediaInfo(inputPath) {
  const raw = execFileSync(
    'ffprobe',
    ['-v', 'error', '-show_streams', '-of', 'json', inputPath],
    { encoding: 'utf8' }
  );
  const parsed = JSON.parse(raw);
  const streams = Array.isArray(parsed.streams) ? parsed.streams : [];
  const video = streams.find((s) => s.codec_type === 'video');
  const audio = streams.find((s) => s.codec_type === 'audio');
  if (!video) {
    throw new Error('No video stream found in input file.');
  }
  const srcWidth = Number(video.width) || 1920;
  const srcHeight = Number(video.height) || 1080;
  return {
    srcWidth,
    srcHeight,
    hasAudio: Boolean(audio),
  };
}

function computeEvenWidth(srcWidth, srcHeight, targetHeight) {
  const scaled = Math.round((srcWidth / srcHeight) * targetHeight);
  return scaled % 2 === 0 ? scaled : scaled + 1;
}

function buildFfmpegArgs({ inputPath, tierDir, tier, codecName, hasAudio }) {
  const cfg = CODEC_CONFIGS[codecName];
  const isFmp4 = cfg.segmentType === 'fmp4';
  const segmentPattern = path.join(tierDir, `seg_%05d.${cfg.ext}`);
  const playlistPath = path.join(tierDir, 'index.m3u8');

  const args = [
    '-y',
    '-hide_banner',
    '-loglevel',
    'warning',
    '-i',
    inputPath,
    '-map',
    '0:v:0',
  ];

  if (hasAudio) {
    args.push('-map', '0:a:0?');
  }

  // Video encoding: 2-second strict GOP + CRF cap + VBV ceiling
  args.push(
    '-c:v',
    cfg.encoder,
    ...cfg.extraVideoArgs,
    '-vf',
    `scale=w=-2:h=${tier.height}:flags=lanczos`,
    '-crf',
    String(tier.crf[codecName]),
    '-b:v',
    `${tier.videoKbps}k`,
    '-maxrate',
    `${tier.maxrateKbps}k`,
    '-bufsize',
    `${tier.bufsizeKbps}k`,
    '-sc_threshold',
    '0',
    '-g',
    '48',
    '-keyint_min',
    '48',
    '-force_key_frames',
    'expr:gte(t,n_forced*2)'
  );

  // Audio encoding: compressed stereo AAC (64k / 96k / 128k)
  if (hasAudio) {
    args.push('-c:a', 'aac', '-b:a', `${tier.audioKbps}k`, '-ac', '2', '-ar', '48000');
  } else {
    args.push('-an');
  }

  // HLS segmentation: 2s independent keyframe-aligned segments
  args.push(
    '-f',
    'hls',
    '-hls_time',
    '2',
    '-hls_playlist_type',
    'vod',
    '-hls_flags',
    'independent_segments',
    '-hls_segment_type',
    cfg.segmentType,
    '-hls_segment_filename',
    segmentPattern
  );

  if (isFmp4) {
    args.push('-hls_fmp4_init_filename', 'init.mp4');
  }

  args.push(playlistPath);
  return args;
}

function runFfmpeg(args) {
  return new Promise((resolve, reject) => {
    const child = spawn('ffmpeg', args, { stdio: ['ignore', 'pipe', 'inherit'] });
    child.on('error', reject);
    child.on('close', (code) => {
      if (code === 0) resolve();
      else reject(new Error(`ffmpeg exited with code ${code}`));
    });
  });
}

function directoryByteSize(dirPath) {
  if (!fs.existsSync(dirPath)) return 0;
  let total = 0;
  for (const entry of fs.readdirSync(dirPath, { withFileTypes: true })) {
    const full = path.join(dirPath, entry.name);
    if (entry.isDirectory()) total += directoryByteSize(full);
    else total += fs.statSync(full).size;
  }
  return total;
}

function formatMb(bytes) {
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
}

function writeMasterPlaylist({ outDir, variants }) {
  const lines = ['#EXTM3U', '#EXT-X-VERSION:7', '#EXT-X-INDEPENDENT-SEGMENTS', ''];
  for (const v of variants) {
    const codecs = v.hasAudio
      ? `${v.hlsCodecString},${v.audioCodecString}`
      : v.hlsCodecString;
    const totalBps = (v.videoKbps + (v.hasAudio ? v.audioKbps : 0)) * 1000;
    const maxBps = (v.maxrateKbps + (v.hasAudio ? v.audioKbps : 0)) * 1000;
    lines.push(
      `#EXT-X-STREAM-INF:BANDWIDTH=${maxBps},AVERAGE-BANDWIDTH=${totalBps},RESOLUTION=${v.width}x${v.height},CODECS="${codecs}",NAME="${v.label}"`
    );
    lines.push(`${v.relPlaylist}`);
  }
  lines.push('');
  fs.writeFileSync(path.join(outDir, 'master.m3u8'), lines.join('\n'), 'utf8');
}

async function main() {
  const { inputPath, videoId, codec, dualFallback } = parseCliArgs(process.argv.slice(2));
  if (!inputPath) {
    console.error(
      'Usage: node scripts/transcode.js <input-video> [video-id] [--codec=h264|hevc|av1] [--dual-fallback]'
    );
    process.exit(1);
  }
  if (!CODEC_CONFIGS[codec]) {
    console.error(`Unsupported codec "${codec}". Use h264, hevc, or av1.`);
    process.exit(1);
  }

  const resolvedInput = path.resolve(inputPath);
  if (!fs.existsSync(resolvedInput)) {
    console.error(`Input file not found: ${resolvedInput}`);
    process.exit(1);
  }

  assertBinaryAvailable('ffmpeg');
  assertBinaryAvailable('ffprobe');

  const id = sanitizeVideoId(videoId || path.basename(resolvedInput));
  const outDir = path.join(HLS_ROOT, id);
  fs.mkdirSync(outDir, { recursive: true });

  const mediaInfo = probeMediaInfo(resolvedInput);
  const inputBytes = fs.statSync(resolvedInput).size;

  // Never upscale past source height except ensure at least 360p baseline exists
  const activeTiers = TIERS.filter(
    (t) => t.height <= mediaInfo.srcHeight || t.height === 360
  );

  const codecsToBuild =
    dualFallback && codec !== 'h264' ? [codec, 'h264'] : [codec];

  console.log(`\nTranscoding "${path.basename(resolvedInput)}" -> media/hls/${id}`);
  console.log(`Source: ${mediaInfo.srcWidth}x${mediaInfo.srcHeight}, Size: ${formatMb(inputBytes)}, Codec(s): ${codecsToBuild.join(' + ')}\n`);

  const variants = [];
  for (const codecName of codecsToBuild) {
    const cfg = CODEC_CONFIGS[codecName];
    for (const tier of activeTiers) {
      const subName =
        codecsToBuild.length > 1 ? `${tier.name}-${codecName}` : tier.name;
      const tierDir = path.join(outDir, subName);
      fs.mkdirSync(tierDir, { recursive: true });

      console.log(` -> Encoding ${subName} (${tier.videoKbps}k video, ${mediaInfo.hasAudio ? `${tier.audioKbps}k AAC` : 'no audio'})...`);
      const args = buildFfmpegArgs({
        inputPath: resolvedInput,
        tierDir,
        tier,
        codecName,
        hasAudio: mediaInfo.hasAudio,
      });
      await runFfmpeg(args);

      const tierBytes = directoryByteSize(tierDir);
      const pct = inputBytes > 0 ? ((1 - tierBytes / inputBytes) * 100).toFixed(1) : '0.0';
      console.log(`    Done: ${formatMb(tierBytes)} (${pct}% smaller than raw source)`);

      variants.push({
        label: codecsToBuild.length > 1 ? `${tier.name} (${codecName.toUpperCase()})` : tier.name,
        width: computeEvenWidth(mediaInfo.srcWidth, mediaInfo.srcHeight, tier.height),
        height: tier.height,
        videoKbps: tier.videoKbps,
        maxrateKbps: tier.maxrateKbps,
        audioKbps: tier.audioKbps,
        hasAudio: mediaInfo.hasAudio,
        hlsCodecString: cfg.hlsCodecString,
        audioCodecString: cfg.audioCodecString,
        relPlaylist: `${subName}/index.m3u8`,
      });
    }
  }

  writeMasterPlaylist({ outDir, variants });
  console.log(`\nGenerated HLS master playlist: media/hls/${id}/master.m3u8`);
}

main().catch((err) => {
  console.error('Transcode failed:', err.message);
  process.exit(1);
});
