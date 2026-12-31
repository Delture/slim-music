import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/bridge/api.dart' as bridge;
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/core/rust_core_api.dart';
import 'package:slim_music/src/domain/models.dart';

class _FakeCoreHandle implements bridge.CoreHandle {
  _FakeCoreHandle(this.onGetLocalLyricFile);

  final bridge.LyricPayloadDto Function(String path) onGetLocalLyricFile;
  final List<String> requestedPaths = [];
  bool disposed = false;

  @override
  Stream<bridge.LibraryUpdateDto> subscribeLibraryUpdates() =>
      const Stream<bridge.LibraryUpdateDto>.empty();

  @override
  Future<bridge.LyricPayloadDto> getLocalLyricFile({required String path}) async {
    requestedPaths.add(path);
    return onGetLocalLyricFile(path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #dispose) {
      disposed = true;
      return null;
    }
    return super.noSuchMethod(invocation);
  }
}

void main() {
  const emptyLyric = LyricPayload(lines: [], raw: '');

  group('RustCoreApi content:// 歌词读取与解析', () {
    test('未注入宿主读取回调时抛出明确的 CoreException', () async {
      await expectLater(
        RustCoreApi.loadContentLyric('content://media/external/lyric/1'),
        throwsA(
          isA<CoreException>().having(
            (e) => e.message,
            'message',
            contains('content://'),
          ),
        ),
      );
    });

    test('宿主返回 null 时得到空歌词载荷', () async {
      final requested = <String>[];
      final payload = await RustCoreApi.loadContentLyric(
        'content://media/external/lyric/2',
        readContentLyric: (uri) async {
          requested.add(uri);
          return null;
        },
      );

      expect(payload, emptyLyric);
      expect(requested, ['content://media/external/lyric/2']);
    });

    test('宿主返回空 lrcB64 时直接返回空载荷且不调用解析器', () async {
      var parserCalled = false;
      final payload = await RustCoreApi.loadContentLyric(
        'content://media/external/lyric/3',
        readContentLyric: (_) async => (
          lrcB64: '',
          tlyricB64: 'WzAwOjAxLjAwXdS2',
        ),
        parseContentLyricB64: (lrcB64, {transB64}) async {
          parserCalled = true;
          return emptyLyric;
        },
      );

      expect(payload, emptyLyric);
      expect(parserCalled, isFalse);
    });

    test('读取到 base64 字节后按原样传入解析器并透传译文', () async {
      String? receivedLrc;
      String? receivedTrans;
      final expected = LyricPayload(
        lines: const [
          LyricLine(
            time: Duration(milliseconds: 1200),
            text: 'Hello',
            translation: '你好',
          ),
        ],
        raw: '[00:01.20]Hello',
        translated: '[00:01.20]你好',
      );

      final payload = await RustCoreApi.loadContentLyric(
        'content://media/external/lyric/4',
        readContentLyric: (_) async => (
          lrcB64: 'WzAwOjAxLjIwXUhlbGxv',
          tlyricB64: 'WzAwOjAxLjIwXdS2',
        ),
        parseContentLyricB64: (lrcB64, {transB64}) async {
          receivedLrc = lrcB64;
          receivedTrans = transB64;
          return expected;
        },
      );

      expect(payload, expected);
      expect(receivedLrc, 'WzAwOjAxLjIwXUhlbGxv');
      expect(receivedTrans, 'WzAwOjAxLjIwXdS2');
    });

    test('宿主读取异常经 _guard 归一为 CoreException', () async {
      await expectLater(
        RustCoreApi.loadContentLyric(
          'content://media/external/lyric/5',
          readContentLyric: (_) async => throw StateError('宿主读取失败'),
        ),
        throwsA(
          isA<CoreException>().having(
            (e) => e.message,
            'message',
            contains('宿主读取失败'),
          ),
        ),
      );
    });

    test('解析器异常经 _guard 归一为 CoreException，CoreException 原样透传', () async {
      await expectLater(
        RustCoreApi.loadContentLyric(
          'content://media/external/lyric/6',
          readContentLyric: (_) async => (lrcB64: 'bHlj', tlyricB64: null),
          parseContentLyricB64: (lrcB64, {transB64}) async =>
              throw StateError('解析失败'),
        ),
        throwsA(
          isA<CoreException>().having(
            (e) => e.message,
            'message',
            contains('解析失败'),
          ),
        ),
      );

      await expectLater(
        RustCoreApi.loadContentLyric(
          'content://media/external/lyric/7',
          readContentLyric: (_) async => (lrcB64: 'bHlj', tlyricB64: null),
          parseContentLyricB64: (lrcB64, {transB64}) async =>
              throw const CoreException('明确的歌词错误'),
        ),
        throwsA(
          isA<CoreException>().having(
            (e) => e.message,
            'message',
            '明确的歌词错误',
          ),
        ),
      );
    });
  });

  group('RustCoreApi 本地歌词路径分流', () {
    test('非 content:// 路径保持走 Rust 文件读取并完成 DTO 转换', () async {
      final handle = _FakeCoreHandle(
        (_) => const bridge.LyricPayloadDto(
          lines: [
            bridge.LyricLineDto(
              timeMs: 1500,
              text: '本地歌词',
              translation: 'Local lyric',
            ),
          ],
          raw: '[00:01.50]本地歌词',
          translated: '[00:01.50]Local lyric',
        ),
      );
      var contentReaderCalled = false;
      final api = RustCoreApi.forTesting(
        handle: handle,
        readContentLyric: (_) async {
          contentReaderCalled = true;
          return null;
        },
      );

      final payload = await api.loadLocalLyric('/music/song.mp3');

      expect(handle.requestedPaths, ['/music/song.mp3']);
      expect(contentReaderCalled, isFalse);
      expect(
        payload,
        const LyricPayload(
          lines: [
            LyricLine(
              time: Duration(milliseconds: 1500),
              text: '本地歌词',
              translation: 'Local lyric',
            ),
          ],
          raw: '[00:01.50]本地歌词',
          translated: '[00:01.50]Local lyric',
        ),
      );

      await api.dispose();
      expect(handle.disposed, isTrue);
    });

    test('content:// 路径使用注入的读取与解析回调，不调用 Rust 文件读取', () async {
      final handle = _FakeCoreHandle(
        (_) => throw StateError('content:// 不应走 Rust 文件读取'),
      );
      final api = RustCoreApi.forTesting(
        handle: handle,
        readContentLyric: (_) async => (
          lrcB64: 'WzAwOjAyLjAwXdlUfg==',
          tlyricB64: 'WzAwOjAyLjAwXUhlbGxv',
        ),
        parseContentLyricB64: (lrcB64, {transB64}) async => LyricPayload(
          lines: const [
            LyricLine(
              time: Duration(seconds: 2),
              text: '你好',
              translation: 'Hello',
            ),
          ],
          raw: lrcB64,
          translated: transB64,
        ),
      );

      final payload = await api.loadLocalLyric(
        'content://media/external/lyric/8',
      );

      expect(handle.requestedPaths, isEmpty);
      expect(
        payload,
        const LyricPayload(
          lines: [
            LyricLine(
              time: Duration(seconds: 2),
              text: '你好',
              translation: 'Hello',
            ),
          ],
          raw: 'WzAwOjAyLjAwXdlUfg==',
          translated: 'WzAwOjAyLjAwXUhlbGxv',
        ),
      );
      await api.dispose();
    });

    test('content:// 路径未注入读取回调时抛出 CoreException', () async {
      final handle = _FakeCoreHandle(
        (_) => throw StateError('content:// 不应走 Rust 文件读取'),
      );
      final api = RustCoreApi.forTesting(handle: handle);

      await expectLater(
        api.loadLocalLyric('content://media/external/lyric/9'),
        throwsA(isA<CoreException>()),
      );
      expect(handle.requestedPaths, isEmpty);
      await api.dispose();
    });
  });
}
