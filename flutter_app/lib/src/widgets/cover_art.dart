import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../theme/slim_motion.dart';
import '../theme/slim_theme.dart';

/// 浏览器 User-Agent：用于覆盖 `dart:io` 默认的 `Dart/<ver> (dart:io)`，
/// 避免网易云 `p1`/`p2` 图片 CDN 的 `ua_acl.access` 规则返回 403。
const String _browserUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

/// 网易云图片 CDN 所需请求头：补齐浏览器 UA、音乐站 Referer 与浏览器 Accept，避免节点 403。
const Map<String, String> _neteaseImageHeaders = <String, String>{
  'User-Agent': _browserUserAgent,
  'Referer': 'https://music.163.com/',
  'Accept':
      'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8',
};

/// 若 [url] 属于网易云图片 CDN，则返回所需请求头，否则返回 null。
Map<String, String>? neteaseImageHeadersFor(String url) {
  return isNeteaseImageUrl(url) ? _neteaseImageHeaders : null;
}

bool _isNeteaseCdnImageHost(String host) {
  return host == 'music.126.net' ||
      RegExp(r'^p\d+\.music\.126\.net$').hasMatch(host);
}

/// 按回退优先级生成网易云图片备用节点域名列表。
///
/// `p1`/`p2` 会触发 Dart 默认 UA 的 `ua_acl.access` 403，优先回退到 `p3`/`p4`；
/// 若主节点本身为 `p3`/`p4`，则优先回退另一无 UA ACL 节点，再回退 `p1`/`p2`。
List<String> _neteaseAlternateHosts(String host) {
  if (host == 'p1.music.126.net') {
    return const <String>[
      'p3.music.126.net',
      'p4.music.126.net',
      'p2.music.126.net',
    ];
  }
  if (host == 'p2.music.126.net') {
    return const <String>[
      'p3.music.126.net',
      'p4.music.126.net',
      'p1.music.126.net',
    ];
  }
  if (host == 'p3.music.126.net') {
    return const <String>[
      'p4.music.126.net',
      'p1.music.126.net',
      'p2.music.126.net',
    ];
  }
  if (host == 'p4.music.126.net') {
    return const <String>[
      'p3.music.126.net',
      'p1.music.126.net',
      'p2.music.126.net',
    ];
  }
  return const <String>[
    'p3.music.126.net',
    'p4.music.126.net',
    'p1.music.126.net',
    'p2.music.126.net',
  ];
}

/// 若 [url] 属于网易云图片 CDN，生成等价备用节点地址列表（已排除原节点）。
List<String> _neteaseAlternateHostUrls(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return const <String>[];
  final host = uri.host.toLowerCase();
  if (!_isNeteaseCdnImageHost(host)) return const <String>[];
  return <String>[
    for (final target in _neteaseAlternateHosts(host))
      if (target != host) uri.replace(host: target).toString(),
  ];
}

/// 判定是否为网易云图片域名（`music.126.net` 及 `*.music.126.net`）。
bool isNeteaseImageUrl(String url) {
  final raw = url.trim();
  if (raw.isEmpty) return false;
  final uri = raw.startsWith('//')
      ? Uri.tryParse('https:$raw')
      : Uri.tryParse(raw);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  return host == 'music.126.net' || host.endsWith('.music.126.net');
}

/// 解析封面主 URL 与单次回退原图 URL。
///
/// 仅改写网易云图片域名：升级为 https，并按两档尺寸写入 `param`
/// （缩略图 `300y300`，大图 `640y640`），保留其他查询参数；
/// 回退 URL 为去掉 `param` 后的原图地址，无差异时返回 null。
({String primary, String? fallback}) resolveCoverArtUrls(
  String source, {
  bool preferLarge = false,
}) {
  final raw = source.trim();
  if (!isNeteaseImageUrl(raw)) {
    return (primary: raw, fallback: null);
  }
  final upgraded = raw.startsWith('http://')
      ? 'https://${raw.substring('http://'.length)}'
      : (raw.startsWith('//') ? 'https:$raw' : raw);
  final sizeParam = preferLarge ? '640y640' : '300y300';
  final primary = _rewriteQueryParam(upgraded, 'param', sizeParam);
  final fallback = _rewriteQueryParam(upgraded, 'param', null);
  return (primary: primary, fallback: fallback == primary ? null : fallback);
}

