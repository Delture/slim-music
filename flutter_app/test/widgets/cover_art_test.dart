import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/theme/slim_theme.dart';
import 'package:slim_music/src/widgets/cover_art.dart';

final Uint8List _kTransparentPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAABmJLR0QA/wD/AP+gvaeTAAAACXBIWXMAAAsTAAALEwEAmpwYAAAAB3RJTUUH5gMQFwcdLl4wmwAAAAtJREFUCNdjYAACAAAFAAHiJgWbAAAAAElFTkSuQmCC',
);

typedef _StatusResolver = int Function(Uri uri, Map<String, String> headers);

class _RecordedRequest {
  const _RecordedRequest(this.uri, this.headers);

  final Uri uri;
  final Map<String, String> headers;
}

class _TestHttpState {
  final List<_RecordedRequest> requests = <_RecordedRequest>[];
  _StatusResolver statusFor = (_, _) => HttpStatus.ok;
  List<int> body = _kTransparentPng;
}

_TestHttpState? _httpState;

class _TestHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _TestHttpClient();
}

class _TestHttpClient extends Fake implements HttpClient {
  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _TestHttpRequest(url);
}

class _TestHttpRequest extends Fake implements HttpClientRequest {
  _TestHttpRequest(this.uri);

  @override
  final Uri uri;

  @override
  final _TestHttpHeaders headers = _TestHttpHeaders();

  @override
  Future<HttpClientResponse> close() async {
    final state = _httpState!;
    final snapshot = <String, String>{
      for (final entry in headers.values.entries)
        entry.key: entry.value.join(', '),
    };
    state.requests.add(_RecordedRequest(uri, snapshot));
    final status = state.statusFor(uri, snapshot);
    return _TestHttpResponse(status, state.body);
  }
}

class _TestHttpHeaders extends Fake implements HttpHeaders {
  final Map<String, List<String>> values = <String, List<String>>{};

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    values
        .putIfAbsent(name.toLowerCase(), () => <String>[])
        .add(value.toString());
  }

  @override
  String? value(String name) {
    final list = values[name.toLowerCase()];
    return list == null || list.isEmpty ? null : list.first;
  }

  @override
  List<String>? operator [](String name) => values[name.toLowerCase()];
}

class _TestHttpResponse extends Fake implements HttpClientResponse {
  _TestHttpResponse(this.statusCode, this.body);

  @override
  final int statusCode;
  final List<int> body;

  @override
  int get contentLength => body.length;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.decompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(body).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Future<E> drain<E>([E? futureValue]) =>
      Stream<List<int>>.value(body).drain<E>(futureValue);
}

ThemeData get _testTheme =>
    buildSlimTheme(brightness: Brightness.dark, accent: AccentId.terracotta);

Widget _host(Widget child) {
  return MaterialApp(
    theme: _testTheme,
    home: Scaffold(body: Center(child: child)),
  );
}

