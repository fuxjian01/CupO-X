import 'dart:convert';

import '../models/vod_item.dart';
import '../storage/storage_service.dart';

/// 追剧订阅条目。
///
/// 一条订阅 = 一个剧名 + 之前看到的最新集号 + 对应的网盘目录。
/// 扫描时只转存「比 [lastEpisode] 更新」的集，避免重复入库。
class SubscribeEntry {
  const SubscribeEntry({
    required this.id,
    required this.showName,
    required this.categoryLabel,
    this.lastEpisode = 0,
    this.lastFileNames = const <String>[],
    this.enabled = true,
    this.dirFid = '',
    this.createdAt = 0,
    this.lastCheckedAt = 0,
    this.posterUrl = '',
    this.vodId = '',
    this.siteKey = '',
  });

  final String id;

  /// 剧名，同时是网盘二级目录名。
  final String showName;

  /// 一级目录名（电影/电视剧/动漫/综艺/纪录片/其他）。
  final String categoryLabel;

  /// 已入库的最新集号（解析失败时为 0，此时退化为按文件名比对）。
  final int lastEpisode;

  /// 已入库的文件名快照，用于无集号场景做差集。
  final List<String> lastFileNames;

  final bool enabled;

  /// 网盘里该剧的目录 fid，为空时按 分类/剧名 现场解析。
  final String dirFid;

  final int createdAt;
  final int lastCheckedAt;
  final String posterUrl;

  /// 关联的 VOD 条目（用于详情页跳转），可为空。
  final String vodId;
  final String siteKey;

  SubscribeEntry copyWith({
    int? lastEpisode,
    List<String>? lastFileNames,
    bool? enabled,
    String? dirFid,
    int? lastCheckedAt,
    String? posterUrl,
  }) {
    return SubscribeEntry(
      id: id,
      showName: showName,
      categoryLabel: categoryLabel,
      lastEpisode: lastEpisode ?? this.lastEpisode,
      lastFileNames: lastFileNames ?? this.lastFileNames,
      enabled: enabled ?? this.enabled,
      dirFid: dirFid ?? this.dirFid,
      createdAt: createdAt,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      posterUrl: posterUrl ?? this.posterUrl,
      vodId: vodId,
      siteKey: siteKey,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'show_name': showName,
        'category': categoryLabel,
        'last_episode': lastEpisode,
        'last_files': lastFileNames,
        'enabled': enabled,
        'dir_fid': dirFid,
        'created_at': createdAt,
        'last_checked_at': lastCheckedAt,
        'poster': posterUrl,
        'vod_id': vodId,
        'site_key': siteKey,
      };

  static SubscribeEntry fromJson(Map<dynamic, dynamic> json) {
    final files = json['last_files'];
    return SubscribeEntry(
      id: (json['id'] ?? '').toString(),
      showName: (json['show_name'] ?? '').toString(),
      categoryLabel: (json['category'] ?? '其他').toString(),
      lastEpisode: (json['last_episode'] as num?)?.toInt() ?? 0,
      lastFileNames: files is List
          ? files.map((e) => e.toString()).toList()
          : const <String>[],
      enabled: json['enabled'] != false,
      dirFid: (json['dir_fid'] ?? '').toString(),
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
      lastCheckedAt: (json['last_checked_at'] as num?)?.toInt() ?? 0,
      posterUrl: (json['poster'] ?? '').toString(),
      vodId: (json['vod_id'] ?? '').toString(),
      siteKey: (json['site_key'] ?? '').toString(),
    );
  }

  VodItem toVodItem() => VodItem(
        id: vodId.isEmpty ? id : vodId,
        siteKey: siteKey,
        siteName: '',
        title: showName,
        posterUrl: posterUrl,
        remarks: lastEpisode > 0 ? '更至第 $lastEpisode 集' : '',
        typeName: categoryLabel,
      );
}

/// 一次查新结果。
class SubscribeCheckResult {
  const SubscribeCheckResult({
    required this.entry,
    this.newEpisodes = const <String>[],
    this.savedFids = const <String>[],
    this.error = '',
    this.skipped = false,
  });