/// 生成封面网络请求的完整候选 URL 列表（按重试顺序去重）。
///
/// 网易云封面依次尝试：主 URL（带尺寸 `param`）→ 同节点去 `param` 原图 →
/// 备用 CDN 节点原图（如 `p1`/`p2` 优先切换 `p3`/`p4`）；
/// 非网易云 URL 仅返回原始主 URL，不附加任何改写或节点回退。
List<String> resolveCoverArtCandidateUrls(
  String source, {
  bool preferLarge = false,
}) {
  final urls = resolveCoverArtUrls(source, preferLarge: preferLarge);
  final isNetease = isNeteaseImageUrl(urls.primary);
  if (!isNetease) {
    return urls.primary.isEmpty ? const <String>[] : <String>[urls.primary];
  }
  final candidates = <String>[urls.primary];
  final fallback = urls.fallback;
  if (fallback != null && fallback.isNotEmpty && fallback != urls.primary) {
    candidates.add(fallback);
  }
  final hostSeed = (fallback != null && fallback.isNotEmpty)
      ? fallback
      : urls.primary;
  for (final alt in _neteaseAlternateHostUrls(hostSeed)) {
    if (!candidates.contains(alt)) {
      candidates.add(alt);
    }
  }
  return candidates;
}

String _rewriteQueryParam(String url, String key, String? value) {
  final hashIndex = url.indexOf('#');
  final fragment = hashIndex >= 0 ? url.substring(hashIndex) : '';
  final body = hashIndex >= 0 ? url.substring(0, hashIndex) : url;
  final queryIndex = body.indexOf('?');
  final base = queryIndex >= 0 ? body.substring(0, queryIndex) : body;
  final query = queryIndex >= 0 ? body.substring(queryIndex + 1) : '';
  final entries = query.isEmpty ? const <String>[] : query.split('&');
  final rebuilt = <String>[];
  var replaced = false;
  for (final entry in entries) {
    if (entry.isEmpty) continue;
    final eqIndex = entry.indexOf('=');
    final name = eqIndex >= 0 ? entry.substring(0, eqIndex) : entry;
    if (name == key) {
      if (value != null && !replaced) {
        rebuilt.add('$key=$value');
        replaced = true;
      }
      continue;
    }
    rebuilt.add(entry);
  }
  if (value != null && !replaced) {
    rebuilt.add('$key=$value');
  }
  final newQuery = rebuilt.join('&');
  return newQuery.isEmpty ? '$base$fragment' : '$base?$newQuery$fragment';
}

bool _mapEquals<K, V>(Map<K, V>? a, Map<K, V>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key) || b[entry.key] != entry.value) {
      return false;
    }
  }
  return true;
}

