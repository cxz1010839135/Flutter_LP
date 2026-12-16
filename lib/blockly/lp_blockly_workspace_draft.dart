import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/robot_paths.dart';

/// 单个自动缓存档。
class LpBlocklyDraftEntry {
  const LpBlocklyDraftEntry({
    required this.file,
    required this.modified,
    required this.bytes,
  });

  final File file;
  final DateTime modified;
  final int bytes;

  String get name => p.basename(file.path);
}

/// Blockly 工作区自动缓存档（仅手动恢复，不自动弹窗）。
///
/// 编程页每 10 秒把工作区 XML 发给宿主；内容有变化且距上一档超过
/// [minWriteInterval] 时，在 `config/server/~drafts/` 下写一个新档，
/// 最多保留 [maxEntries] 档，超出后删除最旧的（一条条慢慢覆盖）。
/// 另外每天在 `~drafts/daily/` 下按日期覆盖一份当天最后的存档，
/// 不参与 [maxEntries] 覆盖、清空缓存时保留。
class LpBlocklyWorkspaceDraft {
  LpBlocklyWorkspaceDraft._();

  static const String folderName = '~drafts';

  /// 每日存档子目录（在缓存目录下），文件名为 `daily_年月日.xml`。
  static const String dailyFolderName = 'daily';

  /// 旧版单文件草稿，启动时迁移为新目录中的一档。
  static const String legacyFileName = '~workspace_draft.xml';

  /// 最多保留的缓存档数。
  static const int maxEntries = 20;

  /// 相邻两档的最小写盘间隔：最快每 3 分钟一档，
  /// 20 档约覆盖最近 1 小时，避免每 10 秒一档把历史挤掉。
  static const Duration minWriteInterval = Duration(minutes: 3);

  /// 最近一次写入/恢复的工作区内容，用于跳过无变化的重复写盘。
  static String? _lastWritten;

  /// 最近一次真正写盘的时间，用于节流（一条条慢慢覆盖）。
  static DateTime? _lastWriteAt;

  /// 最近一次写入当日存档的内容，用于避免每 10 秒重复覆盖同一内容。
  static String? _lastDailyXml;

  static Future<Directory> _dir() async {
    final serverDir = await RobotPaths.serverDir();
    return Directory(p.join(serverDir, folderName));
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  static String _dateStamp(DateTime t) =>
      '${t.year}${_two(t.month)}${_two(t.day)}';

  /// 写一个新缓存档；内容与最近一次相同、或距上一档不足
  /// [minWriteInterval] 时跳过（返回是否真正写入）。
  ///
  /// 每日存档不受节流限制：内容有变化就覆盖当天的存档文件。
  static Future<bool> write(String xml) async {
    if (xml.isEmpty) return false;
    if (_lastWritten == null) {
      final latest = await list();
      if (latest.isNotEmpty) {
        _lastWritten = await readEntry(latest.first);
      }
    }

    final now = DateTime.now();
    await _writeDailyArchive(xml, now);
    if (_lastWritten == xml) return false;

    final lastWriteAt = _lastWriteAt;
    if (lastWriteAt != null && now.difference(lastWriteAt) < minWriteInterval) {
      return false;
    }

    final dir = await _dir();
    await dir.create(recursive: true);
    final stamp =
        '${_dateStamp(now)}'
        '_${_two(now.hour)}${_two(now.minute)}${_two(now.second)}'
        '_${now.millisecond.toString().padLeft(3, '0')}';
    final file = File(p.join(dir.path, 'draft_$stamp.xml'));
    await file.writeAsString(xml, flush: true);
    _lastWritten = xml;
    _lastWriteAt = now;
    await _prune();
    return true;
  }

  /// 覆盖当天的每日存档 `~drafts/daily/daily_年月日.xml`；
  /// 与上次写入的当日存档内容相同则跳过。
  static Future<void> _writeDailyArchive(String xml, DateTime now) async {
    if (xml == _lastDailyXml) return;
    try {
      final dir = await _dir();
      final dailyDir = Directory(p.join(dir.path, dailyFolderName));
      await dailyDir.create(recursive: true);
      final file = File(p.join(dailyDir.path, 'daily_${_dateStamp(now)}.xml'));
      await file.writeAsString(xml, flush: true);
      _lastDailyXml = xml;
    } on FileSystemException {
      // 每日存档失败不影响缓存主流程
    }
  }

  /// 超出 [maxEntries] 时删除最旧的档。
  static Future<void> _prune() async {
    final entries = await list();
    if (entries.length <= maxEntries) return;
    for (final entry in entries.sublist(maxEntries)) {
      try {
        await entry.file.delete();
      } on FileSystemException {
        // 删除失败不影响主流程
      }
    }
  }

  /// 缓存档列表，按修改时间倒序（最新在前）。
  static Future<List<LpBlocklyDraftEntry>> list() async {
    try {
      final dir = await _dir();
      if (!await dir.exists()) return const [];
      final entries = <LpBlocklyDraftEntry>[];
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        if (!p.basename(entity.path).toLowerCase().endsWith('.xml')) continue;
        try {
          final stat = await entity.stat();
          entries.add(
            LpBlocklyDraftEntry(
              file: entity,
              modified: stat.modified,
              bytes: stat.size,
            ),
          );
        } on FileSystemException {
          // 刚好被覆盖/删除的文件跳过
        }
      }
      entries.sort((a, b) => b.modified.compareTo(a.modified));
      return entries;
    } on FileSystemException {
      return const [];
    }
  }

  static Future<String?> readEntry(LpBlocklyDraftEntry entry) async {
    try {
      final text = await entry.file.readAsString();
      return text.isEmpty ? null : text;
    } on FileSystemException {
      return null;
    }
  }

  /// 手动恢复后调用：记住当前工作区内容并重置节流起点，
  /// 避免恢复后立刻又写一档重复内容。
  static void noteContent(String xml) {
    _lastWritten = xml;
    _lastWriteAt = DateTime.now();
  }

  /// 清空可恢复的自动缓存档；`daily/` 下的每日存档保留。
  static Future<void> clearAll() async {
    _lastWritten = null;
    _lastWriteAt = null;
    try {
      final dir = await _dir();
      if (!await dir.exists()) return;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = p.basename(entity.path).toLowerCase();
        if (!name.endsWith('.xml')) continue;
        try {
          await entity.delete();
        } on FileSystemException {
          // 单个档删除失败继续清理其它
        }
      }
    } on FileSystemException {
      // 清理失败不影响主流程
    }
  }

  /// 旧版单文件草稿（~workspace_draft.xml）迁移为一个缓存档后删除。
  static Future<void> migrateLegacy() async {
    try {
      final serverDir = await RobotPaths.serverDir();
      final legacy = File(p.join(serverDir, legacyFileName));
      if (!await legacy.exists()) return;
      final text = await legacy.readAsString();
      if (text.isNotEmpty) {
        await write(text);
      }
      await legacy.delete();
    } on FileSystemException {
      // 迁移失败保留旧文件，不影响编程
    }
  }
}