  final SubscribeEntry entry;
  final List<String> newEpisodes;
  final List<String> savedFids;
  final String error;

  /// true 表示本次未执行（未启用 / 未登录 / 目录不存在）。
  final bool skipped;

  bool get hasNew => newEpisodes.isNotEmpty;
  bool get ok => error.isEmpty;
}

/// 追剧订阅的本地持久化 + 集号比对逻辑。
///
/// 存 shared_preferences 单键 JSON，避免引入新依赖（现有工程只有
/// shared_preferences / path_provider，加后台任务库会牵动 Android
/// 清单与权限，第一版先不做）。
class SubscribeStore {
  SubscribeStore(this._storage);

  final StorageService _storage;

  static const String prefsKey = 'cupox.subscriptions_json';

  /// 读全部订阅。
  List<SubscribeEntry> load() {
    if (!_storage.isInitialized) return const <SubscribeEntry>[];
    final raw = _storage.readRawString(prefsKey);
    if (raw.isEmpty) return const <SubscribeEntry>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <SubscribeEntry>[];
      return decoded
          .whereType<Map>()
          .map(SubscribeEntry.fromJson)
          .where((e) => e.id.isNotEmpty && e.showName.isNotEmpty)
          .toList();
    } catch (_) {
      return const <SubscribeEntry>[];
    }
  }

  /// 整体覆盖写入。
  Future<void> saveAll(List<SubscribeEntry> entries) async {
    final payload = jsonEncode(entries.map((e) => e.toJson()).toList());
    await _storage.writeRawString(prefsKey, payload);
  }

  /// 新增或按 id 覆盖。
  Future<void> upsert(SubscribeEntry entry) async {
    final list = load();
    final idx = list.indexWhere((e) => e.id == entry.id);
    if (idx >= 0) {
      list[idx] = entry;
    } else {
      list.insert(0, entry);
    }
    await saveAll(list);
  }

  /// 按 id 删除。
  Future<void> remove(String id) async {
    final list = load()..removeWhere((e) => e.id == id);
    await saveAll(list);
  }

  /// 打开/关闭。
  Future<void> setEnabled(String id, bool enabled) async {
    final list = load();
    final idx = list.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    list[idx] = list[idx].copyWith(enabled: enabled);
    await saveAll(list);
  }

