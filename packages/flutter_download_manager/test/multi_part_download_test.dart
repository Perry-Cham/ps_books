import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_download_manager/flutter_download_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('multi-part download assembles exact bytes without corruption',
      () async {
    const fileSize = 1024 * 1024 + 137;
    final source =
        Uint8List.fromList(List<int>.generate(fileSize, (i) => i % 251));

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((request) async {
      if (request.method == 'HEAD') {
        request.response.headers
          ..contentLength = fileSize
          ..set(HttpHeaders.acceptRangesHeader, 'bytes');
        await request.response.close();
        return;
      }

      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
        final range = rangeHeader.substring('bytes='.length).split('-');
        final start = int.parse(range[0]);
        final end = int.parse(range[1]);
        final length = end - start + 1;
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers
          ..contentLength = length
          ..set(HttpHeaders.contentRangeHeader,
              'bytes $start-$end/$fileSize');
        request.response.add(source.sublist(start, end + 1));
      } else {
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentLength = fileSize;
        request.response.add(source);
      }
      await request.response.close();
    });

    final dir = await Directory.systemTemp.createTemp('fdm_multipart_test');
    addTearDown(() => dir.delete(recursive: true));
    final savePath = '${dir.path}/book.epub';

    final downloader = MultiPartDownloader(dio: Dio(), connections: 4);
    final success = await downloader.download(
      'http://${server.address.address}:${server.port}/book.epub',
      savePath,
      CancelToken(),
    );

    expect(success, isTrue);
    final result = await File(savePath).readAsBytes();
    expect(result.length, fileSize);
    expect(result, orderedEquals(source));
  });
}
