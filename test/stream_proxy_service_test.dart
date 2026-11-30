import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mrdb/services/stream_proxy_service.dart';

void main() {
  group('StreamNetworkStats formatting', () {
    test('formats B, KB, MB, and GB accurately', () {
      expect(StreamNetworkStats.formatDataBytes(512), '512 B');
      expect(StreamNetworkStats.formatDataBytes(1536), '1.5 KB');
      expect(
        StreamNetworkStats.formatDataBytes(12 * 1024 * 1024),
        '12.00 MB',
      );
      expect(
        StreamNetworkStats.formatDataBytes(2 * 1024 * 1024 * 1024),
        '2.00 GB',
      );
    });
  });

  group('StreamProxyService.normalizeUpstreamUri', () {
    test('rewrites FileToLinkBot mkv path with hash query to hash+id path', () {
      final input = Uri.parse(
        'https://instant-dierdre-fsharebot.koyeb.app/1804655/Sumathi%20Valavu%20HEVC.mkv?hash=AgADax',
      );
      final normalized = StreamProxyService.normalizeUpstreamUri(input);
      expect(
        normalized.toString(),
        'https://instant-dierdre-fsharebot.koyeb.app/AgADax1804655',
      );
    });

    test('preserves port and extra query parameters', () {
      final input = Uri.parse(
        'http://127.0.0.1:8080/1804651/Movie.mkv?hash=AgAD8y&dl=1',
      );
      final normalized = StreamProxyService.normalizeUpstreamUri(input);
      expect(
        normalized.toString(),
        'http://127.0.0.1:8080/AgAD8y1804651?dl=1',
      );
    });

    test('leaves transcode and non-bot URLs untouched', () {
      final transcode = Uri.parse(
        'https://instant-dierdre-fsharebot.koyeb.app/transcode/1804651/remux?hash=AgAD8y&fmt=mp4',
      );
      final generic = Uri.parse('https://cdn.example.com/movies/sample.mkv');
      expect(
        StreamProxyService.normalizeUpstreamUri(transcode).toString(),
        transcode.toString(),
      );
      expect(
        StreamProxyService.normalizeUpstreamUri(generic).toString(),
        generic.toString(),
      );
    });
  });

  group('StreamProxyService disk chunk cache', () {
    test('serves backward seek from disk cache after RAM eviction', () async {
      const chunkSz = 1024;
      const totalChunks = 5;
      final payload = Uint8List.fromList(
        List<int>.generate(chunkSz * totalChunks, (i) => i % 251),
      );
      final requestedRanges = <String>[];

      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader) ?? '';
        requestedRanges.add(range);
        final match = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
        final start = match != null ? int.parse(match.group(1)!) : 0;
        final end = (match != null && match.group(2)!.isNotEmpty)
            ? int.parse(match.group(2)!)
            : payload.length - 1;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${payload.length}',
        );
        req.response.headers.contentLength = end - start + 1;
        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      });

      final proxy = StreamProxyService(
        chunkSize: chunkSz,
        maxCachedChunks: 2,
        maxDiskCachedChunks: 10,
        enableDiskCache: true,
      );

      try {
        final proxyUrl = await proxy.start(
          'http://127.0.0.1:${upstream.port}/AgADax1804655',
        );
        final client = HttpClient();

        Future<List<int>> fetchRange(int start, int end) async {
          final req = await client.getUrl(Uri.parse(proxyUrl));
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
          final resp = await req.close();
          final builder = BytesBuilder(copy: false);
          await for (final chunk in resp) {
            builder.add(chunk);
          }
          return builder.takeBytes();
        }

        // Stream all 5 chunks; RAM cache (max 2) will evict chunk 0.
        final firstPass = await fetchRange(0, payload.length - 1);
        expect(firstPass, payload);
        expect(requestedRanges.length, 1);
        expect(proxy.stats.value.downloadedBytes, payload.length);

        // Give async disk write a moment to flush, then seek back to chunk 0.
        await Future<void>.delayed(const Duration(milliseconds: 80));
        final rewindBytes = await fetchRange(0, chunkSz - 1);
        expect(rewindBytes, payload.sublist(0, chunkSz));
        // Served from disk cache without another upstream request.
        expect(requestedRanges.length, 1);
        expect(proxy.stats.value.downloadedBytes, payload.length);
        expect(proxy.stats.value.cacheServedBytes, chunkSz);

        client.close(force: true);
      } finally {
        await proxy.dispose();
        await upstream.close(force: true);
      }
    });

    test('fetches only bounded slices on demand without pre-downloading whole file', () async {
      const sliceSize = 2048;
      final payload = Uint8List.fromList(
        List<int>.generate(sliceSize * 4, (i) => i % 251),
      );
      final requestedRanges = <String>[];

      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader) ?? '';
        requestedRanges.add(range);
        final match = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
        final start = match != null ? int.parse(match.group(1)!) : 0;
        final end = (match != null && match.group(2)!.isNotEmpty)
            ? int.parse(match.group(2)!)
            : payload.length - 1;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${payload.length}',
        );
        req.response.headers.contentLength = end - start + 1;
        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      });

      final proxy = StreamProxyService(
        chunkSize: 1024,
        upstreamSliceBytes: sliceSize,
        maxCachedChunks: 4,
        enableDiskCache: false,
      );

      try {
        final proxyUrl = await proxy.start(
          'http://127.0.0.1:${upstream.port}/AgADax1804655',
        );
        final client = HttpClient();
        final req = await client.getUrl(Uri.parse(proxyUrl));
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
        final resp = await req.close();

        // Read only the first chunk then cancel/close client.
        final first = await resp.first;
        expect(first.isNotEmpty, true);
        // Only the first bounded slice was requested, never the whole 8KB file.
        expect(requestedRanges.first, 'bytes=0-${sliceSize - 1}');
        expect(requestedRanges.length, lessThan(4));

        client.close(force: true);
      } finally {
        await proxy.dispose();
        await upstream.close(force: true);
      }
    });

    test('cancelActiveFetches immediately aborts slow abandoned seek request on re-seek', () async {
      final payload = Uint8List.fromList(
        List<int>.generate(8192, (i) => i % 251),
      );
      final requestedRanges = <String>[];
      final oldSocketClosed = Completer<void>();
      var bytesSentFor2048 = 0;
      Timer? slowTimer;

      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader) ?? '';
        requestedRanges.add(range);
        final match = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
        final start = match != null ? int.parse(match.group(1)!) : 0;
        final end = (match != null && match.group(2)!.isNotEmpty)
            ? int.parse(match.group(2)!)
            : payload.length - 1;

        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${payload.length}',
        );
        req.response.headers.contentLength = end - start + 1;

        if (start == 2048) {
          // Simulate slow streaming upstream at abandoned seek position 2048.
          final socket = await req.response.detachSocket(writeHeaders: true);
          var offset = start;
          socket.add(payload.sublist(offset, offset + 64));
          offset += 64;
          bytesSentFor2048 += 64;
          unawaited(
            socket.done
                .then((_) {
                  if (!oldSocketClosed.isCompleted) oldSocketClosed.complete();
                })
                .catchError((_) {
                  if (!oldSocketClosed.isCompleted) oldSocketClosed.complete();
                }),
          );
          slowTimer = Timer.periodic(const Duration(milliseconds: 25), (t) async {
            if (oldSocketClosed.isCompleted || offset >= end + 1) {
              t.cancel();
              socket.destroy();
              if (!oldSocketClosed.isCompleted) oldSocketClosed.complete();
              return;
            }
            try {
              final nextEnd = (offset + 64) <= (end + 1)
                  ? offset + 64
                  : end + 1;
              socket.add(payload.sublist(offset, nextEnd));
              bytesSentFor2048 += nextEnd - offset;
              offset = nextEnd;
              await socket.flush();
            } catch (_) {
              t.cancel();
              socket.destroy();
              if (!oldSocketClosed.isCompleted) oldSocketClosed.complete();
            }
          });
          return;
        }

        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      });

      final proxy = StreamProxyService(
        chunkSize: 1024,
        upstreamSliceBytes: 2048,
        maxCachedChunks: 4,
        enableDiskCache: false,
      );

      try {
        final proxyUrl = await proxy.start(
          'http://127.0.0.1:${upstream.port}/AgADax1804655',
        );
        final client = HttpClient();

        // Start seek to 2048 (slow/stalled upstream)
        final req1 = await client
            .getUrl(Uri.parse(proxyUrl))
            .timeout(const Duration(seconds: 2));
        req1.headers.set(HttpHeaders.rangeHeader, 'bytes=2048-');
        final resp1 = await req1.close().timeout(const Duration(seconds: 2));
        final sub1 = resp1.listen((_) {}, onError: (_) {});

        await Future<void>.delayed(const Duration(milliseconds: 50));

        // Immediately cancel abandoned fetch and re-seek to 6144 before 2048 finishes
        proxy.cancelActiveFetches();
        final req2 = await client
            .getUrl(Uri.parse(proxyUrl))
            .timeout(const Duration(seconds: 2));
        req2.headers.set(HttpHeaders.rangeHeader, 'bytes=6144-8191');
        final resp2 = await req2.close().timeout(const Duration(seconds: 2));
        final builder = BytesBuilder(copy: false);
        await for (final c in resp2.timeout(const Duration(seconds: 2))) {
          builder.add(c);
        }

        expect(builder.takeBytes(), payload.sublist(6144, 8192));
        await oldSocketClosed.future.timeout(const Duration(seconds: 2));
        expect(bytesSentFor2048, lessThan(1024));
        expect(requestedRanges, contains('bytes=6144-8191'));

        await sub1.cancel().timeout(const Duration(seconds: 2));
        client.close(force: true);
      } finally {
        slowTimer?.cancel();
        await proxy.dispose().timeout(const Duration(seconds: 2));
        await upstream.close(force: true).timeout(const Duration(seconds: 2));
      }
    });

    test('bounded cue/header probe does not abort active seek playback stream', () async {
      final payload = Uint8List.fromList(
        List<int>.generate(8192, (i) => i % 251),
      );
      final requestedRanges = <String>[];

      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader) ?? '';
        requestedRanges.add(range);
        final match = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
        final start = match != null ? int.parse(match.group(1)!) : 0;
        final end = (match != null && match.group(2)!.isNotEmpty)
            ? int.parse(match.group(2)!)
            : payload.length - 1;

        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${payload.length}',
        );
        req.response.headers.contentLength = end - start + 1;

        if (start == 2048) {
          req.response.add(payload.sublist(start, start + 512));
          await req.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 80));
          req.response.add(payload.sublist(start + 512, end + 1));
          await req.response.close();
          return;
        }

        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      });

      final proxy = StreamProxyService(
        chunkSize: 1024,
        upstreamSliceBytes: 2048,
        maxCachedChunks: 4,
        enableDiskCache: false,
      );

      try {
        final proxyUrl = await proxy.start(
          'http://127.0.0.1:${upstream.port}/AgADax1804655',
        );
        final client = HttpClient();

        // Start active playback stream from 2048..4095
        final reqMain = await client
            .getUrl(Uri.parse(proxyUrl))
            .timeout(const Duration(seconds: 2));
        reqMain.headers.set(HttpHeaders.rangeHeader, 'bytes=2048-4095');
        final respMain = await reqMain.close().timeout(const Duration(seconds: 2));

        // While active stream is arriving, fire a bounded Cue probe (7168..7679)
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final reqProbe = await client
            .getUrl(Uri.parse(proxyUrl))
            .timeout(const Duration(seconds: 2));
        reqProbe.headers.set(HttpHeaders.rangeHeader, 'bytes=7168-7679');
        final respProbe = await reqProbe.close().timeout(const Duration(seconds: 2));

        final probeBuilder = BytesBuilder(copy: false);
        await for (final c in respProbe.timeout(const Duration(seconds: 2))) {
          probeBuilder.add(c);
        }
        final mainBuilder = BytesBuilder(copy: false);
        await for (final c in respMain.timeout(const Duration(seconds: 2))) {
          mainBuilder.add(c);
        }

        expect(probeBuilder.takeBytes(), payload.sublist(7168, 7680));
        expect(mainBuilder.takeBytes(), payload.sublist(2048, 4096));
        client.close(force: true);
      } finally {
        await proxy.dispose().timeout(const Duration(seconds: 2));
        await upstream.close(force: true).timeout(const Duration(seconds: 2));
      }
    });
  });
}