  /// 生成稳定的订阅 id：`剧名#分类` 的简单哈希，避免重复订阅同一部剧。
  static String makeId(String showName, String categoryLabel) {
    final s = '$showName#$categoryLabel';
    var hash = 0x811c9dc5;
    for (final c in s.codeUnits) {
      hash ^= c;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}

/// 集号解析。
class EpisodeParser {
  static final RegExp _sxxexx = RegExp(
    r'[Ss](\d{1,2})\s*[Ee](\d{1,4})',
  );
  static final RegExp _epKey = RegExp(
    r'(?:EP?|Episode)\s*[._-]?\s*(\d{1,4})',
    caseSensitive: false,
  );
  static final RegExp _chnEpisode = RegExp(
    r'第\s*([0-9一二三四五六七八九十百零两]+)\s*[集话話期]',
  );
  static final RegExp _bracketNum = RegExp(r'\[\s*(\d{1,4})\s*(?:v\d)?\s*\]');
  static final RegExp _dashNum = RegExp(r'[-_.]\s*(\d{1,4})\s*(?:[vEe]|\.|$)');

  /// 从文件名解析集号；解析不到返回 0。
  static int parse(String fileName) {
    final n = fileName;
    final m1 = _sxxexx.firstMatch(n);
    if (m1 != null) {
      final ep = int.tryParse(m1.group(2) ?? '') ?? 0;
      if (ep > 0) return ep;
    }
    final m2 = _chnEpisode.firstMatch(n);
    if (m2 != null) {
      final ep = chineseToInt(m2.group(1) ?? '');
      if (ep > 0) return ep;
    }
    final m3 = _epKey.firstMatch(n);
    if (m3 != null) {
      final ep = int.tryParse(m3.group(1) ?? '') ?? 0;
      if (ep > 0) return ep;
    }
    final m4 = _bracketNum.firstMatch(n);
    if (m4 != null) {
      final ep = int.tryParse(m4.group(1) ?? '') ?? 0;
      if (ep > 0 && ep < 2000) return ep;
    }
    final m5 = _dashNum.firstMatch(n);
    if (m5 != null) {
      final ep = int.tryParse(m5.group(1) ?? '') ?? 0;
      if (ep > 0 && ep < 2000) return ep;
    }
    return 0;
  }

  /// 中文数字转 int（支持到 999）。
  static int chineseToInt(String s) {
    const digits = <String, int>{
      '零': 0, '一': 1, '二': 2, '两': 2, '三': 3, '四': 4,
      '五': 5, '六': 6, '七': 7, '八': 8, '九': 9,
    };
    if (s.isEmpty) return 0;
    // 直接是阿拉伯数字
    final direct = int.tryParse(s);
    if (direct != null) return direct;
    var total = 0;
    var section = 0;
    var num = 0;
    for (final ch in s.split('')) {
      if (digits.containsKey(ch)) {
        num = digits[ch]!;
      } else if (ch == '十') {
        section += (num == 0 ? 1 : num) * 10;
        num = 0;
      } else if (ch == '百') {
        section += (num == 0 ? 1 : num) * 100;
        num = 0;
      } else if (ch == '千') {
        section += (num == 0 ? 1 : num) * 1000;
        num = 0;
      }
    }
    total = section + num;
    return total;
  }
}

/// 从「当前网盘目录里的文件」对比订阅记录，得出新增集。
class SubscribeDiff {
  /// 返回需要转存的文件名列表。
  ///
  /// 判定规则：
  /// 1. 有集号的文件：集号 > [lastEpisode] 才算新；
  /// 2. 无集号的文件：不在 [lastFileNames] 里才算新；
  /// 3. [lastEpisode] 为 0 且 [lastFileNames] 为空（首次订阅）：
  ///    全部视为新，由调用方决定是否「只入库不标记」。
  static List<String> newFiles({
    required List<String> remoteNames,
    required int lastEpisode,
    required List<String> lastFileNames,
  }) {
    final known = lastFileNames.toSet();
    final knownEps = <int>{
      for (final f in lastFileNames)
        if (EpisodeParser.parse(f) > 0) EpisodeParser.parse(f),
    };
    final out = <String>[];
    for (final name in remoteNames) {
      final ep = EpisodeParser.parse(name);
      if (ep > 0) {
        final baseline = lastEpisode > knownEps.reduce((a, b) => a > b ? a : b)
            ? lastEpisode
            : (knownEps.isEmpty ? lastEpisode : knownEps.reduce((a, b) => a > b ? a : b));
        if (ep > baseline) out.add(name);
      } else if (!known.contains(name)) {
        out.add(name);
      }
    }
    out.sort((a, b) {
      final ea = EpisodeParser.parse(a);
      final eb = EpisodeParser.parse(b);
      if (ea != eb) return ea.compareTo(eb);
      return a.compareTo(b);
    });
    return out;
  }

  /// 计算入库后应记录的新状态。
  static ({int lastEpisode, List<String> lastFileNames}) nextState({
    required int lastEpisode,
    required List<String> lastFileNames,
    required List<String> remoteNames,
  }) {
    var maxEp = lastEpisode;
    final names = <String>{...lastFileNames};
    for (final n in remoteNames) {
      final ep = EpisodeParser.parse(n);
      if (ep > maxEp) maxEp = ep;
      names.add(n);
    }
    // 只保留最近 400 条文件名快照，避免 shared_preferences 膨胀。
    final list = names.toList();
    final trimmed = list.length > 400 ? list.sublist(list.length - 400) : list;
    return (lastEpisode: maxEp, lastFileNames: trimmed);
  }
}