bool _listEquals<T>(List<T>? a, List<T>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

int _mapHash<K, V>(Map<K, V>? map) {
  if (map == null) return 0;
  return Object.hashAllUnordered(
    map.entries.map((entry) => Object.hash(entry.key, entry.value)),
  );
}

/// 封面高速异步磁盘缓存：
/// - 存于 `${cacheBaseDir}/covers/`（与 Rust `NetCache::clear` / `stats` 同步管理）；
/// - 命中时通过 `ui.ImmutableBuffer.fromFilePath` 零拷贝送解码器，冷启动封面秒出；
/// - 未配置或处于 HTTP Mock 测试环境时自动静默跳过。
class CoverArtDiskCache {
  CoverArtDiskCache._();

  static String? _coversDirPath;
  static bool _dirEnsured = false;
  static int _writesSincePrune = 0;
  static bool _pruning = false;
  static const int _maxFiles = 400;

  static void configure(String cacheBaseDir) {
    final trimmed = cacheBaseDir.trim();
    if (trimmed.isEmpty) return;
    final sep = Platform.pathSeparator;
    final normalized = trimmed.endsWith(sep)
        ? '${trimmed}covers'
        : '$trimmed${sep}covers';
    if (_coversDirPath == normalized) return;
    _coversDirPath = normalized;
    _dirEnsured = false;
  }

  @visibleForTesting
  static void resetForTest() {
    _coversDirPath = null;
    _dirEnsured = false;
    _writesSincePrune = 0;
    _pruning = false;
  }

  static bool get _isEnabled {
    if (_coversDirPath == null) return false;
    var hasDebugMock = false;
    assert(() {
      if (debugNetworkImageHttpClientProvider != null) {
        hasDebugMock = true;
      }
      return true;
    }());
    if (hasDebugMock || HttpOverrides.current != null) return false;
    return true;
  }

  static String _hashUrl(String url) {
    // 64-bit FNV-1a（双 32-bit 拼接避免 Dart web/VM 位宽差异）
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    for (var i = 0; i < url.length; i++) {
      final c = url.codeUnitAt(i);
      h1 ^= c;
      h1 = (h1 * 0x01000193) & 0xFFFFFFFF;
      h2 ^= (c + i) & 0xFF;
      h2 = (h2 * 0x01000193) & 0xFFFFFFFF;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
  }

  static String? _filePathFor(String url) {
    final dir = _coversDirPath;
    if (dir == null || url.isEmpty) return null;
    return '$dir${Platform.pathSeparator}${_hashUrl(url)}.img';
  }

  /// 命中本地磁盘缓存则返回零拷贝解码器，未命中或损坏则返回 null。
  static Future<ui.Codec?> tryDecodeCached(
    String url,
    ImageDecoderCallback decode,
  ) async {
    if (!_isEnabled) return null;
    final path = _filePathFor(url);
    if (path == null) return null;
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      final buffer = await ui.ImmutableBuffer.fromFilePath(path);
      try {
        return await decode(buffer);
      } catch (_) {
        // 损坏缓存文件直接清理并回落网络重拉。
        unawaited(file.delete().catchError((Object _) => file));
        return null;
      }
    } catch (_) {
      return null;
    }
  }

  /// 后台原子写入磁盘缓存（不阻塞当前帧解码与渲染）。
  static void writeAsync(String url, Uint8List bytes) {
    if (!_isEnabled || bytes.isEmpty || bytes.length > 4 * 1024 * 1024) return;
    final dirPath = _coversDirPath;
    final path = _filePathFor(url);
    if (dirPath == null || path == null) return;
    unawaited(() async {
      try {
        if (!_dirEnsured) {
          await Directory(dirPath).create(recursive: true);
          _dirEnsured = true;
        }
        final tmp = File('$path.tmp.${DateTime.now().microsecondsSinceEpoch}');
        await tmp.writeAsBytes(bytes, flush: false);
        try {
          await tmp.rename(path);
        } catch (_) {
          // Windows 目标文件存在时兜底覆盖
          try {
            await File(path).writeAsBytes(bytes, flush: false);
          } catch (_) {}
          try {
            if (await tmp.exists()) await tmp.delete();
          } catch (_) {}
        }
        _writesSincePrune++;
        if (_writesSincePrune >= 64) {
          _writesSincePrune = 0;
          _pruneInBackground(dirPath);
        }
      } catch (_) {}
    }());
  }

  static void _pruneInBackground(String dirPath) {
    if (_pruning) return;
    _pruning = true;
    unawaited(() async {
      try {
        final dir = Directory(dirPath);
        if (!await dir.exists()) return;
        final entries = <({File file, DateTime modified})>[];
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File) continue;
          try {
            final stat = await entity.stat();
            entries.add((file: entity, modified: stat.modified));
          } catch (_) {}
        }
        if (entries.length <= _maxFiles) return;
        entries.sort((a, b) => a.modified.compareTo(b.modified));
        final toDelete = entries.length - (_maxFiles * 3 ~/ 4);
        for (var i = 0; i < toDelete; i++) {
          try {
            await entries[i].file.delete();
          } catch (_) {}
        }
      } catch (_) {
      } finally {
        _pruning = false;
      }
    }());
  }
}

