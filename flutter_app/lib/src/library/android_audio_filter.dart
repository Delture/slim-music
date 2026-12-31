/// Android 本地音频过滤规则（与 Kotlin AndroidAudioFilter 严格一致）。
const int androidMinAudioDurationMs = 15000;

const Set<String> _blockedDirectorySegments = <String>{
  // 通话与系统录音
  'callrec',
  'callrecord',
  'callrecords',
  'callrecording',
  'callrecordings',
  'phonerecord',
  'phonerecording',
  'phonerecordings',
  'soundrecord',
  'soundrecorder',
  'voicerecord',
  'voicerecorder',
  'voicenotes',
  'recordings',
  'recorder',
  'record',
  // 系统提示音与通讯软件
  'ringtones',
  'notifications',
  'alarms',
  'wechat',
  'micromsg',
  'mobileqq',
  'dingtalk',
  'whatsapp',
  'telegram',
};

const List<String> _voiceExtensions = <String>[
  '.amr',
  '.awb',
  '.3gp',
  '.3gpp',
  '.qcp',
];

/// 判断 MediaStore 音频是否应纳入本地曲库。
///
/// [durationMs] 为 `-1`（或其它负值）表示时长未知，保留；
/// [path] 为 DATA 完整路径（目录段只取父目录），[folder] 为相对目录或文件夹（取全部段）。
bool shouldIncludeAndroidAudio({
  required String displayName,
  required String path,
  String folder = '',
  required int durationMs,
}) {
  if (durationMs >= 0 && durationMs < androidMinAudioDurationMs) return false;
  if (_hasVoiceExtension(displayName) ||
      _hasVoiceExtension(_fileNameOf(path))) {
    return false;
  }
  if (_hasBlockedDirectory(_parentDirectoryOf(path)) ||
      _hasBlockedDirectory(folder)) {
    return false;
  }
  return true;
}

bool _hasVoiceExtension(String name) {
  if (name.isEmpty) return false;
  final lower = name.toLowerCase();
  for (final extension in _voiceExtensions) {
    if (lower.endsWith(extension)) return true;
  }
  return false;
}

bool _hasBlockedDirectory(String rawDirectory) {
  if (rawDirectory.isEmpty) return false;
  final unified = rawDirectory.replaceAll('\\', '/');
  for (final segment in unified.split('/')) {
    if (segment.isEmpty) continue;
    final normalized = _normalizeSegment(segment);
    if (normalized.isNotEmpty &&
        _blockedDirectorySegments.contains(normalized)) {
      return true;
    }
  }
  return false;
}

String _normalizeSegment(String segment) {
  return segment
      .toLowerCase()
      .replaceAll('_', '')
      .replaceAll('-', '')
      .replaceAll(' ', '');
}

String _parentDirectoryOf(String path) {
  if (path.isEmpty) return '';
  final unified = path.replaceAll('\\', '/');
  final slash = unified.lastIndexOf('/');
  return slash < 0 ? '' : unified.substring(0, slash);
}

String _fileNameOf(String path) {
  if (path.isEmpty) return '';
  final unified = path.replaceAll('\\', '/');
  final slash = unified.lastIndexOf('/');
  return slash < 0 ? unified : unified.substring(slash + 1);
}