Future<void> _pumpFrames(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  setUpAll(() {
    HttpOverrides.global = _TestHttpOverrides();
  });

  setUp(() {
    HttpOverrides.global = _TestHttpOverrides();
    _httpState = _TestHttpState();
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
  });

  group('isNeteaseImageUrl', () {
    test('仅识别 music.126.net 及其子域名', () {
      expect(isNeteaseImageUrl('https://music.126.net/a.jpg'), isTrue);
      expect(isNeteaseImageUrl('http://p1.music.126.net/a.jpg'), isTrue);
      expect(isNeteaseImageUrl('//p2.music.126.net/a.jpg'), isTrue);
      expect(isNeteaseImageUrl('  https://p3.music.126.net/a.jpg  '), isTrue);
      expect(isNeteaseImageUrl('https://evilmusic.126.net/a.jpg'), isFalse);
      expect(
        isNeteaseImageUrl('https://music.126.net.evil.com/a.jpg'),
        isFalse,
      );
      expect(isNeteaseImageUrl('https://example.com/a.jpg'), isFalse);
      expect(isNeteaseImageUrl('/storage/emulated/0/cover.jpg'), isFalse);
      expect(isNeteaseImageUrl('content://media/external/albumart/1'), isFalse);
    });
  });

  group('resolveCoverArtUrls', () {
    test('升级 https 并输出两档尺寸与去 param 回退', () {
      final thumb = resolveCoverArtUrls(
        'http://p1.music.126.net/abc==/1.jpg?param=200y200',
      );
      expect(
        thumb.primary,
        'https://p1.music.126.net/abc==/1.jpg?param=300y300',
      );
      expect(thumb.fallback, 'https://p1.music.126.net/abc==/1.jpg');

      final large = resolveCoverArtUrls(
        '//p2.music.126.net/abc==/1.jpg?param=200y200',
        preferLarge: true,
      );
      expect(
        large.primary,
        'https://p2.music.126.net/abc==/1.jpg?param=640y640',
      );
      expect(large.fallback, 'https://p2.music.126.net/abc==/1.jpg');
    });

    test('替换 param 时保留其他查询参数', () {
      final urls = resolveCoverArtUrls(
        'https://p3.music.126.net/x.jpg?foo=1&param=200y200&bar=2',
        preferLarge: true,
      );
      expect(
        urls.primary,
        'https://p3.music.126.net/x.jpg?foo=1&param=640y640&bar=2',
      );
      expect(urls.fallback, 'https://p3.music.126.net/x.jpg?foo=1&bar=2');
    });

    test('无 param 时追加，回退 URL 不带 param', () {
      final urls = resolveCoverArtUrls('https://music.126.net/x.jpg?foo=1');
      expect(urls.primary, 'https://music.126.net/x.jpg?foo=1&param=300y300');
      expect(urls.fallback, 'https://music.126.net/x.jpg?foo=1');
    });

    test('非网易云 URL 保持原样且无回退', () {
      for (final raw in <String>[
        'https://example.com/a.jpg?param=200y200',
        'http://example.com/a.jpg',
        '/storage/emulated/0/Music/cover.jpg',
        'content://media/external/audio/albumart/1',
      ]) {
        final urls = resolveCoverArtUrls(raw, preferLarge: true);
        expect(urls.primary, raw);
        expect(urls.fallback, isNull);
      }
    });
  });

  testWidgets('网易云封面请求携带 UA 与 Referer，缩略图统一 300y300', (tester) async {
    await tester.pumpWidget(
      _host(
        const CoverArt(
          source: 'http://p1.music.126.net/abc==/1.jpg?foo=1&param=200y200',
          size: 64,
        ),
      ),
    );
    await _pumpFrames(tester);

    expect(_httpState!.requests, hasLength(1));
    final request = _httpState!.requests.single;
    expect(
      request.uri.toString(),
      'https://p1.music.126.net/abc==/1.jpg?foo=1&param=300y300',
    );
    expect(
      request.headers['user-agent'],
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36',
    );
    expect(request.headers['referer'], 'https://music.163.com/');
  });

  testWidgets('非网易云封面不改写 URL 且不携带网易云请求头', (tester) async {
    const source = 'https://example.com/cover.jpg?param=200y200';
    await tester.pumpWidget(_host(const CoverArt(source: source, size: 64)));
    await _pumpFrames(tester);

    expect(_httpState!.requests, hasLength(1));
    final request = _httpState!.requests.single;
    expect(request.uri.toString(), source);
    expect(request.headers['user-agent'], isNull);
    expect(request.headers['referer'], isNull);
  });

  for (final mainStatus in <int>[
    HttpStatus.forbidden,
    HttpStatus.internalServerError,
  ]) {
    testWidgets('主 URL $mainStatus 时回退原图一次，连续失败后请求封顶不再增长', (tester) async {
      late StateSetter setHostState;
      _httpState!.statusFor = (uri, _) =>
          uri.queryParameters.containsKey('param')
          ? mainStatus
          : HttpStatus.internalServerError;

      await tester.pumpWidget(
        MaterialApp(
          theme: _testTheme,
          home: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return Scaffold(
                body: Center(
                  child: CoverArt(
                    source:
                        'https://p1.music.126.net/fallback_$mainStatus.jpg?foo=1&param=200y200',
                    size: 64,
                  ),
                ),
              );
            },
          ),
        ),
      );
      await _pumpFrames(tester);

      expect(_httpState!.requests, hasLength(2));
      expect(
        _httpState!.requests[0].uri.toString(),
        'https://p1.music.126.net/fallback_$mainStatus.jpg?foo=1&param=300y300',
      );
      expect(
        _httpState!.requests[1].uri.toString(),
        'https://p1.music.126.net/fallback_$mainStatus.jpg?foo=1',
      );

      await _pumpFrames(tester, rounds: 5);
      for (var i = 0; i < 4; i++) {
        setHostState(() {});
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(_httpState!.requests, hasLength(2));
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
    });
  }

  testWidgets('父组件普通重建不重置状态或重复请求', (tester) async {
    late StateSetter setHostState;
    await tester.pumpWidget(
      MaterialApp(
        theme: _testTheme,
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return const Scaffold(
              body: Center(
                child: CoverArt(
                  source: 'https://p1.music.126.net/rebuild.jpg?param=200y200',
                  size: 64,
                ),
              ),
            );
          },
        ),
      ),
    );
    await _pumpFrames(tester);
    expect(_httpState!.requests, hasLength(1));

    for (var i = 0; i < 5; i++) {
      setHostState(() {});
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(_httpState!.requests, hasLength(1));
  });

  testWidgets('切换 source 后重置失败状态并重新加载', (tester) async {
    late StateSetter setHostState;
    var source = 'https://p1.music.126.net/old.jpg?param=200y200';
    _httpState!.statusFor = (uri, _) => uri.path.contains('old.jpg')
        ? HttpStatus.internalServerError
        : HttpStatus.ok;

    await tester.pumpWidget(
      MaterialApp(
        theme: _testTheme,
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return Scaffold(
              body: Center(child: CoverArt(source: source, size: 64)),
            );
          },
        ),
      ),
    );
    await _pumpFrames(tester);
    expect(_httpState!.requests, hasLength(2));
    expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);

    source = 'https://p2.music.126.net/new.jpg?param=200y200';
    setHostState(() {});
    await _pumpFrames(tester);

    expect(_httpState!.requests, hasLength(3));
    expect(
      _httpState!.requests.last.uri.toString(),
      'https://p2.music.126.net/new.jpg?param=300y300',
    );
    await _pumpFrames(tester, rounds: 3);
    expect(_httpState!.requests, hasLength(3));
    expect(find.byIcon(Icons.music_note_rounded), findsNothing);
  });

  for (final scenario in <(String, double, bool)>[
    ('大尺寸', 240, false),
    ('显式大图', 160, true),
  ]) {
    testWidgets('${scenario.$1}统一请求 640y640', (tester) async {
      await tester.pumpWidget(
        _host(
          CoverArt(
            source:
                'https://p1.music.126.net/large_${scenario.$2}.jpg?param=200y200',
            size: scenario.$2,
            preferLarge: scenario.$3,
          ),
        ),
      );
      await _pumpFrames(tester);

      expect(_httpState!.requests, hasLength(1));
      expect(
        _httpState!.requests.single.uri.toString(),
        'https://p1.music.126.net/large_${scenario.$2}.jpg?param=640y640',
      );
    });
  }

  testWidgets('p2 副节点原图失败时自动切换至 p1 节点并去除 Referer', (tester) async {
    _httpState!.statusFor = (uri, _) => uri.host == 'p1.music.126.net'
        ? HttpStatus.ok
        : HttpStatus.forbidden;

    await tester.pumpWidget(
      _host(
        const CoverArt(
          source: 'https://p2.music.126.net/alt_host.jpg?param=200y200',
          size: 160,
        ),
      ),
    );
    await _pumpFrames(tester, rounds: 10);

    expect(_httpState!.requests, hasLength(3));
    expect(_httpState!.requests[0].uri.host, 'p2.music.126.net');
    expect(_httpState!.requests[0].headers['referer'], 'https://music.163.com/');
    expect(_httpState!.requests[1].uri.host, 'p2.music.126.net');
    expect(_httpState!.requests[1].headers['referer'], isNull);
    expect(_httpState!.requests[2].uri.host, 'p1.music.126.net');
    expect(_httpState!.requests[2].headers['referer'], isNull);
    expect(find.byIcon(Icons.music_note_rounded), findsNothing);
  });

  testWidgets('retryToken 变化后解除失败锁并重新加载同一 URL', (tester) async {
    late StateSetter setHostState;
    var retryToken = 0;
    var fail = true;
    _httpState!.statusFor = (_, _) =>
        fail ? HttpStatus.internalServerError : HttpStatus.ok;

    await tester.pumpWidget(
      MaterialApp(
        theme: _testTheme,
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return Scaffold(
              body: Center(
                child: CoverArt(
                  source: 'https://p1.music.126.net/retry_me.jpg?param=200y200',
                  size: 120,
                  retryToken: retryToken,
                ),
              ),
            );
          },
        ),
      ),
    );
    await _pumpFrames(tester);
    expect(_httpState!.requests, hasLength(2));
    expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);

    fail = false;
    retryToken = 1;
    setHostState(() {});
    await _pumpFrames(tester);
    expect(_httpState!.requests, hasLength(3));
    expect(find.byIcon(Icons.music_note_rounded), findsNothing);
  });
}
