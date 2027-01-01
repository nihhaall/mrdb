import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:mrdb/services/movie_download_service.dart';

class PartialDownloadTarget {
  final String filePath;
  final int availableBytes;
  final String fileName;

  const PartialDownloadTarget({
    required this.filePath,
    required this.availableBytes,
    required this.fileName,
  });
}

typedef PartialDownloadResolver = PartialDownloadTarget? Function(String id);

/// Loopback HTTP/1.1 byte-range server that safely streams only the
/// contiguous downloaded prefix (`0 .. contiguousBytes - 1`) of a `.part` file
/// while background downloading continues, preventing mpv from reading
/// zero-filled pre-allocated bytes past the downloaded frontier.
class PartialDownloadProxyService {
  PartialDownloadProxyService({PartialDownloadResolver? resolver})
      : _resolver = resolver ?? _defaultResolver;

  static final PartialDownloadProxyService instance =
      PartialDownloadProxyService();

  static const int _ioChunkSize = 256 * 1024;

  final PartialDownloadResolver _resolver;
  final Map<String, PartialDownloadTarget> _fallbackTargets = {};

  HttpServer? _server;
  int _port = 0;

  static PartialDownloadTarget? _defaultResolver(String id) {
    final item = MovieDownloadService.instance.findById(id);
    if (item == null) return null;
    if (item.isCompleted) {
      final fp = item.filePath.trim();
      if (fp.isEmpty) return null;
      final file = File(fp);
      if (!file.existsSync()) return null;
      final len = file.lengthSync();
      if (len <= 0) return null;
      return PartialDownloadTarget(
        filePath: fp,
        availableBytes: len,
        fileName: item.fileName,
      );
    }

    final pp = item.partPath.trim();
    if (pp.isEmpty) return null;
    final file = File(pp);
    if (!file.existsSync()) return null;
    final diskLen = file.lengthSync();
    final safeBytes = math.min(item.watchableBytes, diskLen);
    if (safeBytes <= 0) return null;
    return PartialDownloadTarget(
      filePath: pp,
      availableBytes: safeBytes,
      fileName: item.fileName,
    );
  }

  Future<void> _ensureStarted() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _port = _server!.port;
    unawaited(_serveRequests());
  }

  Future<String> registerDownloadUrl(MovieDownloadItem item) async {
    await _ensureStarted();
    final fp = item.isCompleted ? item.filePath.trim() : item.partPath.trim();
    if (fp.isNotEmpty) {
      _fallbackTargets[item.id] = PartialDownloadTarget(
        filePath: fp,
        availableBytes: item.watchableBytes,
        fileName: item.fileName,
      );
    }
    final cleanName = (item.fileName.trim().isNotEmpty
            ? item.fileName.trim()
            : '${item.id}.mkv')
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return 'http://127.0.0.1:$_port/partial/${Uri.encodeComponent(item.id)}/$cleanName';
  }

  Future<void> _serveRequests() async {
    final server = _server;
    if (server == null) return;
    await for (final req in server) {
      unawaited(_handleRequest(req));
    }
  }

  PartialDownloadTarget? _resolveTarget(String id) {
    final live = _resolver(id);
    if (live != null && live.availableBytes > 0) {
      _fallbackTargets[id] = live;
      return live;
    }
    return _fallbackTargets[id];
  }

  static String _mimeTypeForFile(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.mp4') || lower.endsWith('.m4v')) return 'video/mp4';
    if (lower.endsWith('.webm')) return 'video/webm';
    if (lower.endsWith('.mov')) return 'video/quicktime';
    if (lower.endsWith('.avi')) return 'video/x-msvideo';
    return 'video/x-matroska';
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      final segs = req.uri.pathSegments;
      if (segs.length < 2 || segs.first != 'partial') {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      final id = Uri.decodeComponent(segs[1]);
      final target = _resolveTarget(id);
      if (target == null || target.availableBytes <= 0) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      final file = File(target.filePath);
      if (!file.existsSync()) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      final diskSize = file.lengthSync();
      final totalAvailable = math.min(target.availableBytes, diskSize);
      if (totalAvailable <= 0) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
      int start = 0;
      int end = totalAvailable - 1;
      bool isPartial = false;

      if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
        isPartial = true;
        final spec = rangeHeader.substring(6).split(',').first.trim();
        final dash = spec.indexOf('-');
        if (dash >= 0) {
          final startStr = spec.substring(0, dash).trim();
          final endStr = spec.substring(dash + 1).trim();
          if (startStr.isEmpty && endStr.isNotEmpty) {
            final suffixLen = int.tryParse(endStr) ?? 0;
            start = math.max(0, totalAvailable - suffixLen);
            end = totalAvailable - 1;
          } else {
            start = int.tryParse(startStr) ?? 0;
            if (endStr.isNotEmpty) {
              end = math.min(
                totalAvailable - 1,
                int.tryParse(endStr) ?? (totalAvailable - 1),
              );
            }
          }
        }
      }

      if (start < 0 || start >= totalAvailable || end < start) {
        req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$totalAvailable',
        );
        await req.response.close();
        return;
      }

      final length = end - start + 1;
      req.response.statusCode =
          isPartial ? HttpStatus.partialContent : HttpStatus.ok;
      req.response.headers.set(
        HttpHeaders.contentTypeHeader,
        _mimeTypeForFile(target.fileName),
      );
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      req.response.headers.set(HttpHeaders.contentLengthHeader, length);
      req.response.headers.set(
        HttpHeaders.cacheControlHeader,
        'no-store, no-cache, must-revalidate',
      );
      if (isPartial) {
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$totalAvailable',
        );
      }

      if (req.method.toUpperCase() == 'HEAD') {
        await req.response.close();
        return;
      }

      RandomAccessFile? raf;
      try {
        raf = await file.open(mode: FileMode.read);
        await raf.setPosition(start);
        var remaining = length;
        final buffer = List<int>.filled(_ioChunkSize, 0);
        while (remaining > 0) {
          final want = math.min(_ioChunkSize, remaining);
          final read = await raf.readInto(buffer, 0, want);
          if (read <= 0) break;
          req.response.add(buffer.sublist(0, read));
          await req.response.flush();
          remaining -= read;
        }
      } catch (_) {
        // Client disconnected mid-stream during seek.
      } finally {
        await raf?.close();
        try {
          await req.response.close();
        } catch (_) {}
      }
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> dispose() async {
    final s = _server;
    _server = null;
    _port = 0;
    await s?.close(force: true);
  }
}