/// 封面专用网络图片提供器。
///
/// 与 Flutter 默认 `NetworkImage` 的差异：
/// 1. 使用 `request.headers.set(name, value)` 覆盖底层请求头。`dart:io`
///    `HttpClient` 默认为每个请求预置 `User-Agent: Dart/<ver> (dart:io)`，
///    默认 `NetworkImage` 调用 `headers.add` 会把浏览器 UA 拼接到 Dart UA 之后，
///    仍被网易云 CDN (`ua_acl.access`) 拒绝并返回 403；
/// 2. 校验 HTTP 200 与非图片 `Content-Type`（如 HTML/XML 错误页），任一候选失败时
///    自动按 [fallbackUrls] 顺序重试下一个 CDN 节点（如 `p1`/`p2 → p3`/`p4`）。
@immutable
class CoverNetworkImage extends ImageProvider<CoverNetworkImage> {
  const CoverNetworkImage(
    this.url, {
    this.scale = 1.0,
    this.headers,
    this.fallbackUrls = const <String>[],
  });

  final String url;
  final double scale;
  final Map<String, String>? headers;
  final List<String> fallbackUrls;

  static final HttpClient _sharedHttpClient = HttpClient()
    ..autoUncompress = false;

  @override
  Future<CoverNetworkImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<CoverNetworkImage>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    CoverNetworkImage key,
    ImageDecoderCallback decode,
  ) {
    final chunkEvents = StreamController<ImageChunkEvent>();
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, chunkEvents, decode: decode),
      chunkEvents: chunkEvents.stream,
      scale: key.scale,
      debugLabel: key.url,
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Cover image provider', this),
        DiagnosticsProperty<CoverNetworkImage>('Cover image key', key),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    CoverNetworkImage key,
    StreamController<ImageChunkEvent> chunkEvents, {
    required ImageDecoderCallback decode,
  }) async {
    final candidateUrls = <String>[
      key.url,
      for (final fallback in key.fallbackUrls)
        if (fallback.isNotEmpty && fallback != key.url) fallback,
    ];
    Object? lastError;
    StackTrace? lastStack;
    try {
      // 优先命中高速本地磁盘缓存（零网络 RTT，零拷贝送解码器）
      final cachedCodec = await CoverArtDiskCache.tryDecodeCached(
        key.url,
        decode,
      );
      if (cachedCodec != null) {
        return cachedCodec;
      }
      for (final candidate in candidateUrls) {
        try {
          return await _loadCandidate(
            candidate,
            cacheKeyUrl: key.url,
            headers: key.headers,
            chunkEvents: chunkEvents,
            decode: decode,
          );
        } catch (error, stack) {
          lastError = error;
          lastStack = stack;
        }
      }
      Error.throwWithStackTrace(
        lastError ?? Exception('No cover image candidates for ${key.url}'),
        lastStack ?? StackTrace.current,
      );
    } catch (_) {
      // 确保失败后立即从 ImageCache 移除，避免后续重试被旧失败态阻塞。
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
      rethrow;
    } finally {
      unawaited(
        chunkEvents.close().catchError((Object error, StackTrace stack) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stack,
              library: 'cover_art',
              context: ErrorDescription(
                'while closing chunkEvents stream in CoverNetworkImage.load',
              ),
            ),
          );
        }),
      );
    }
  }

  Future<ui.Codec> _loadCandidate(
    String candidateUrl, {
    required String cacheKeyUrl,
    Map<String, String>? headers,
    required StreamController<ImageChunkEvent> chunkEvents,
    required ImageDecoderCallback decode,
  }) async {
    final resolved = Uri.base.resolve(candidateUrl);
    HttpClient? debugClient;
    assert(() {
      if (debugNetworkImageHttpClientProvider != null) {
        debugClient = debugNetworkImageHttpClientProvider!();
      }
      return true;
    }());
    final createdTempClient =
        debugClient == null && HttpOverrides.current != null;
    final client = debugClient ??
        (createdTempClient
            ? (HttpClient()..autoUncompress = false)
            : _sharedHttpClient);

    try {
      final request = await client.getUrl(resolved);
      headers?.forEach((String name, String value) {
        // 必须用 set 而非 add：dart:io 默认预置 User-Agent: Dart/... (dart:io)，
        // add 会追加形成逗号列表并触发网易云 CDN ua_acl.access 403。
        request.headers.set(name, value);
      });
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw NetworkImageLoadException(
          statusCode: response.statusCode,
          uri: resolved,
        );
      }
      if (_isNonImageContentType(response)) {
        await response.drain<void>();
        throw Exception(
          'CoverNetworkImage received non-image response for $resolved',
        );
      }

      final Uint8List bytes = await consolidateHttpClientResponseBytes(
        response,
        onBytesReceived: (int cumulative, int? total) {
          if (!chunkEvents.isClosed) {
            chunkEvents.add(
              ImageChunkEvent(
                cumulativeBytesLoaded: cumulative,
                expectedTotalBytes: total,
              ),
            );
          }
        },
      );
      if (bytes.lengthInBytes == 0) {
        throw Exception('CoverNetworkImage is an empty file: $resolved');
      }
      CoverArtDiskCache.writeAsync(cacheKeyUrl, bytes);
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } finally {
      if (createdTempClient) {
        try {
          client.close(force: true);
        } catch (_) {
          // 兼容未实现 close() 的自定义测试 HttpClient。
        }
      }
    }
  }

  bool _isNonImageContentType(HttpClientResponse response) {
    try {
      final contentType = response.headers.contentType;
      if (contentType == null) return false;
      final mime = contentType.mimeType.toLowerCase();
      if (mime.isEmpty) return false;
      if (mime.startsWith('image/')) return false;
      if (mime == 'application/octet-stream' ||
          mime == 'binary/octet-stream') {
        return false;
      }
      return true;
    } catch (_) {
      // 部分测试替身未实现 response.headers。
      return false;
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other.runtimeType == runtimeType &&
        other is CoverNetworkImage &&
        other.url == url &&
        other.scale == scale &&
        _mapEquals(other.headers, headers) &&
        _listEquals(other.fallbackUrls, fallbackUrls);
  }

  @override
  int get hashCode => Object.hash(
    url,
    scale,
    _mapHash(headers),
    Object.hashAll(fallbackUrls),
  );

  @override
  String toString() =>
      '${objectRuntimeType(this, 'CoverNetworkImage')}("$url", scale: ${scale.toStringAsFixed(1)}, fallbackCount: ${fallbackUrls.length}, headers: $headers)';
}

