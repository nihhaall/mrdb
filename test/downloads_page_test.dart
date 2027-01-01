import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mrdb/home/navs/downloads_page.dart';
import 'package:mrdb/services/movie_download_service.dart';
import 'package:mrdb/services/partial_download_proxy_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DirectHttpOverrides extends HttpOverrides {}

void main() {
  test('MovieDownloadItem parses contiguousBytes and validates canWatchPartial', () {
    final tempDir = Directory.systemTemp.createTempSync('mrdb_dl_item_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final partFile = File('${tempDir.path}/sample.part');
    partFile.writeAsBytesSync(List<int>.filled(600 * 1024, 0x41));

    final item = MovieDownloadItem.fromJson({
      'id': 'dl_1',
      'title': 'Sample Movie',
      'fileName': 'Sample.mkv',
      'url': 'https://example.com/Sample.mkv',
      'status': 'downloading',
      'receivedBytes': 1200 * 1024,
      'contiguousBytes': 600 * 1024,
      'totalBytes': 4 * 1024 * 1024,
      'partPath': partFile.path,
    });

    expect(item.contiguousBytes, 600 * 1024);
    expect(item.watchableBytes, 600 * 1024);
    expect(item.canWatchPartial, isTrue);

    final smallItem = MovieDownloadItem.fromJson({
      'id': 'dl_2',
      'title': 'Too Small',
      'fileName': 'Small.mkv',
      'url': 'https://example.com/Small.mkv',
      'status': 'downloading',
      'receivedBytes': 100 * 1024,
      'contiguousBytes': 100 * 1024,
      'totalBytes': 4 * 1024 * 1024,
      'partPath': partFile.path,
    });
    expect(smallItem.canWatchPartial, isFalse);
  });

  test('PartialDownloadProxyService serves only contiguousBytes and blocks tail reads', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final tempDir = Directory.systemTemp.createTempSync('mrdb_partial_proxy_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final partFile = File('${tempDir.path}/movie.mkv.part');
      // Simulate a 2048-byte preallocated file where first 100 bytes are downloaded
      // (bytes 0..99) and bytes 100..2047 are zero-filled tail.
      final bytes = List<int>.generate(2048, (i) => i < 100 ? (i % 251) : 0);
      partFile.writeAsBytesSync(bytes);

      final proxy = PartialDownloadProxyService(
        resolver: (id) {
          if (id != 'dl_partial') return null;
          return PartialDownloadTarget(
            filePath: partFile.path,
            availableBytes: 100,
            fileName: 'movie.mkv',
          );
        },
      );
      addTearDown(proxy.dispose);

      final item = MovieDownloadItem(
        id: 'dl_partial',
        title: 'Partial Movie',
        fileName: 'movie.mkv',
        url: 'https://example.com/movie.mkv',
        status: MovieDownloadStatus.downloading,
        receivedBytes: 100,
        contiguousBytes: 100,
        totalBytes: 2048,
        partPath: partFile.path,
      );

      final url = await proxy.registerDownloadUrl(item);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      // HEAD check reports only 100 contiguous bytes, not pre-allocated 2048
      final headReq = await client.headUrl(Uri.parse(url));
      final headRes = await headReq.close();
      await headRes.drain<void>();
      expect(headRes.statusCode, 200);
      expect(headRes.headers.value(HttpHeaders.contentLengthHeader), '100');
      expect(headRes.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');

      // Range read within contiguous prefix succeeds with exact bytes
      final rangeReq = await client.getUrl(Uri.parse(url));
      rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=10-29');
      final rangeRes = await rangeReq.close();
      final bodyBytes = await rangeRes.fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      expect(rangeRes.statusCode, 206);
      expect(
        rangeRes.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 10-29/100',
      );
      expect(bodyBytes, List<int>.generate(20, (i) => (10 + i) % 251));

      // Range read starting past contiguous frontier returns 416
      final tailReq = await client.getUrl(Uri.parse(url));
      tailReq.headers.set(HttpHeaders.rangeHeader, 'bytes=150-200');
      final tailRes = await tailReq.close();
      await tailRes.drain<void>();
      expect(tailRes.statusCode, 416);
    }, _DirectHttpOverrides());
  });

  testWidgets('DownloadsPage shows Watch Downloaded for active partial downloads without overflow', (tester) async {
    tester.view.physicalSize = const Size(320, 620);
    tester.view.devicePixelRatio = 1.0;

    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('mrdb_dl_ui_');
    final partFile = File('${tempDir.path}/partial_movie.mkv.part');
    partFile.writeAsBytesSync(List<int>.filled(700 * 1024, 1));

    addTearDown(() {
      MovieDownloadService.instance.replaceItemsForTest(const []);
      tester.view.reset();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    MovieDownloadService.instance.replaceItemsForTest([
      MovieDownloadItem(
        id: 'active_1',
        title: 'Inception (2010)',
        fileName: 'Inception.mkv',
        url: 'https://example.com/Inception.mkv',
        quality: '1080p MKV',
        status: MovieDownloadStatus.downloading,
        receivedBytes: 1024 * 1024,
        contiguousBytes: 700 * 1024,
        totalBytes: 10 * 1024 * 1024,
        speedBytesPerSec: 2 * 1024 * 1024,
        activeConnections: 3,
        partPath: partFile.path,
      ),
    ]);

    await tester.pumpWidget(
      const MaterialApp(
        home: DownloadsPage(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(find.text('Watch Downloaded'), findsOneWidget);
    expect(find.textContaining('Ready from start:'), findsOneWidget);
    expect(find.text('Watch Early'), findsOneWidget);
  });
}
