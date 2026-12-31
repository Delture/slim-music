import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/diagnostics/play_log_service.dart';

import '../library/support/fake_library_core_api.dart';

void main() {
  test('普通事件按防抖批量落盘，期间不重复写入', () {
    fakeAsync((async) {
      final fake = FakeLibraryCoreApi();
      final service = PlayLogService(
        core: fake,
        flushDebounce: const Duration(milliseconds: 100),
      );

      service.log('load', {'id': 1});
      service.log('play', {'id': 2});
      expect(fake.appendPlayLogCalls, isEmpty);

      async.elapse(const Duration(milliseconds: 99));
      async.flushMicrotasks();
      expect(fake.appendPlayLogCalls, isEmpty);

      async.elapse(const Duration(milliseconds: 1));
      async.flushMicrotasks();
      expect(fake.appendPlayLogCalls.length, 1);
      expect(fake.appendPlayLogCalls.single, contains('load'));
      expect(fake.appendPlayLogCalls.single, contains('play'));
      expect(fake.playLog, contains('"id":1'));
      expect(fake.playLog, contains('"id":2'));

      async.elapse(const Duration(seconds: 1));
      async.flushMicrotasks();
      expect(fake.appendPlayLogCalls.length, 1);
    });
  });

  test('fail/error/stall 事件立即刷盘并带走待写队列', () {
    fakeAsync((async) {
      final fake = FakeLibraryCoreApi();
      final service = PlayLogService(
        core: fake,
        flushDebounce: const Duration(milliseconds: 500),
      );

      service.log('load', {'step': 1});
      service.log('media_error', {'code': 7});
      async.flushMicrotasks();

      expect(fake.appendPlayLogCalls.length, 1);
      expect(fake.appendPlayLogCalls.single, contains('load'));
      expect(fake.appendPlayLogCalls.single, contains('media_error'));

      service.log('load_fail', {'why': 'decode'});
      async.flushMicrotasks();
      expect(fake.appendPlayLogCalls.length, 2);

      service.log('buffer_stall', {'ms': 4000});
      async.flushMicrotasks();
      expect(fake.appendPlayLogCalls.length, 3);

      async.elapse(const Duration(seconds: 1));
      async.flushMicrotasks();
      expect(fake.appendPlayLogCalls.length, 3);
    });
  });

  test('写入失败吞掉异常绝不影响调用方', () async {
    final fake = FakeLibraryCoreApi()
      ..onAppendPlayLog = (_) async => throw const CoreException('disk full');
    final service = PlayLogService(core: fake);
    service.log('load', {'id': 1});

    await expectLater(service.flush(), completes);
    expect(fake.appendPlayLogCalls.length, 1);

    service.log('advance', {'id': 2});
    await expectLater(service.flush(), completes);
    expect(fake.appendPlayLogCalls.length, 2);
    await service.dispose();
  });

  test('脱敏 URL 与 cookie 字段，单行并适度截断', () async {
    final fake = FakeLibraryCoreApi();
    final service = PlayLogService(core: fake);

    service.log('load_url', {
      'url': 'https://m7.music.126.net/song.mp3?token=SECRET_TOKEN',
      'nested': {
        'audio': 'http://cdn.example.com/a.flac?sig=SECRET_SIG',
        'token': 'keep-safe',
      },
      'cookie': 'MUSIC_U=COOKIE_SECRET; os=pc',
      'COOKIES': ['a=b'],
      'message': 'line1\nline2',
      'count': 3,
    });
    await service.flush();

    final text = fake.playLog;
    expect(text, contains('load_url'));
    expect(text, contains('[url]'));
    expect(text, isNot(contains('https://')));
    expect(text, isNot(contains('http://')));
    expect(text, isNot(contains('SECRET_TOKEN')));
    expect(text, isNot(contains('SECRET_SIG')));
    expect(text, isNot(contains('COOKIE_SECRET')));
    expect(text, isNot(contains('MUSIC_U')));
    expect(text, isNot(contains('COOKIES')));
    expect(text, contains('"count":3'));
    expect(text.split('\n').where((line) => line.isNotEmpty).length, 1);

    service.log('long_blob', {'blob': 'x' * 2000});
    await service.flush();
    final line = fake.playLog.trimRight().split('\n').last;
    expect(line.length, lessThanOrEqualTo(800));
    expect(line, endsWith('...'));
    await service.dispose();
  });

  test('自由文本脱敏过滤 MUSIC_U= 与 Cookie: 凭据片段', () async {
    final fake = FakeLibraryCoreApi();
    final service = PlayLogService(core: fake);

    service.log('url_fail', {
      'err': 'request failed Cookie: MUSIC_U=COOKIE_SECRET; os=pc',
      'message': 'retry with MUSIC_U=ANOTHER_SECRET failed',
      'lower': 'cookie: session=abc; path=/',
    });
    await service.flush();

    final text = fake.playLog;
    expect(text, contains('[redacted]'));
    expect(text, isNot(contains('COOKIE_SECRET')));
    expect(text, isNot(contains('ANOTHER_SECRET')));
    expect(text, isNot(contains('session=abc')));
    expect(text.toLowerCase(), isNot(contains('music_u=')));
    expect(text.toLowerCase(), isNot(contains('cookie:')));
    expect(text, contains('retry with'));
    expect(text, contains('failed'));
    await service.dispose();
  });

  test('环形缓冲只保留最近 maxMemoryLines 行，磁盘为空回退内存', () async {
    final fake = FakeLibraryCoreApi()
      ..onAppendPlayLog = (_) async {
        // 模拟落盘无内容，强制 readText 回退内存缓冲。
      };
    final service = PlayLogService(core: fake, maxMemoryLines: 3);
    for (var i = 1; i <= 5; i++) {
      service.log('event$i', {'index': i});
    }
    await service.flush();

    final text = await service.readText();
    final lines = text.split('\n');
    expect(lines.length, 3);
    expect(text, contains('event3'));
    expect(text, contains('event4'));
    expect(text, contains('event5'));
    expect(text, isNot(contains('event1')));
    expect(text, isNot(contains('event2')));
  });

  test('readText 先刷盘后读磁盘；读取失败回退内存缓冲', () async {
    final fake = FakeLibraryCoreApi();
    final service = PlayLogService(core: fake);
    service.log('first', {'id': 1});

    final diskText = await service.readText();
    expect(fake.appendPlayLogCalls.length, 1);
    expect(fake.readPlayLogCalls, 1);
    expect(diskText, fake.playLog);
    expect(diskText, contains('first'));

    fake.onReadPlayLog = () async => throw const CoreException('read failed');
    final fallback = await service.readText();
    expect(fallback, contains('first'));
    await service.dispose();
  });

  test('clearAll 清空内存与待写队列、取消旧定时器并清磁盘', () {
    fakeAsync((async) {
      final fake = FakeLibraryCoreApi();
      final service = PlayLogService(
        core: fake,
        flushDebounce: const Duration(milliseconds: 100),
      );
      service.log('pending', {'id': 1});
      unawaited(service.clearAll());
      async.flushMicrotasks();

      expect(fake.clearPlayLogCalls, 1);
      expect(fake.playLog, '');

      async.elapse(const Duration(milliseconds: 300));
      async.flushMicrotasks();
      expect(fake.appendPlayLogCalls, isEmpty);

      var text = '';
      unawaited(service.readText().then((value) => text = value));
      async.flushMicrotasks();
      expect(text, '');
      unawaited(service.dispose());
      async.flushMicrotasks();
    });
  });

  test('clearAll 在途旧写入不会落到清空之后，新日志按序追加', () async {
    final fake = FakeLibraryCoreApi();
    final appendGate = Completer<void>();
    var appendCalls = 0;
    fake.onAppendPlayLog = (text) async {
      appendCalls++;
      if (appendCalls == 1) await appendGate.future;
      fake.playLog += text;
    };
    final service = PlayLogService(
      core: fake,
      flushDebounce: const Duration(milliseconds: 50),
    );
    service.log('old_event', {'id': 1});
    final oldFlush = service.flush();
    await Future<void>.delayed(Duration.zero);

    final clearFuture = service.clearAll();
    await Future<void>.delayed(Duration.zero);
    expect(fake.clearPlayLogCalls, 0);

    appendGate.complete();
    await oldFlush;
    await clearFuture;
    expect(fake.playLog, '');

    service.log('new_event', {'id': 2});
    await service.flush();
    expect(fake.playLog, contains('new_event'));
    expect(fake.playLog, isNot(contains('old_event')));
    await service.dispose();
  });

  test('dispose 幂等并尽量完成最后一次刷盘', () async {
    final fake = FakeLibraryCoreApi();
    final service = PlayLogService(core: fake);
    service.log('final_event', {'id': 1});

    await service.dispose();
    await service.dispose();
    expect(fake.appendPlayLogCalls.length, 1);
    expect(fake.playLog, contains('final_event'));

    service.log('after_dispose', {'id': 2});
    await service.flush();
    expect(fake.appendPlayLogCalls.length, 1);
    expect(fake.playLog, isNot(contains('after_dispose')));
  });
}