/// 根据原始封面地址构造统一的 [CoverNetworkImage]（含候选节点回退与网易云请求头）。
CoverNetworkImage buildCoverNetworkImage(
  String source, {
  bool preferLarge = false,
}) {
  final candidates = resolveCoverArtCandidateUrls(
    source,
    preferLarge: preferLarge,
  );
  if (candidates.isEmpty) {
    return const CoverNetworkImage('');
  }
  final primary = candidates.first;
  final fallbacks = candidates.length > 1
      ? List<String>.unmodifiable(candidates.skip(1))
      : const <String>[];
  return CoverNetworkImage(
    primary,
    headers: neteaseImageHeadersFor(primary),
    fallbackUrls: fallbacks,
  );
}

/// 统一封面解码缓存档位：缩略图 300px（匹配网易云 `300y300`）与大图 640px（匹配 `640y640`）。
///
/// 同一封面在首页卡片、悬浮播放栏、全屏封面、顶部曲目条与氛围背景间共享同一缓存键，
/// 避免各组件按 `size * dpr` 生成 64/126/138/378/930 等不同 `ResizeImage` 尺寸
/// 导致同一 URL 重复下载与解码。
const int kCoverArtThumbCachePx = 300;
const int kCoverArtLargeCachePx = 640;

/// 是否使用大图档（显式 [preferLarge] 或逻辑尺寸 >= 200）。
bool coverArtPrefersLarge({
  required double logicalSize,
  bool preferLarge = false,
}) {
  return preferLarge || logicalSize >= 200;
}

