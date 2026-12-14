import '../utils/title_cleaner.dart';

/// 保存分类。顺序即界面上的展示顺序。
enum SaveCategory {
  movie('电影'),
  tv('电视剧'),
  anime('动漫'),
  variety('综艺'),
  documentary('纪录片');

  const SaveCategory(this.label);

  final String label;
}

/// 一次保存的落点：分类 + 可选剧名夹。
class SaveTarget {
  const SaveTarget({required this.category, this.series});

  final SaveCategory category;

  /// 剧名夹；电影为 null（直接放分类夹）。
  final String? series;

  List<String> get path => <String>[
        category.label,
        if (series != null && series!.isNotEmpty) series!,
      ];

  String get display => '网盘 / ${path.join(' / ')}';

  bool get isSeries => series != null && series!.isNotEmpty;

  SaveTarget copyWith({SaveCategory? category, String? series, bool clearSeries = false}) {
    return SaveTarget(
      category: category ?? this.category,
      series: clearSeries ? null : (series ?? this.series),
    );
  }

  /// 从用户手填的路径（`电视剧/仙逆`）还原，用于「保存前手动改目标」。
  static SaveTarget? fromPath(String raw) {
    final segments = raw
        .split('/')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (segments.isEmpty) return null;
    final category = SaveCategory.values.firstWhere(
      (c) => c.label == segments.first,
      orElse: () => SaveCategory.movie,
    );
    final series = segments.length > 1 ? segments.sublist(1).join('/') : null;
    return SaveTarget(
      category: category,
      series: (series != null && series.isNotEmpty) ? series : null,
    );
  }
}

/// 把「分享名 + 分类提示 + 集数」映射成网盘目标路径。
///
/// 判断顺序：来源分类 → 标题关键词 → 集数特征 → 默认电影。
class SaveTargetResolver {
  static const List<String> _animeWords = [
    '动画', '动漫', '国漫', '番剧', '新番', 'OVA', '剧版动画',
  ];
  static const List<String> _varietyWords = ['综艺', '真人秀', '访谈', '脱口秀', '晚会'];
  static const List<String> _docWords = ['纪录片', '纪实', 'BBC'];
  static const List<String> _tvWords = [
    '电视剧', '连续剧', '美剧', '韩剧', '日剧', '港剧', '台剧',
  ];
  static const List<String> _movieWords = ['电影', '剧场版', '院线', '蓝光原盘'];

  static final RegExp _progressPattern =
      RegExp(r'(更新至\s*\d+|全\s*\d+\s*集|第\s*\d+\s*[集话])');

  static SaveTarget resolve(
    String rawName, {
    String? categoryHint,
    int episodeCount = 0,
  }) {
    final hint = categoryHint ?? '';
    bool hit(List<String> words, String text) =>
        words.any((w) => text.toLowerCase().contains(w.toLowerCase()));

    // 「更新至171集」这类进度说明是连载，即使调用方不知道集数
    final hasProgress = _progressPattern.hasMatch(rawName);
    final effectiveEpisodes = hasProgress && episodeCount < 2 ? 2 : episodeCount;

    final SaveCategory category;
    if (hit(_animeWords, hint)) {
      category = SaveCategory.anime;
    } else if (hit(_varietyWords, hint)) {
      category = SaveCategory.variety;
    } else if (hit(_docWords, hint)) {
      category = SaveCategory.documentary;
    } else if (hit(_tvWords, hint)) {
      category = SaveCategory.tv;
    } else if (hit(_movieWords, hint)) {
      category = SaveCategory.movie;
    } else if (hit(_animeWords, rawName)) {
      category = SaveCategory.anime;
    } else if (hit(_varietyWords, rawName)) {
      category = SaveCategory.variety;
    } else if (hit(_docWords, rawName)) {
      category = SaveCategory.documentary;
    } else if (hit(_tvWords, rawName)) {
      category = SaveCategory.tv;
    } else if (hit(_movieWords, rawName)) {
      category = SaveCategory.movie;
    } else if (effectiveEpisodes >= 2) {
      category = SaveCategory.tv;
    } else {
      category = SaveCategory.movie;
    }

    final cleaned = TitleCleaner.cleanTitle(rawName).trim();
    // 电影不建剧名夹；其余建（连载要持续往里加集）
    final series = category == SaveCategory.movie
        ? null
        : (cleaned.isEmpty ? rawName.trim() : cleaned);
    return SaveTarget(category: category, series: series);
  }
}
