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

const String _expectedBrowserUa =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

const String _defaultDartUserAgent = 'Dart/3.14 (dart:io)';

class _ResponseSpec {
  _ResponseSpec({
    required this.statusCode,
    List<int>? body,
    this.contentType,
  }) : body = body ?? _kTransparentPng;

  final int statusCode;
  final List<int> body;
  final ContentType? contentType;
}

typedef _ResponseResolver = _ResponseSpec Function(
  Uri uri,
  Map<String, String> headers,
  List<String> rawUserAgents,
);

class _RecordedRequest {
  const _RecordedRequest(this.uri, this.headers, this.userAgentValues);

  final Uri uri;
  final Map<String, String> headers;
  final List<String> userAgentValues;
}

class _TestHttpState {
  final List<_RecordedRequest> requests = <_RecordedRequest>[];
  _ResponseResolver responseFor = (_, _, _) =>
      _ResponseSpec(statusCode: HttpStatus.ok);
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

  @override
  void close({bool force = false}) {}
}

class _TestHttpRequest extends Fake implements HttpClientRequest {
  _TestHttpRequest(this.uri);

  @override
  final Uri uri;

  @override
  final _TestHttpHeaders headers = _TestHttpHeaders(<String, List<String>>{
    'user-agent': <String>[_defaultDartUserAgent],
  });

  @override
  Future<HttpClientResponse> close() async {
    final state = _httpState!;
    final uaList = List<String>.unmodifiable(
      headers.values['user-agent'] ?? const <String>[],
    );
    final snapshot = <String, String>{
      for (final entry in headers.values.entries)
        entry.key: entry.value.join(', '),
    };
    state.requests.add(_RecordedRequest(uri, snapshot, uaList));
    final spec = state.responseFor(uri, snapshot, uaList);
    return _TestHttpResponse(spec);
  }
}

class _TestHttpHeaders extends Fake implements HttpHeaders {
  _TestHttpHeaders([Map<String, List<String>>? initial]) {
    if (initial != null) {
      for (final entry in initial.entries) {
        values[entry.key.toLowerCase()] = List<String>.of(entry.value);
      }
    }
  }

  final Map<String, List<String>> values = <String, List<String>>{};

  @override
  ContentType? contentType;

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    values
        .putIfAbsent(name.toLowerCase(), () => <String>[])
        .add(value.toString());
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  void removeAll(String name) {
    values.remove(name.toLowerCase());
  }

  @override
  String? value(String name) {
    final list = values[name.toLowerCase()];
    if (list == null || list.isEmpty) return null;
    if (list.length > 1) {
      throw HttpException('More than one value for header $name');
    }
    return list.first;
  }

  @override
  List<String>? operator [](String name) => values[name.toLowerCase()];
}

class _TestHttpResponse extends Fake implements HttpClientResponse {
  _TestHttpResponse(this.spec) {
    headers.contentType = spec.contentType;
    headers.values['content-type'] = <String>[
      if (spec.contentType != null) spec.contentType!.toString(),
    ];
  }

  final _ResponseSpec spec;
  @override
  final _TestHttpHeaders headers = _TestHttpHeaders();

  @override
  int get statusCode => spec.statusCode;

  @override
  int get contentLength => spec.body.length;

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
    return Stream<List<int>>.value(spec.body).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Future<E> drain<E>([E? futureValue]) =>
      Stream<List<int>>.value(spec.body).drain<E>(futureValue);
}

ThemeData get _testTheme =>
    buildSlimTheme(brightness: Brightness.dark, accent: AccentId.terracotta);

Widget _host(Widget child) {
  return MaterialApp(
    theme: _testTheme,
    home: Scaffold(body: Center(child: child)),
  );
}