/// 解析统一后的封面解码缓存像素档位。
int coverArtCacheBucketPx({
  required double logicalSize,
  bool preferLarge = false,
}) {
  return coverArtPrefersLarge(logicalSize: logicalSize, preferLarge: preferLarge)
      ? kCoverArtLargeCachePx
      : kCoverArtThumbCachePx;
}

/// 构建跨组件共享缓存键的封面 [ImageProvider]：
/// 网络 URL 使用带候选节点回退与网易云请求头的 [CoverNetworkImage]，
/// 本地文件使用 [FileImage]，并统一收敛到 [kCoverArtThumbCachePx] /
/// [kCoverArtLargeCachePx] 两档 [ResizeImage] 缓存键。
ImageProvider buildCoverArtImageProvider(
  String source, {
  required double logicalSize,
  bool preferLarge = false,
}) {
  final raw = source.trim();
  final large = coverArtPrefersLarge(
    logicalSize: logicalSize,
    preferLarge: preferLarge,
  );
  final bucket = large ? kCoverArtLargeCachePx : kCoverArtThumbCachePx;
  final primary = resolveCoverArtUrls(raw, preferLarge: large).primary;
  final isNetwork =
      primary.startsWith('http://') || primary.startsWith('https://');
  if (isNetwork) {
    return ResizeImage.resizeIfNeeded(
      bucket,
      bucket,
      buildCoverNetworkImage(raw, preferLarge: large),
    );
  }
  return ResizeImage.resizeIfNeeded(
    bucket,
    bucket,
    FileImage(File(raw)),
  );
}

/// 统一圆角封面组件：兼容网络 URL 与本地文件绝对路径，失败/缺失时展示克制音符占位。
class CoverArt extends StatefulWidget {
  const CoverArt({
    super.key,
    required this.source,
    required this.size,
    this.borderRadius = 10,
    this.placeholderIcon = Icons.music_note_rounded,
    this.showBorder = true,
    this.heroTag,
    this.preferLarge = false,
    this.retryToken = 0,
  });

  final String? source;
  final double size;
  final double borderRadius;
  final IconData placeholderIcon;
  final bool showBorder;
  final Object? heroTag;

  /// 是否优先大图档（全屏封面等大尺寸场景）；`size >= 200` 也会自动使用大图档。
  final bool preferLarge;

  /// 外部刷新代数：变更时自动清理失败缓存并重试当前封面请求。
  final int retryToken;

  @override
  State<CoverArt> createState() => _CoverArtState();
}

class _CoverArtState extends State<CoverArt> {
  int _requestGeneration = 0;
  bool _lockedPlaceholder = false;
  bool _lockScheduled = false;
  ImageProvider? _activeProvider;

  bool get _large => coverArtPrefersLarge(
    logicalSize: widget.size,
    preferLarge: widget.preferLarge,
  );

