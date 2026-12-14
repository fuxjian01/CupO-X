import 'quark_library.dart';

/// 从片名 / 文件名单条推断媒体类型。
///
/// 判定顺序（命中即返回，前者优先）：
/// 1. 显式后缀标记：`S01E02`、`第x集`、`EP12` → 电视剧
/// 2. 关键词：纪录片 / 动漫 / 动画 / 综艺
/// 3. 年份 + 集数密集 → 电视剧；无集号 → 电影
class MediaClassifier {
  static final RegExp _episodePattern = RegExp(
    r'(?:^|[^a-z])s\d{1,2}\s*e\d{1,3}'
    r'|第\s*[0-9一二三四五六七八九十百零]+\s*[集话話]'
    r'|(?:^|[^a-z])ep?\s*\d{1,3}(?:[^a-z]|$)'
    r'|\[\s*\d{1,3}\s*\]'
    r'|-\s*\d{1,3}\s*(?:\.|\s|$)'
    r'|全\s*\d{1,3}\s*集'
    r'|(?:^|[\s._-])\d{1,3}\s*集',
    caseSensitive: false,
  );

  static final RegExp _animeKeys = RegExp(
    r'动漫|动画|番剧|新番|剧场版|OVA|OAD|国漫|日漫|Anime',
    caseSensitive: false,
  );

  static final RegExp _varietyKeys = RegExp(
    r'综艺|真人秀|脱口秀|访谈|选秀|综艺秀|期全集|第\s*\d+\s*期',
    caseSensitive: false,
  );

  static final RegExp _docKeys = RegExp(
    r'纪录片|纪录|Documentary|BBC|国家地理|探索频道|纪实',
    caseSensitive: false,
  );

  static final RegExp _movieKeys = RegExp(
    r'电影|剧场版|蓝光|BluRay|REMUX|WEB-DL|HDR|4K|1080p|2160p',
    caseSensitive: false,
  );

  static final RegExp _yearPattern = RegExp(r'(19|20)\d{2}');

  /// 单个文件名判类型。
  static MediaCategory classifyName(String name) {
    final n = name.trim();
    if (n.isEmpty) return MediaCategory.other;
    if (_docKeys.hasMatch(n)) return MediaCategory.documentary;
    if (_animeKeys.hasMatch(n)) return MediaCategory.anime;
    if (_varietyKeys.hasMatch(n)) return MediaCategory.variety;
    if (_episodePattern.hasMatch(n)) return MediaCategory.tv;
    if (_movieKeys.hasMatch(n)) return MediaCategory.movie;
    return MediaCategory.other;
  }

  /// 一组文件名（同一分享的多个文件）判类型：多数票 + 集号加权。
  static MediaCategory classifyBatch(List<String> names) {
    if (names.isEmpty) return MediaCategory.other;
    final votes = <MediaCategory, int>{};
    for (final n in names) {
      final c = classifyName(n);
      votes[c] = (votes[c] ?? 0) + 1;
    }
    // 集号密度：超过半数文件名带集号，强制判电视剧。
    final withEp = names.where(_episodePattern.hasMatch).length;
    if (withEp * 2 > names.length && names.length > 1) {
      return MediaCategory.tv;
    }
    // 单文件时按文件名判，多文件时多数票。
    var best = MediaCategory.other;
    var bestScore = -1;
    for (final e in votes.entries) {
      // other 权重降一档，避免压过明确的类型。
      final score = e.value * (e.key == MediaCategory.other ? 1 : 2);
      if (score > bestScore) {
        best = e.key;
        bestScore = score;
      }
    }
    return best;
  }

  /// 从文件名/分享标题里提取「剧名」用于建二级目录。
  ///
  /// 策略：优先用调用方传入的分享标题；否则取第一个视频名，
  /// 砍掉集号、年份、分辨率、编码、字幕组等噪声。
  static String extractShowName(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    // 去掉常见扩展名
    s = s.replaceAll(
      RegExp(r'\.(mkv|mp4|ts|mov|avi|flv|m4v|wmv|rmvb|srt|ass)$',
          caseSensitive: false),
      '',
    );
    // 去掉方括号内容（字幕组、画质标记）
    s = s.replaceAll(RegExp(r'[\[【（(][^\]】）)]*[\]】）)]'), ' ');
    // 砍掉集号及其后所有内容
    final epIdx = s.indexOf(_episodePattern);
    if (epIdx > 0) s = s.substring(0, epIdx);
    // 砍掉年份及其后（保留年份前的片名）
    final y = _yearPattern.firstMatch(s);
    if (y != null && y.start > 1) s = s.substring(0, y.start);
    // 去掉分辨率/编码/来源标记
    s = s.replaceAll(
      RegExp(
        r'\b(2160p|1080p|720p|480p|4K|8K|HDR|DV|BluRay|BDRip|WEB-?DL|REMUX|'
        r'HEVC|H\.?264|H\.?265|x264|x265|AAC|DTS|Atmos|国英|国语|粤语|中字|'
        r'特效字幕|内嵌|外挂|原盘|完整版|未删减)\b',
        caseSensitive: false,
      ),
      ' ',
    );
    // 清理分隔符与重复空白
    s = s.replaceAll(RegExp(r'[\._\-–—]'), ' ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (s.isEmpty) return raw.trim();
    return sanitizeFolderName(s);
  }
}
