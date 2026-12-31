import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/library/library_query.dart';

Track makeTrack({
  String id = 'local:/music/song.mp3',
  TrackSource source = TrackSource.local,
  String title = 'Song',
  List<String> artists = const ['Artist'],
  String album = 'Album',
  int durationMs = 180000,
  String? cover,
  String? path = '/music/song.mp3',
  int? ncmId,
  String? albumArtist,
  int? trackNo,
  int? discNo,
  int? year,
  String? genre,
  int? addedMs,
}) {
  return Track(
    id: id,
    source: source,
    title: title,
    artists: artists,
    album: album,
    durationMs: durationMs,
    cover: cover,
    path: path,
    ncmId: ncmId,
    albumArtist: albumArtist,
    trackNo: trackNo,
    discNo: discNo,
    year: year,
    genre: genre,
    addedMs: addedMs,
  );
}

LocalTrack makeLocal(
  Track track, {
  String searchKey = '',
  String sortKey = '',
  List<String> artistKeys = const [],
}) {
  return LocalTrack.fromTrack(
    track,
    searchKey: searchKey,
    sortKey: sortKey,
    artistKeys: artistKeys,
  );
}

void main() {
  group('domain models', () {
    test('QrKey loginUrl 与相等性', () {
      const qr = QrKey(key: 'abc123', svg: '<svg></svg>');
      const same = QrKey(key: 'abc123', svg: '<svg></svg>');
      const other = QrKey(key: 'xyz', svg: '<svg></svg>');
      expect(qr.loginUrl, 'https://music.163.com/login?codekey=abc123');
      expect(qr, same);
      expect(qr.hashCode, same.hashCode);
      expect(qr == other, isFalse);
      expect(qr.toString(), contains('abc123'));
    });

    test('组合式 LocalTrack 相等性、哈希与不可变列表', () {
      final track = makeTrack();
      final keys = <String>['yishu'];
      final a = LocalTrack.fromTrack(
        track,
        searchKey: 'song artist album',
        sortKey: 'song',
        artistKeys: keys,
      );
      final b = LocalTrack.fromTrack(
        makeTrack(),
        searchKey: 'song artist album',
        sortKey: 'song',
        artistKeys: const ['yishu'],
      );
      keys.add('mutated');

      expect(a.track, track);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a.artistKeys, ['yishu']);
      expect(() => a.artistKeys.add('x'), throwsUnsupportedError);

      expect(
        a == LocalTrack.fromTrack(
          track,
          searchKey: 'changed',
          sortKey: 'song',
          artistKeys: const ['yishu'],
        ),
        isFalse,
      );
      expect(
        a == LocalTrack.fromTrack(
          track,
          searchKey: 'song artist album',
          sortKey: 'changed',
          artistKeys: const ['yishu'],
        ),
        isFalse,
      );
      expect(
        a == LocalTrack.fromTrack(
          track,
          searchKey: 'song artist album',
          sortKey: 'song',
          artistKeys: const ['other'],
        ),
        isFalse,
      );

      // Track 自身相等性不受 LocalTrack 派生字段影响。
      expect(track, makeTrack());
      expect(track == track.copyWith(title: 'Other'), isFalse);
    });

    test('Playlist / LocalPlaylist / CacheStats 相等性', () {
      const p1 = Playlist(
        id: 1,
        name: '我喜欢的音乐',
        cover: 'cover.jpg',
        trackCount: 2,
        isLiked: true,
        owned: true,
        subscribed: false,
        creatorId: 42,
      );
      const p2 = Playlist(
        id: 1,
        name: '我喜欢的音乐',
        cover: 'cover.jpg',
        trackCount: 2,
        isLiked: true,
        owned: false,
        subscribed: false,
        creatorId: 42,
      );
      expect(p1, sameAsPlaylist(p1));
      expect(p1 == p2, isFalse);
      expect(p1.toString(), contains('我喜欢的音乐'));

      final t1 = makeTrack(id: 'a');
      final t2 = makeTrack(id: 'a');
      final lp1 = LocalPlaylist(
        id: 'lp1',
        name: '通勤',
        tracks: [t1],
        updatedAt: 100,
      );
      final lp2 = LocalPlaylist(
        id: 'lp1',
        name: '通勤',
        tracks: [t2],
        updatedAt: 100,
      );
      expect(lp1, lp2);
      expect(lp1.hashCode, lp2.hashCode);
      expect(() => lp1.tracks.add(t2), throwsUnsupportedError);
      expect(
        lp1 ==
            LocalPlaylist(
              id: 'lp1',
              name: '通勤',
              tracks: [t2],
              updatedAt: 101,
            ),
        isFalse,
      );

      const s1 = CacheStats(
        totalBytes: 100,
        metaBytes: 20,
        audioBytes: 80,
        audioFiles: 3,
      );
      const s2 = CacheStats(
        totalBytes: 100,
        metaBytes: 20,
        audioBytes: 80,
        audioFiles: 3,
      );
      expect(s1, s2);
      expect(s1.hashCode, s2.hashCode);
      expect(s1 == CacheStats(
        totalBytes: 100,
        metaBytes: 20,
        audioBytes: 81,
        audioFiles: 3,
      ), isFalse);
      expect(s1.toString(), contains('audioFiles: 3'));
    });

    test('CacheHit 对列表数据做结构相等比较', () {
      const p = Playlist(
        id: 1,
        name: '歌单',
        trackCount: 1,
        isLiked: false,
        owned: true,
        subscribed: false,
        creatorId: 1,
      );
      const hit1 = CacheHit<List<Playlist>>(
        data: [p],
        fromCache: true,
        ageSecs: 30,
      );
      const hit2 = CacheHit<List<Playlist>>(
        data: [
          Playlist(
            id: 1,
            name: '歌单',
            trackCount: 1,
            isLiked: false,
            owned: true,
            subscribed: false,
            creatorId: 1,
          ),
        ],
        fromCache: true,
        ageSecs: 30,
      );
      expect(hit1, hit2);
      expect(hit1.hashCode, hit2.hashCode);
      expect(
        hit1 ==
            const CacheHit<List<Playlist>>(
              data: [p],
              fromCache: false,
              ageSecs: 30,
            ),
        isFalse,
      );
      expect(
        hit1 ==
            const CacheHit<List<Playlist>>(
              data: [],
              fromCache: true,
              ageSecs: 30,
            ),
        isFalse,
      );
      expect(hit1.toString(), contains('fromCache: true'));
    });
  });

  group('normalizeSearch 与筛选', () {
    test('normalizeSearch 全角转半角、转小写、首尾修剪并保留词间空白', () {
      expect(normalizeSearch('  Ｈｅｌｌｏ　Ｗｏｒｌｄ  '), 'hello world');
      expect(normalizeSearch('\u3000周杰伦　晴天\u3000'), '周杰伦 晴天');
      expect(normalizeSearch('ＡＢＣ！＃'), 'abc!#');
    });

    test('filterByQuery 多关键词 AND 与空白查询', () {
      final items = ['alpha beta', 'alpha gamma', 'beta gamma'];
      expect(
        filterByQuery(items, 'ALPHA  gamma', (item) => item),
        ['alpha gamma'],
      );
      expect(
        filterByQuery(items, '\u3000beta　gamma\u3000', (item) => item),
        ['beta gamma'],
      );
      expect(filterByQuery(items, '   ', (item) => item), items);
    });

    test('filterTracks 按标题/艺人/专辑匹配', () {
      final sunny = makeTrack(
        id: '1',
        title: '晴天',
        artists: const ['周杰伦'],
        album: '叶惠美',
      );
      final hello = makeTrack(
        id: '2',
        title: 'Hello World',
        artists: const ['Adele'],
        album: '25',
      );
      final tracks = [sunny, hello];
      expect(filterTracks(tracks, '周杰伦 晴天'), [sunny]);
      expect(filterTracks(tracks, '叶惠美　周杰伦'), [sunny]);
      expect(filterTracks(tracks, 'ＨＥＬＬＯ adele'), [hello]);
      expect(filterTracks(tracks, '周杰伦 adele'), isEmpty);
    });

    test('filterLocalTracks 优先 searchKey（拼音/首字母）并支持空值回退', () {
      final pinyin = makeLocal(
        makeTrack(
          id: '1',
          title: '晴天',
          artists: const ['周杰伦'],
          album: '叶惠美',
        ),
        searchKey: 'qingtian qt zhoujielun zjl yehuimei yhm',
      );
      final fallback = makeLocal(
        makeTrack(
          id: '2',
          title: 'Hello World',
          artists: const ['Adele'],
          album: '25',
        ),
        searchKey: '',
      );
      final blankFallback = makeLocal(
        makeTrack(
          id: '3',
          title: '夜曲',
          artists: const ['周杰伦'],
          album: '十一月的萧邦',
        ),
        searchKey: '   ',
      );
      final tracks = [pinyin, fallback, blankFallback];

      expect(filterLocalTracks(tracks, 'qt zjl'), [pinyin]);
      expect(filterLocalTracks(tracks, 'YHM'), [pinyin]);
      // searchKey 优先：标题里的“晴天”未写入 searchKey 时不命中。
      final keyOnly = makeLocal(
        makeTrack(id: '4', title: 'Moonlight', artists: const ['X']),
        searchKey: 'yueguang yg',
      );
      expect(filterLocalTracks([keyOnly], 'moonlight'), isEmpty);
      expect(filterLocalTracks([keyOnly], 'yg'), [keyOnly]);

      // 空或空白 searchKey 回退到归一化标题/艺人/专辑。
      expect(filterLocalTracks(tracks, 'ＨＥＬＬＯ adele'), [fallback]);
      expect(filterLocalTracks(tracks, '夜曲 周杰伦'), [blankFallback]);
    });
  });

  group('路径工具', () {
    test('Unix 路径（含末尾斜杠）', () {
      expect(localDirOf('/music/Album A/song.mp3'), '/music/Album A');
      expect(localBaseName('/music/Album A/song.mp3'), 'song.mp3');
      expect(localBaseName('/music/Album A/'), 'Album A');
      expect(localDirOf('/music/Album A/'), '/music');
      expect(localBaseName('/music/Album A'), 'Album A');
      expect(localDirOf('/music/Album A'), '/music');
    });

    test('Windows 路径（反斜杠与末尾斜杠）', () {
      expect(
        localDirOf(r'C:\Music\Album A\song.mp3'),
        r'C:\Music\Album A',
      );
      expect(localBaseName(r'C:\Music\Album A\song.mp3'), 'song.mp3');
      expect(localBaseName('C:\\Music\\Album A\\'), 'Album A');
      expect(localDirOf('C:\\Music\\Album A\\'), r'C:\Music');
      expect(localBaseName(r'C:\Music'), 'Music');
      expect(localDirOf(r'C:\Music'), 'C:\\');
      expect(localDirOf('C:\\'), 'C:\\');
      expect(localBaseName('C:\\'), '');
    });

    test('content:// 安全返回与非法/空路径', () {
      const uri = 'content://media/external/audio/media/123';
      expect(localDirOf(uri), 'content://media/external/audio/media');
      expect(localBaseName(uri), '123');
      expect(localDirOf('content://'), 'content://');
      expect(localBaseName('content://'), '');
      expect(localDirOf(''), '');
      expect(localBaseName(''), '');
      expect(localBaseName('song.mp3'), 'song.mp3');
      expect(localDirOf('song.mp3'), '');
    });
  });

  group('groupLocalTracks', () {
    test('album 分组：key/名称/未知回退/首个非空封面与组内不可变', () {
      final t0 = makeLocal(
        makeTrack(
          id: '0',
          title: 'A',
          artists: const ['周杰伦'],
          album: '叶惠美',
          cover: '',
          path: '/m/a.mp3',
        ),
        artistKeys: const ['周杰伦'],
      );
      final t1 = makeLocal(
        makeTrack(
          id: '1',
          title: 'B',
          artists: const ['周杰伦'],
          album: '叶惠美',
          cover: 'cover-a.jpg',
          path: '/m/b.mp3',
        ),
        artistKeys: const ['周杰伦'],
      );
      final t2 = makeLocal(
        makeTrack(
          id: '2',
          title: 'C',
          artists: const ['林俊杰'],
          album: '曹操',
          cover: 'cover-b.jpg',
          path: '/m/c.mp3',
        ),
        artistKeys: const ['林俊杰'],
      );
      final unknown = makeLocal(
        makeTrack(
          id: '3',
          title: 'D',
          artists: const [],
          album: '',
          path: '/m/d.mp3',
        ),
      );

      final groups = groupLocalTracks([t0, t1, t2, unknown], LocalGrouping.album);
      final byKey = {for (final g in groups) g.key: g};

      final ye = byKey['周杰伦\u0001叶惠美']!;
      expect(ye.name, '叶惠美');
      expect(ye.sub, '周杰伦');
      expect(ye.cover, 'cover-a.jpg');
      expect(ye.tracks, [t0, t1]);
      expect(() => ye.tracks.add(t2), throwsUnsupportedError);

      final cao = byKey['林俊杰\u0001曹操']!;
      expect(cao.name, '曹操');
      expect(cao.sub, '林俊杰');
      expect(cao.cover, 'cover-b.jpg');

      final unknownGroup = byKey['\u0001']!;
      expect(unknownGroup.name, '未知专辑');
      expect(unknownGroup.sub, '未知歌手');
      expect(unknownGroup.cover, isNull);
      expect(unknownGroup.tracks, [unknown]);

      // 按归一化组名排序：叶惠美(U+53F6) < 曹操(U+66F9) < 未知专辑? 实际比较在下方单独校验。
      expect(groups.first.name, '叶惠美');
      expect(groups.map((g) => g.name).toSet(), {'叶惠美', '曹操', '未知专辑'});
    });

    test('album 分组使用 albumArtist 优先并保留 artistKeys 主键', () {
      final t = makeLocal(
        makeTrack(
          id: '1',
          title: 'A',
          artists: const ['周杰伦'],
          albumArtist: '群星',
          album: '精选',
        ),
        artistKeys: const ['周杰伦'],
      );
      final groups = groupLocalTracks([t], LocalGrouping.album);
      expect(groups.single.key, '周杰伦\u0001精选');
      expect(groups.single.sub, '群星');
      expect(groups.single.name, '精选');
    });

    test('artist 分组按 artistKeys 合并繁简别名并处理未知艺人', () {
      final t1 = makeLocal(
        makeTrack(
          id: '1',
          title: 'A',
          artists: const ['周杰倫'],
        ),
        artistKeys: const ['周杰伦'],
      );
      final t2 = makeLocal(
        makeTrack(
          id: '2',
          title: 'B',
          artists: const ['周杰伦'],
        ),
        artistKeys: const ['周杰伦'],
      );
      final t3 = makeLocal(
        makeTrack(
          id: '3',
          title: 'C',
          artists: const ['周杰伦', '费玉清'],
        ),
        artistKeys: const ['周杰伦', '费玉清'],
      );
      final unknown = makeLocal(
        makeTrack(
          id: '4',
          title: 'D',
          artists: const [],
        ),
      );
      final fallbackKey = makeLocal(
        makeTrack(
          id: '5',
          title: 'E',
          artists: const ['A', 'B'],
        ),
        artistKeys: const ['a'],
      );

      final groups = groupLocalTracks(
        [t1, t2, t3, unknown, fallbackKey],
        LocalGrouping.artist,
      );
      final byKey = {for (final g in groups) g.key: g};

      expect(byKey['周杰伦']!.tracks, [t1, t2, t3]);
      expect(byKey['周杰伦']!.name, '周杰倫');
      expect(byKey['周杰伦']!.sub, '');
      expect(byKey['费玉清']!.tracks, [t3]);
      expect(byKey['费玉清']!.name, '费玉清');
      expect(byKey['']!.name, '未知歌手');
      expect(byKey['']!.sub, '');
      expect(byKey['']!.tracks, [unknown]);
      expect(byKey['a']!.tracks, [fallbackKey]);
      expect(byKey['B']!.tracks, [fallbackKey]);

      // 同名组按 key 兜底，全部组按归一化 name 排序。
      final sortedNames = groups.map((g) => normalizeSearch(g.name)).toList();
      expect(sortedNames, orderedEquals([...sortedNames]..sort()));
    });

    test('folder 分组兼容 Windows/Unix 路径、末尾斜杠与同名 key 兜底', () {
      final win = makeLocal(
        makeTrack(
          id: '1',
          title: 'W',
          path: r'C:\Music\Album A\song.mp3',
        ),
      );
      final unix = makeLocal(
        makeTrack(
          id: '2',
          title: 'U',
          path: '/music/Album B/song.flac',
        ),
      );
      final groups = groupLocalTracks([win, unix], LocalGrouping.folder);
      final byKey = {for (final g in groups) g.key: g};
      expect(byKey[r'C:\Music\Album A']!.name, 'Album A');
      expect(byKey[r'C:\Music\Album A']!.sub, r'C:\Music\Album A');
      expect(byKey[r'C:\Music\Album A']!.tracks, [win]);
      expect(byKey['/music/Album B']!.name, 'Album B');
      expect(byKey['/music/Album B']!.sub, '/music/Album B');
      expect(groups.map((g) => g.name), ['Album A', 'Album B']);

      // folderOf 返回带末尾斜杠的目录，且同名组按 key 兜底。
      final a = makeLocal(makeTrack(id: '3', title: 'A', path: '/x/dup.mp3'));
      final b = makeLocal(makeTrack(id: '4', title: 'B', path: '/y/dup.mp3'));
      final custom = groupLocalTracks(
        [b, a],
        LocalGrouping.folder,
        folderOf: (lt) => lt.track.id == '3' ? '/y/Same/' : '/x/Same',
      );
      expect(custom.map((g) => g.key), ['/x/Same', '/y/Same/']);
      expect(custom.map((g) => g.name), ['Same', 'Same']);
      expect(custom.first.tracks, [b]);
      expect(custom.last.tracks, [a]);
      expect(
        groupLocalTracks(
          [a],
          LocalGrouping.folder,
          folderOf: (_) => 'C:\\Music\\Trailing\\',
        ).single.name,
        'Trailing',
      );
    });
  });

  group('sortLocalTracks', () {
    late List<LocalTrack> source;

    setUp(() {
      source = [
        makeLocal(
          makeTrack(
            id: 'a',
            title: 'Beta',
            artists: const ['Zed'],
            album: 'Album B',
            durationMs: 300,
            addedMs: 100,
            discNo: 2,
            trackNo: 2,
            path: '/m/a.mp3',
          ),
          sortKey: 'beta',
          artistKeys: const ['zed'],
        ),
        makeLocal(
          makeTrack(
            id: 'b',
            title: 'Alpha',
            artists: const ['Amy'],
            album: 'album a',
            durationMs: 100,
            addedMs: 300,
            discNo: 1,
            trackNo: 2,
            path: '/m/b.mp3',
          ),
          sortKey: 'alpha',
          artistKeys: const ['amy'],
        ),
        makeLocal(
          makeTrack(
            id: 'c',
            title: 'Gamma',
            artists: const ['Amy'],
            album: 'Album A',
            durationMs: 200,
            addedMs: null,
            discNo: 1,
            trackNo: 1,
            path: '/m/c.mp3',
          ),
          sortKey: 'gamma',
          artistKeys: const ['amy'],
        ),
        makeLocal(
          makeTrack(
            id: 'd',
            title: 'Delta',
            artists: const ['Zed'],
            album: 'Album A',
            durationMs: 200,
            addedMs: 200,
            discNo: 2,
            trackNo: 1,
            path: '/m/d.mp3',
          ),
          sortKey: 'delta',
          artistKeys: const ['zed'],
        ),
      ];
    });

    List<String> ids(List<LocalTrack> list) =>
        list.map((lt) => lt.track.id).toList();

    test('smart（普通）按 sortKey，返回新列表且不改输入', () {
      final originalIds = ids(source);
      final sorted = sortLocalTracks(source, LocalSort.smart);
      expect(ids(sorted), ['b', 'a', 'd', 'c']);
      expect(ids(source), originalIds);
      expect(identical(sorted, source), isFalse);
    });

    test('smart（专辑详情）按 discNo/trackNo 再 sortKey', () {
      final sorted = sortLocalTracks(
        source,
        LocalSort.smart,
        inAlbumDetail: true,
      );
      expect(ids(sorted), ['c', 'b', 'd', 'a']);
    });

    test('title 按 sortKey，相同按 track.title', () {
      expect(ids(sortLocalTracks(source, LocalSort.title)), [
        'b',
        'a',
        'd',
        'c',
      ]);
      final zulu = makeLocal(
        makeTrack(id: 'z', title: 'Zulu', path: '/m/z.mp3'),
        sortKey: 'same',
      );
      final alpha = makeLocal(
        makeTrack(id: 'x', title: 'Alpha', path: '/m/x.mp3'),
        sortKey: 'same',
      );
      expect(
        ids(sortLocalTracks([zulu, alpha], LocalSort.title)),
        ['x', 'z'],
      );
    });

    test('artist 按首个 artistKeys 归一化回退再 sortKey', () {
      expect(ids(sortLocalTracks(source, LocalSort.artist)), [
        'b',
        'c',
        'a',
        'd',
      ]);
      final noKeys = makeLocal(
        makeTrack(id: '1', title: 'One', artists: const ['Zed'], path: '/1'),
        sortKey: 'same',
      );
      final noKeys2 = makeLocal(
        makeTrack(id: '2', title: 'Two', artists: const ['amy'], path: '/2'),
        sortKey: 'same',
      );
      expect(
        ids(sortLocalTracks([noKeys, noKeys2], LocalSort.artist)),
        ['2', '1'],
      );
    });

    test('album 按归一化 album → discNo/trackNo → sortKey', () {
      expect(ids(sortLocalTracks(source, LocalSort.album)), [
        'c',
        'b',
        'd',
        'a',
      ]);
    });

    test('duration 按 durationMs 升序', () {
      expect(ids(sortLocalTracks(source, LocalSort.duration)), [
        'b',
        'c',
        'd',
        'a',
      ]);
    });

    test('added 按 addedMs 降序（空值按 0）', () {
      expect(ids(sortLocalTracks(source, LocalSort.added)), [
        'b',
        'd',
        'a',
        'c',
      ]);
    });
  });
}

Playlist sameAsPlaylist(Playlist p) {
  return Playlist(
    id: p.id,
    name: p.name,
    cover: p.cover,
    trackCount: p.trackCount,
    isLiked: p.isLiked,
    owned: p.owned,
    subscribed: p.subscribed,
    creatorId: p.creatorId,
  );
}