  static String? _normalizedSource(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  @override
  void didUpdateWidget(covariant CoverArt oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sourceChanged =
        _normalizedSource(oldWidget.source) != _normalizedSource(widget.source);
    final largeChanged =
        coverArtPrefersLarge(
          logicalSize: oldWidget.size,
          preferLarge: oldWidget.preferLarge,
        ) !=
        _large;
    final retryChanged = oldWidget.retryToken != widget.retryToken;
    if (sourceChanged || largeChanged || retryChanged) {
      if (retryChanged && _lockedPlaceholder && _activeProvider != null) {
        _activeProvider!.evict();
      }
      _resetRequestState();
    }
  }

  void _resetRequestState() {
    _requestGeneration++;
    _lockedPlaceholder = false;
    _lockScheduled = false;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;

    Widget inner = _buildImage(palette);
    inner = ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            inner,
            if (widget.showBorder)
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(widget.borderRadius),
                    border: Border.all(color: palette.borderSubtle, width: 0.8),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (widget.heroTag != null) {
      return Hero(tag: widget.heroTag!, child: inner);
    }
    return inner;
  }

  Widget _placeholder(SlimPalette palette) {
    return _PlaceholderBox(
      palette: palette,
      icon: widget.placeholderIcon,
      size: widget.size,
    );
  }

  void _handleImageError({required int generation}) {
    if (generation != _requestGeneration || _lockedPlaceholder) return;
    if (_lockScheduled) return;
    _lockScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _requestGeneration) return;
      _lockScheduled = false;
      setState(() {
        _lockedPlaceholder = true;
      });
    });
  }

  Widget _buildFrame(
    BuildContext context,
    SlimPalette palette,
    Widget child,
    int? frame,
    bool wasSynchronouslyLoaded,
  ) {
    if (wasSynchronouslyLoaded) {
      return child;
    }
    if (frame == null) {
      return ColoredBox(color: palette.surfaceRaised);
    }
    if (SlimMotion.reducedMotion(context)) {
      return child;
    }
    return DecoratedBox(
      decoration: BoxDecoration(color: palette.surfaceRaised),
      child: _FirstFrameFadeIn(child: child),
    );
  }

  Widget _buildImage(SlimPalette palette) {
    final raw = widget.source?.trim();
    if (raw == null || raw.isEmpty) {
      _activeProvider = null;
      return _placeholder(palette);
    }

    final cachePx = coverArtCacheBucketPx(
      logicalSize: widget.size,
      preferLarge: _large,
    );
    final primary = resolveCoverArtUrls(raw, preferLarge: _large).primary;
    final isNetwork =
        primary.startsWith('http://') || primary.startsWith('https://');
    if (!isNetwork) {
      _activeProvider = null;
      if (raw.startsWith('content://')) {
        return _placeholder(palette);
      }

      final file = File(raw);
      return Image.file(
        file,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.cover,
        cacheWidth: cachePx,
        cacheHeight: cachePx,
        filterQuality: FilterQuality.medium,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
            _buildFrame(context, palette, child, frame, wasSynchronouslyLoaded),
        errorBuilder: (_, _, _) => _placeholder(palette),
      );
    }

    if (_lockedPlaceholder) {
      return _placeholder(palette);
    }

    final provider = buildCoverArtImageProvider(
      raw,
      logicalSize: widget.size,
      preferLarge: _large,
    );
    _activeProvider = provider;
    final generation = _requestGeneration;
    return Image(
      image: provider,
      key: ValueKey<String>('$generation-$raw-$_large'),
      width: widget.size,
      height: widget.size,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
          _buildFrame(context, palette, child, frame, wasSynchronouslyLoaded),
      errorBuilder: (_, _, _) {
        _handleImageError(generation: generation);
        return _placeholder(palette);
      },
    );
  }
}

/// 封面首帧异步解码完成时平滑淡入（缓存命中路径不经过此组件，零闪烁）。
class _FirstFrameFadeIn extends StatefulWidget {
  const _FirstFrameFadeIn({required this.child});

  final Widget child;

  @override
  State<_FirstFrameFadeIn> createState() => _FirstFrameFadeInState();
}

class _FirstFrameFadeInState extends State<_FirstFrameFadeIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _opacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: SlimMotion.imageFade,
    )..forward();
    _opacity = CurvedAnimation(
      parent: _controller,
      curve: SlimMotion.easeOut,
    );
  }

  @override
  void dispose() {
    _opacity.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: widget.child,
    );
  }
}

class _PlaceholderBox extends StatelessWidget {
  const _PlaceholderBox({
    required this.palette,
    required this.icon,
    required this.size,
  });

  final SlimPalette palette;
  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(color: palette.surfaceRaised),
      child: Center(
        child: Icon(
          icon,
          size: (size * 0.36).clamp(16.0, 48.0),
          color: palette.textTertiary,
        ),
      ),
    );
  }
}
