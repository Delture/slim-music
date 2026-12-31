import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/library/android_audio_filter.dart';

bool _include(
  String path, {
  String? displayName,
  String folder = '',
  int durationMs = 180000,
}) {
  final unified = path.replaceAll('\\', '/');
  final slash = unified.lastIndexOf('/');
  final fileName = slash < 0 ? unified : unified.substring(slash + 1);
  return shouldIncludeAndroidAudio(
    displayName: displayName ?? fileName,
    path: path,
    folder: folder,
    durationMs: durationMs,
  );
}

void main() {
  group('路径黑名单过滤', () {
    test('排除各厂商通话录音与系统录音目录', () {
      const blocked = <String>[
        // MIUI
        '/storage/emulated/0/MIUI/sound_recorder/call_rec/2026-12-31.mp3',
        '/storage/emulated/0/MIUI/sound_recorder/2026-12-31.mp3',
        // ColorOS / Realme
        '/storage/emulated/0/Music/Recordings/Call Recordings/2026-12-31.mp3',
        '/storage/emulated/0/Music/Recordings/2026-12-31.mp3',
        // OnePlus
        '/storage/emulated/0/Record/PhoneRecord/2026-12-31.mp3',
        // OriginOS / Vivo
        '/storage/emulated/0/Record/Call/2026-12-31.mp3',
        // HarmonyOS / EMUI
        '/storage/emulated/0/Sounds/CallRecord/2026-12-31.mp3',
        // 原生 Android 系统提示音
        '/storage/emulated/0/Recordings/2026-12-31.mp3',
        '/storage/emulated/0/Ringtones/ring.mp3',
        '/storage/emulated/0/Notifications/ding.mp3',
        '/storage/emulated/0/Alarms/alarm.mp3',
        // 目录段规范化后命中
        '/storage/emulated/0/Sound_Recorder/voice.mp3',
        '/storage/emulated/0/Call-Recordings/voice.mp3',
        '/storage/emulated/0/Call Records/voice.mp3',
        // 反斜杠统一为斜杠
        r'/storage/emulated/0\Ringtones\ring.mp3',
      ];
      for (final path in blocked) {
        expect(_include(path), isFalse, reason: path);
      }
    });

    test('排除微信、QQ、钉钉、WhatsApp、Telegram 目录', () {
      const blocked = <String>[
        '/storage/emulated/0/WeChat/voice.mp3',
        '/storage/emulated/0/Android/data/com.tencent.mm/MicroMsg/voice.mp3',
        '/storage/emulated/0/Tencent/MobileQQ/voice.mp3',
        '/storage/emulated/0/DingTalk/voice.mp3',
        '/storage/emulated/0/WhatsApp/Audio/voice.mp3',
        '/storage/emulated/0/Telegram/Audio/voice.mp3',
      ];
      for (final path in blocked) {
        expect(_include(path), isFalse, reason: path);
      }
    });

    test('folder 参数全部目录段参与过滤', () {
      expect(
        _include('', folder: 'Music/Recordings/Call Recordings/'),
        isFalse,
      );
      expect(_include('', folder: 'Ringtones'), isFalse);
      expect(_include('', folder: 'Music/Warp Records/Album'), isTrue);
      expect(_include('', folder: 'Music/Pop'), isTrue);
    });

    test('不误杀 Records、QQMusic、tencent 与文件名含 record 的合法歌曲', () {
      const allowed = <String>[
        '/storage/emulated/0/Music/Warp Records/Album/01.flac',
        '/storage/emulated/0/Music/Records/01.flac',
        '/storage/emulated/0/Tencent/QQMusic/a.mp3',
        '/storage/emulated/0/qqmusic/song/a.flac',
        '/storage/emulated/0/Tencent/other/a.mp3',
        '/storage/emulated/0/Music/Pop/broken_record.mp3',
        '/storage/emulated/0/Music/Pop/record.mp3',
        '/storage/emulated/0/Music/Record Store/01.mp3',
      ];
      for (final path in allowed) {
        expect(_include(path), isTrue, reason: path);
      }
    });
  });

  group('时长过滤', () {
    const path = '/storage/emulated/0/Music/Artist/a.mp3';

    test('-1 未知时长保留，0/1000/14999 排除，15000 及以上保留', () {
      expect(_include(path, durationMs: -1), isTrue);
      expect(_include(path, durationMs: 0), isFalse);
      expect(_include(path, durationMs: 1000), isFalse);
      expect(_include(path, durationMs: 14999), isFalse);
      expect(_include(path, durationMs: 15000), isTrue);
    });
  });

  group('语音扩展名过滤', () {
    test('排除 amr/awb/3gp/3gpp/qcp，大小写不敏感', () {
      const excluded = <String>[
        '.amr',
        '.AMR',
        '.awb',
        '.3gp',
        '.3gpp',
        '.qcp',
      ];
      for (final extension in excluded) {
        final path = '/storage/emulated/0/Music/voice$extension';
        expect(_include(path), isFalse, reason: path);
      }
    });

    test('保留常见音乐扩展名', () {
      const allowed = <String>[
        '.mp3',
        '.flac',
        '.m4a',
        '.ogg',
        '.opus',
        '.wav',
      ];
      for (final extension in allowed) {
        final path = '/storage/emulated/0/Music/song$extension';
        expect(_include(path), isTrue, reason: path);
      }
    });

    test('displayName 命中语音扩展名时同样排除', () {
      expect(
        shouldIncludeAndroidAudio(
          displayName: 'voice.AMR',
          path: '/storage/emulated/0/Music/no_extension',
          durationMs: 60000,
        ),
        isFalse,
      );
    });
  });
}