Future<void> _pumpFrames(WidgetTester tester, {int rounds = 8}) async {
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

  group('resolveCoverArtCandidateUrls', () {
    test('p1/p2 主节点依次回退去 param 原图与 p3/p4 等备用节点', () {
      expect(
        resolveCoverArtCandidateUrls(
          'http://p1.music.126.net/abc==/1.jpg?param=200y200',
        ),
        <String>[
          'https://p1.music.126.net/abc==/1.jpg?param=300y300',
          'https://p1.music.126.net/abc==/1.jpg',
          'https://p3.music.126.net/abc==/1.jpg',
          'https://p4.music.126.net/abc==/1.jpg',
          'https://p2.music.126.net/abc==/1.jpg',
        ],
      );
      expect(
        resolveCoverArtCandidateUrls(
          'https://p2.music.126.net/abc==/1.jpg?param=200y200',
        ),
        <String>[
          'https://p2.music.126.net/abc==/1.jpg?param=300y300',
          'https://p2.music.126.net/abc==/1.jpg',
          'https://p3.music.126.net/abc==/1.jpg',
          'https://p4.music.126.net/abc==/1.jpg',
          'https://p1.music.126.net/abc==/1.jpg',
        ],
      );
    });

    test('p3/p4 与裸域名节点按序生成备用节点并保留大图档 param', () {
      expect(
        resolveCoverArtCandidateUrls(
          'https://p3.music.126.net/x.jpg?foo=1&bar=2',
          preferLarge: true,
        ),
        <String>[
          'https://p3.music.126.net/x.jpg?foo=1&bar=2&param=640y640',
          'https://p3.music.126.net/x.jpg?foo=1&bar=2',
          'https://p4.music.126.net/x.jpg?foo=1&bar=2',
          'https://p1.music.126.net/x.jpg?foo=1&bar=2',
          'https://p2.music.126.net/x.jpg?foo=1&bar=2',
        ],
      );
      expect(
        resolveCoverArtCandidateUrls('https://music.126.net/x.jpg'),
        <String>[
          'https://music.126.net/x.jpg?param=300y300',
          'https://music.126.net/x.jpg',
          'https://p3.music.126.net/x.jpg',
          'https://p4.music.126.net/x.jpg',
          'https://p1.music.126.net/x.jpg',
          'https://p2.music.126.net/x.jpg',
        ],
      );
    });

    test('非网易云 URL 仅返回原始主 URL', () {
      const raw = 'https://example.com/a.jpg?param=200y200';
      expect(resolveCoverArtCandidateUrls(raw, preferLarge: true), <String>[
        raw,
      ]);
    });
  });

  testWidgets('网易云封面请求完全覆盖 Dart 默认 UA 并携带 Referer，缩略图统一 300y300', (
    tester,
  ) async {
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
    expect(request.userAgentValues, <String>[_expectedBrowserUa]);
    expect(request.headers['user-agent'], _expectedBrowserUa);
    expect(request.headers['user-agent'], isNot(contains('Dart/')));
    expect(request.headers['referer'], 'https://music.163.com/');
    expect(request.headers['accept'], contains('image/'));
  });

  testWidgets('模拟 CDN ua_acl 规则：Dart 默认 UA 或多值 UA 触发 403，单值浏览器 UA 直接 200', (
    tester,
  ) async {
    _httpState!.responseFor = (uri, headers, rawUserAgents) {
      final ua = rawUserAgents.join(', ');
      if (rawUserAgents.length != 1 || ua.contains('Dart/')) {
        return _ResponseSpec(
          statusCode: HttpStatus.forbidden,
          body: utf8.encode('<html>403 Forbidden</html>'),
          contentType: ContentType.html,
        );
      }
      return _ResponseSpec(statusCode: HttpStatus.ok);
    };

    await tester.pumpWidget(
      _host(
        const CoverArt(
          source: 'http://p1.music.126.net/waf_acl.jpg?param=200y200',
          size: 64,
        ),
      ),
    );
    await _pumpFrames(tester);

    expect(_httpState!.requests, hasLength(1));
    expect(_httpState!.requests.single.userAgentValues, <String>[
      _expectedBrowserUa,
    ]);
    expect(find.byIcon(Icons.music_note_rounded), findsNothing);
  });

  testWidgets('非网易云封面不改写 URL 且不携带网易云请求头', (tester) async {
    const source = 'https://example.com/cover.jpg?param=200y200';
    await tester.pumpWidget(_host(const CoverArt(source: source, size: 64)));
    await _pumpFrames(tester);

    expect(_httpState!.requests, hasLength(1));
    final request = _httpState!.requests.single;
    expect(request.uri.toString(), source);
    expect(request.userAgentValues, <String>[_defaultDartUserAgent]);
    expect(request.headers['user-agent'], _defaultDartUserAgent);
    expect(request.headers['referer'], isNull);
  });

  testWidgets('p1 主节点返回 403 时自动切换至 p3 节点并成功加载图片', (tester) async {
    _httpState!.responseFor = (uri, _, _) {
      if (uri.host == 'p1.music.126.net' || uri.host == 'p2.music.126.net') {
        return _ResponseSpec(
          statusCode: HttpStatus.forbidden,
          body: utf8.encode('<html>403 Forbidden</html>'),
          contentType: ContentType.html,
        );
      }
      return _ResponseSpec(statusCode: HttpStatus.ok);
    };

    await tester.pumpWidget(
      _host(
        const CoverArt(
          source: 'https://p1.music.126.net/playlist_cover.jpg?param=200y200',
          size: 160,
        ),
      ),
    );
    await _pumpFrames(tester, rounds: 10);

    expect(_httpState!.requests, hasLength(3));
    expect(
      _httpState!.requests[0].uri.toString(),
      'https://p1.music.126.net/playlist_cover.jpg?param=300y300',
    );
    expect(
      _httpState!.requests[1].uri.toString(),
      'https://p1.music.126.net/playlist_cover.jpg',
    );
    expect(
      _httpState!.requests[2].uri.toString(),
      'https://p3.music.126.net/playlist_cover.jpg',
    );
    for (final req in _httpState!.requests) {
      expect(req.userAgentValues, <String>[_expectedBrowserUa]);
      expect(req.headers['referer'], 'https://music.163.com/');
    }
    expect(find.byIcon(Icons.music_note_rounded), findsNothing);
  });

  testWidgets('p2 副节点返回 403 时自动切换至 p3 节点并保留 Referer', (tester) async {
    _httpState!.responseFor = (uri, _, _) => uri.host == 'p2.music.126.net'
        ? _ResponseSpec(statusCode: HttpStatus.forbidden)
        : _ResponseSpec(statusCode: HttpStatus.ok);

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
    expect(_httpState!.requests[1].uri.host, 'p2.music.126.net');
    expect(_httpState!.requests[2].uri.host, 'p3.music.126.net');
    for (final req in _httpState!.requests) {
      expect(req.userAgentValues, <String>[_expectedBrowserUa]);
      expect(req.headers['referer'], 'https://music.163.com/');
    }
    expect(find.byIcon(Icons.music_note_rounded), findsNothing);
  });

  testWidgets('p1 返回 200 非图片 HTML 且 p3 返回 200 XML 时继续回退至 p4 成功加载', (
    tester,
  ) async {
    _httpState!.responseFor = (uri, _, _) {
      if (uri.host == 'p1.music.126.net') {
        return _ResponseSpec(
          statusCode: HttpStatus.ok,
          body: utf8.encode('<html><body>not an image</body></html>'),
          contentType: ContentType.html,
        );
      }
      if (uri.host == 'p3.music.126.net') {
        return _ResponseSpec(
          statusCode: HttpStatus.ok,
          body: utf8.encode('<Error><Code>NoSuchKey</Code></Error>'),
          contentType: ContentType('application', 'xml', charset: 'utf-8'),
        );
      }
      return _ResponseSpec(statusCode: HttpStatus.ok);
    };

    await tester.pumpWidget(
      _host(
        const CoverArt(
          source: 'https://p1.music.126.net/non_image.jpg?param=200y200',
          size: 120,
        ),
      ),
    );
    await _pumpFrames(tester, rounds: 12);

    expect(_httpState!.requests, hasLength(4));
    expect(_httpState!.requests.map((r) => r.uri.host).toList(), <String>[
      'p1.music.126.net',
      'p1.music.126.net',
      'p3.music.126.net',
      'p4.music.126.net',
    ]);
    expect(find.byIcon(Icons.music_note_rounded), findsNothing);
  });

  testWidgets('p1 返回 404 时自动按节点回退成功加载', (tester) async {
    _httpState!.responseFor = (uri, _, _) {
      if (uri.host == 'p1.music.126.net' || uri.host == 'p2.music.126.net') {
        return _ResponseSpec(
          statusCode: HttpStatus.notFound,
          body: utf8.encode('<Error>Not Found</Error>'),
          contentType: ContentType('application', 'xml', charset: 'utf-8'),
        );
      }
      return _ResponseSpec(statusCode: HttpStatus.ok);
    };

    await tester.pumpWidget(
      _host(
        const CoverArt(
          source: 'https://p1.music.126.net/missing_on_p1.jpg?param=200y200',
          size: 120,
        ),
      ),
    );
    await _pumpFrames(tester, rounds: 10);

    expect(_httpState!.requests, hasLength(3));
    expect(_httpState!.requests[0].uri.host, 'p1.music.126.net');
    expect(_httpState!.requests[1].uri.host, 'p1.music.126.net');
    expect(_httpState!.requests[2].uri.host, 'p3.music.126.net');
    expect(find.byIcon(Icons.music_note_rounded), findsNothing);
  });

  for (final mainStatus in <int>[
    HttpStatus.forbidden,
    HttpStatus.internalServerError,
  ]) {
    testWidgets('主 URL $mainStatus 时完整尝试所有候选节点，连续失败后请求封顶不再增长', (
      tester,
    ) async {
      late StateSetter setHostState;
      _httpState!.responseFor = (uri, _, _) => _ResponseSpec(
        statusCode: uri.queryParameters.containsKey('param')
            ? mainStatus
            : HttpStatus.internalServerError,
      );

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
      await _pumpFrames(tester, rounds: 10);

      expect(_httpState!.requests, hasLength(5));
      expect(
        _httpState!.requests.map((r) => r.uri.toString()).toList(),
        <String>[
          'https://p1.music.126.net/fallback_$mainStatus.jpg?foo=1&param=300y300',
          'https://p1.music.126.net/fallback_$mainStatus.jpg?foo=1',
          'https://p3.music.126.net/fallback_$mainStatus.jpg?foo=1',
          'https://p4.music.126.net/fallback_$mainStatus.jpg?foo=1',
          'https://p2.music.126.net/fallback_$mainStatus.jpg?foo=1',
        ],
      );
      for (final req in _httpState!.requests) {
        expect(req.userAgentValues, <String>[_expectedBrowserUa]);
        expect(req.headers['referer'], 'https://music.163.com/');
      }

      await _pumpFrames(tester, rounds: 5);
      for (var i = 0; i < 4; i++) {
        setHostState(() {});
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(_httpState!.requests, hasLength(5));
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
    _httpState!.responseFor = (uri, _, _) => uri.path.contains('old.jpg')
        ? _ResponseSpec(statusCode: HttpStatus.internalServerError)
        : _ResponseSpec(statusCode: HttpStatus.ok);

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
    await _pumpFrames(tester, rounds: 10);
    expect(_httpState!.requests, hasLength(5));
    expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);

    source = 'https://p2.music.126.net/new.jpg?param=200y200';
    setHostState(() {});
    await _pumpFrames(tester);

    expect(_httpState!.requests, hasLength(6));
    expect(
      _httpState!.requests.last.uri.toString(),
      'https://p2.music.126.net/new.jpg?param=300y300',
    );
    await _pumpFrames(tester, rounds: 3);
    expect(_httpState!.requests, hasLength(6));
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

  testWidgets('retryToken 变化后解除失败锁并重新加载同一 URL', (tester) async {
    late StateSetter setHostState;
    var retryToken = 0;
    var fail = true;
    _httpState!.responseFor = (_, _, _) => _ResponseSpec(
      statusCode: fail ? HttpStatus.internalServerError : HttpStatus.ok,
    );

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
    await _pumpFrames(tester, rounds: 10);
    expect(_httpState!.requests, hasLength(5));
    expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);

    fail = false;
    retryToken = 1;
    setHostState(() {});
    await _pumpFrames(tester, rounds: 10);
    expect(_httpState!.requests, hasLength(6));
    expect(find.byIcon(Icons.music_note_rounded), findsNothing);
  });

  testWidgets('本地路径与 content:// 封面不发起网络请求且保持占位兜底', (tester) async {
    await tester.pumpWidget(
      _host(
        const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CoverArt(
              source: 'content://media/external/audio/albumart/1',
              size: 64,
            ),
            CoverArt(source: '/nonexistent/slim_music_cover_test.jpg', size: 64),
          ],
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await _pumpFrames(tester);

    expect(_httpState!.requests, isEmpty);
    expect(find.byIcon(Icons.music_note_rounded), findsNWidgets(2));
  });

  test('真实连接本地 HttpServer 验证单值 UA + Referer 与 403/非图片回退解码成功', () async {
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() {
      HttpOverrides.global = previousOverrides;
    });

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    final received = <Map<String, Object?>>[];
    server.listen((HttpRequest request) async {
      Object? uaValues;
      String? uaSingle;
      String? uaError;
      try {
        uaValues = request.headers['user-agent'];
      } catch (error) {
        uaError = error.toString();
      }
      try {
        uaSingle = request.headers.value('user-agent');
      } catch (error) {
        uaError = '${uaError ?? ''} value:$error'.trim();
      }
      received.add(<String, Object?>{
        'path': request.uri.path,
        'uaValues': uaValues,
        'uaSingle': uaSingle,
        'uaError': uaError,
        'referer': request.headers.value('referer'),
      });

      if (request.uri.path == '/forbidden.png') {
        request.response.statusCode = HttpStatus.forbidden;
        request.response.headers.contentType = ContentType.html;
        request.response.write('<html><body>403 Forbidden</body></html>');
      } else if (request.uri.path == '/html200.png') {
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType.html;
        request.response.write('<html><body>200 Error Page</body></html>');
      } else {
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add(_kTransparentPng);
      }
      await request.response.close();
    });

    final base = 'http://127.0.0.1:${server.port}';
    final provider = CoverNetworkImage(
      '$base/forbidden.png',
      headers: neteaseImageHeadersFor('https://p1.music.126.net/real.jpg'),
      fallbackUrls: <String>[
        '$base/html200.png',
        '$base/ok.png',
      ],
    );
    final stream = provider.resolve(ImageConfiguration.empty);
    final completer = Completer<ImageInfo>();
    final listener = ImageStreamListener(
      (info, _) {
        if (!completer.isCompleted) {
          completer.complete(info);
        } else {
          info.dispose();
        }
      },
      onError: (error, stack) {
        if (!completer.isCompleted) {
          completer.completeError(error, stack);
        }
      },
    );
    stream.addListener(listener);
    final info = await completer.future.timeout(const Duration(seconds: 8));
    stream.removeListener(listener);
    final width = info.image.width;
    final height = info.image.height;
    info.dispose();

    expect(width, 1);
    expect(height, 1);
    expect(
      received.map((item) => item['path']).toList(),
      <String>['/forbidden.png', '/html200.png', '/ok.png'],
    );
    for (final item in received) {
      expect(item['uaError'], isNull);
      expect(item['uaValues'], <String>[_expectedBrowserUa]);
      expect(item['uaSingle'], _expectedBrowserUa);
      expect(item['referer'], 'https://music.163.com/');
    }
  });

  group('统一封面缓存档位', () {
    test('缩略图尺寸收敛到 300 档，大图与 preferLarge 收敛到 640 档', () {
      for (final logical in <double>[40, 46, 64, 120, 199]) {
        expect(
          coverArtCacheBucketPx(logicalSize: logical),
          kCoverArtThumbCachePx,
        );
      }
      for (final logical in <double>[200, 240, 378, 930]) {
        expect(
          coverArtCacheBucketPx(logicalSize: logical),
          kCoverArtLargeCachePx,
        );
      }
      expect(
        coverArtCacheBucketPx(logicalSize: 46, preferLarge: true),
        kCoverArtLargeCachePx,
      );
    });

    test('同曲不同缩略尺寸共享同一 ImageProvider 缓存键', () {
      const url = 'https://p1.music.126.net/abc==/1.jpg?param=200y200';
      final a = buildCoverArtImageProvider(url, logicalSize: 46);
      final b = buildCoverArtImageProvider(url, logicalSize: 42);
      final c = buildCoverArtImageProvider(url, logicalSize: 64);
      final d = buildCoverArtImageProvider(url, logicalSize: 930);
      final e = buildCoverArtImageProvider(
        url,
        logicalSize: 46,
        preferLarge: true,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, c);
      expect(a, isNot(d));
      expect(d, e);

      expect(a, isA<ResizeImage>());
      final thumb = a as ResizeImage;
      expect(thumb.width, kCoverArtThumbCachePx);
      expect(thumb.height, kCoverArtThumbCachePx);
      final large = d as ResizeImage;
      expect(large.width, kCoverArtLargeCachePx);
      expect(large.height, kCoverArtLargeCachePx);

      // 底层网络图片同步收敛到 300y300 / 640y640
      final thumbInner = thumb.imageProvider as CoverNetworkImage;
      expect(thumbInner.url, contains('param=300y300'));
      final largeInner = large.imageProvider as CoverNetworkImage;
      expect(largeInner.url, contains('param=640y640'));
    });

    testWidgets('同曲多尺寸缩略图仅发起一次网络请求，大图独立使用 640 档', (tester) async {
      const source =
          'https://p1.music.126.net/shared_cache.jpg?param=200y200';
      await tester.pumpWidget(
        _host(
          const Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              CoverArt(source: source, size: 46),
              CoverArt(source: source, size: 42),
              CoverArt(source: source, size: 64),
            ],
          ),
        ),
      );
      await _pumpFrames(tester, rounds: 10);

      expect(_httpState!.requests, hasLength(1));
      expect(
        _httpState!.requests.single.uri.toString(),
        'https://p1.music.126.net/shared_cache.jpg?param=300y300',
      );
      expect(find.byIcon(Icons.music_note_rounded), findsNothing);

      await tester.pumpWidget(
        _host(
          const Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              CoverArt(source: source, size: 46),
              CoverArt(source: source, size: 240),
            ],
          ),
        ),
      );
      await _pumpFrames(tester, rounds: 10);

      expect(_httpState!.requests, hasLength(2));
      expect(
        _httpState!.requests.last.uri.toString(),
        'https://p1.music.126.net/shared_cache.jpg?param=640y640',
      );
      expect(find.byIcon(Icons.music_note_rounded), findsNothing);
    });
  });
}
