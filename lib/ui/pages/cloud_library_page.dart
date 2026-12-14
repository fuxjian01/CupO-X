import 'package:material_ui/material_ui.dart';

import '../../core/cloud/quark_library.dart';
import '../../core/storage/storage_service.dart';
import '../theme/cupo_theme.dart';
import '../widgets/poster_card.dart';
import '../widgets/tv_focusable.dart';

/// 我的库（网盘片库）。
///
/// 扫描夸克网盘里 `电影 / 电视剧 / 动漫 / 综艺 / 纪录片 / 其他` 六个一级目录，
/// 把二级目录（剧名/片名）当「一部片」列成海报墙。
///
/// 扫描结果缓存进 shared_preferences，进页面先渲染缓存再静默刷新，
/// 避免每次进页面都等网盘接口。
class CloudLibraryPage extends StatefulWidget {
  const CloudLibraryPage({
    super.key,
    required this.storage,
    this.library = const QuarkLibraryEngineHolder.empty(),
  });

  final StorageService storage;
  final QuarkLibraryEngineHolder library;

  @override
  State<CloudLibraryPage> createState() => _CloudLibraryPageState();
}

/// 轻量包装：把 engine 实例透传，方便测试替换。
class QuarkLibraryEngineHolder {
  const QuarkLibraryEngineHolder.empty() : engine = null;

  const QuarkLibraryEngineHolder(this.engine);

  final QuarkLibraryEngine? engine;
}

class _CloudLibraryPageState extends State<CloudLibraryPage> {
  static const String _cacheKey = 'cupox.cloud_library_cache_v1';

  static const List<MediaCategory> _categories = <MediaCategory>[
    MediaCategory.movie,
    MediaCategory.tv,
    MediaCategory.anime,
    MediaCategory.variety,
    MediaCategory.documentary,
    MediaCategory.other,
  ];

  MediaCategory _category = MediaCategory.movie;
  bool _loading = false;
  String _error = '';
  String _updatedAt = '';

  /// category -> 该分类下的剧名目录列表。
  final Map<MediaCategory, List<CloudLibraryItem>> _items =
      <MediaCategory, List<CloudLibraryItem>>{};

  QuarkLibraryEngine get _engine =>
      widget.library.engine ?? QuarkLibraryEngine();

  @override
  void initState() {
    super.initState();
    _loadCache();
  }

  void _loadCache() {
    final raw = widget.storage.readRawString(_cacheKey);
    if (raw.isEmpty) return;
    try {
      final parsed = CloudLibraryCache.decode(raw);
      if (parsed == null) return;
      setState(() {
        _items
          ..clear()
          ..addAll(parsed.items);
        _updatedAt = parsed.updatedAt;
      });
    } catch (_) {
      // 缓存损坏就忽略，下次刷新会重写。
    }
  }

  Future<void> _refresh() async {
    final cookie = widget.storage.quarkCookie.trim();
    if (cookie.isEmpty) {
      setState(() => _error = '未绑定夸克网盘，请先到设置里扫码或填 Cookie');
      return;
    }
    setState(() {
      _loading = true;
      _error = '';
    });
    final engine = _engine;
    final result = <MediaCategory, List<CloudLibraryItem>>{};
    try {
      for (final cat in _categories) {
        final dirs = await _scanCategory(engine, cookie, cat);
        result[cat] = dirs;
      }
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(result);
        _loading = false;
      });
      await widget.storage.writeRawString(
        _cacheKey,
        CloudLibraryCache(
          items: _items,
          updatedAt: DateTime.now().toString().substring(0, 19),
        ).encode(),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is QuarkLibraryException ? e.message : '扫描失败：$e';
      });
    }
  }

  Future<List<CloudLibraryItem>> _scanCategory(
    QuarkLibraryEngine engine,
    String cookie,
    MediaCategory cat,
  ) async {
    final root = await engine.findDir(cookie, '0', cat.label);
    if (root == null) return const <CloudLibraryItem>[];
    final children = await engine.listDir(cookie, pdirFid: root.fid);
    final out = <CloudLibraryItem>[];
    for (final c in children) {
      if (!c.isDir) continue;
      out.add(
        CloudLibraryItem(
          name: c.name,
          fid: c.fid,
          categoryLabel: cat.label,
          updatedAtMs: c.updatedAtMs,
        ),
      );
    }
    out.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final isWide = CupoBreakpoints.isWide(context);
    final list = _items[_category] ?? const <CloudLibraryItem>[];
    final columns = isWide
        ? (MediaQuery.sizeOf(context).width >= 1240 ? 6 : 5)
        : 3;
    final viewPadding = MediaQuery.paddingOf(context);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        isWide ? 32 : 16,
        20 + viewPadding.top,
        (isWide ? 32 : 16) + viewPadding.right,
        viewPadding.bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '我的库',
                  style: TextStyle(
                    color: CupoColors.textPrimary,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (_updatedAt.isNotEmpty)
                Text(
                  '更新于 $_updatedAt',
                  style: const TextStyle(
                    color: CupoColors.textMuted,
                    fontSize: 11.5,
                  ),
                ),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: _loading ? null : _refresh,
                icon: _loading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 18),
                label: Text(_loading ? '扫描中' : '扫描网盘'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                for (final cat in _categories) ...[
                  CupoFocusPill(
                    key: ValueKey('cloud_lib_seg_${cat.name}'),
                    label: '${cat.label} (${(_items[cat] ?? const []).length})',
                    selected: _category == cat,
                    autoSelectOnFocus: true,
                    fontSize: 13,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    onSelect: () => setState(() => _category = cat),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
          if (_error.isNotEmpty) ...[
            const SizedBox(height: 12),
            Material(
              color: CupoColors.surface,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      size: 18,
                      color: CupoColors.red,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error,
                        style: const TextStyle(
                          color: CupoColors.textSecondary,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Expanded(child: _buildGrid(list, columns, isWide)),
        ],
      ),
    );
  }

  Widget _buildGrid(
    List<CloudLibraryItem> list,
    int columns,
    bool isWide,
  ) {
    if (list.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.video_library_outlined,
              size: 46,
              color: CupoColors.textMuted,
            ),
            const SizedBox(height: 10),
            Text(
              _loading
                  ? '正在扫描夸克网盘…'
                  : '「${_category.label}」目录下还没有内容\n转存入库后这里会自动出现',
              textAlign: TextAlign.center,
              style: const TextStyle(color: CupoColors.textSecondary),
            ),
          ],
        ),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.only(bottom: 32),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 18,
        crossAxisSpacing: isWide ? 16 : 12,
        childAspectRatio: isWide ? 0.54 : 0.48,
      ),
      itemCount: list.length,
      itemBuilder: (_, idx) {
        final item = list[idx];
        return PosterCard(
          title: item.name,
          posterUrl: '',
          remarks: item.categoryLabel,
          siteBadge: '',
          onTap: () => _showItemSheet(item),
          onLongPress: () => _showItemSheet(item),
        );
      },
    );
  }

  void _showItemSheet(CloudLibraryItem item) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: CupoColors.surface,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.name,
                style: const TextStyle(
                  color: CupoColors.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '网盘路径：${item.categoryLabel}/${item.name}',
                style: const TextStyle(
                  color: CupoColors.textMuted,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  FilledButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _openDirDetail(item);
                    },
                    icon: const Icon(Icons.folder_open_rounded, size: 18),
                    label: const Text('查看文件'),
                  ),
                  const SizedBox(width: 10),
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openDirDetail(CloudLibraryItem item) async {
    final cookie = widget.storage.quarkCookie.trim();
    if (cookie.isEmpty) return;
    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _CloudDirDialog(
        engine: _engine,
        cookie: cookie,
        item: item,
      ),
    );
  }
}

/// 我的库条目：一个剧名/片名目录。
class CloudLibraryItem {
  const CloudLibraryItem({
    required this.name,
    required this.fid,
    required this.categoryLabel,
    this.updatedAtMs = 0,
  });

  final String name;
  final String fid;
  final String categoryLabel;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'fid': fid,
        'category': categoryLabel,
        'updated': updatedAtMs,
      };

  static CloudLibraryItem? fromJson(Map<dynamic, dynamic> json) {
    final name = (json['name'] ?? '').toString();
    if (name.isEmpty) return null;
    return CloudLibraryItem(
      name: name,
      fid: (json['fid'] ?? '').toString(),
      categoryLabel: (json['category'] ?? '其他').toString(),
      updatedAtMs: (json['updated'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 我的库缓存编解码（不引入 json 依赖的额外包装）。
class CloudLibraryCache {
  const CloudLibraryCache({required this.items, required this.updatedAt});

  final Map<MediaCategory, List<CloudLibraryItem>> items;
  final String updatedAt;

  String encode() {
    final map = <String, dynamic>{'updated_at': updatedAt, 'data': {}};
    for (final e in items.entries) {
      (map['data'] as Map<String, dynamic>)[e.key.label] =
          e.value.map((i) => i.toJson()).toList();
    }
    return _encodeJson(map);
  }

  static CloudLibraryCache? decode(String raw) {
    final dynamic decoded = _decodeJson(raw);
    if (decoded is! Map) return null;
    final data = decoded['data'];
    if (data is! Map) return null;
    final out = <MediaCategory, List<CloudLibraryItem>>{};
    for (final e in data.entries) {
      final cat = MediaCategory.parse(e.key.toString());
      final list = e.value;
      if (list is! List) continue;
      out[cat] = list
          .whereType<Map>()
          .map(CloudLibraryItem.fromJson)
          .whereType<CloudLibraryItem>()
          .toList();
    }
    return CloudLibraryCache(
      items: out,
      updatedAt: (decoded['updated_at'] ?? '').toString(),
    );
  }
}

/// 目录详情弹窗：列出该剧目录下的具体文件。
class _CloudDirDialog extends StatefulWidget {
  const _CloudDirDialog({
    required this.engine,
    required this.cookie,
    required this.item,
  });

  final QuarkLibraryEngine engine;
  final String cookie;
  final CloudLibraryItem item;

  @override
  State<_CloudDirDialog> createState() => _CloudDirDialogState();
}

class _CloudDirDialogState extends State<_CloudDirDialog> {
  bool _loading = true;
  String _error = '';
  List<QuarkCloudEntry> _files = const <QuarkCloudEntry>[];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await widget.engine.listDir(
        widget.cookie,
        pdirFid: widget.item.fid,
      );
      if (!mounted) return;
      setState(() {
        _files = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is QuarkLibraryException ? e.message : e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: CupoColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 560),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${widget.item.categoryLabel} / ${widget.item.name}',
                style: const TextStyle(
                  color: CupoColors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error.isNotEmpty
                        ? Text(
                            _error,
                            style: const TextStyle(color: CupoColors.red),
                          )
                        : _files.isEmpty
                            ? const Text(
                                '目录为空',
                                style:
                                    TextStyle(color: CupoColors.textSecondary),
                              )
                            : ListView.separated(
                                shrinkWrap: true,
                                itemCount: _files.length,
                                separatorBuilder: (_, _) => const Divider(
                                  height: 1,
                                  color: CupoColors.hairline,
                                ),
                                itemBuilder: (_, i) {
                                  final f = _files[i];
                                  return ListTile(
                                    dense: true,
                                    leading: Icon(
                                      f.isDir
                                          ? Icons.folder_rounded
                                          : Icons.movie_outlined,
                                      size: 18,
                                      color: CupoColors.textSecondary,
                                    ),
                                    title: Text(
                                      f.name,
                                      style: const TextStyle(
                                        color: CupoColors.textPrimary,
                                        fontSize: 13,
                                      ),
                                    ),
                                    subtitle: Text(
                                      f.isDir
                                          ? '目录'
                                          : _humanSize(f.size),
                                      style: const TextStyle(
                                        color: CupoColors.textMuted,
                                        fontSize: 11,
                                      ),
                                    ),
                                  );
                                },
                              ),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('关闭'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _humanSize(int bytes) {
    if (bytes <= 0) return '—';
    const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
    var v = bytes.toDouble();
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
  }
}

// -----------------------------------------------------------------------------
// 极简 JSON 编解码：只处理 Map<String,dynamic> / List / String / num / bool。
// 避免为缓存单独 import dart:convert 造成的类型收窄负担。
// -----------------------------------------------------------------------------
String _encodeJson(Object? v) {
  if (v == null) return 'null';
  if (v is String) {
    final escaped = v
        .replaceAll(r'\', r'\\')
        .replaceAll('"', r'\"')
        .replaceAll('\n', r'\n')
        .replaceAll('\r', r'\r')
        .replaceAll('\t', r'\t');
    return '"$escaped"';
  }
  if (v is num || v is bool) return v.toString();
  if (v is List) {
    return '[${v.map(_encodeJson).join(',')}]';
  }
  if (v is Map) {
    final parts = v.entries
        .map((e) => '${_encodeJson(e.key.toString())}:${_encodeJson(e.value)}')
        .join(',');
    return '{$parts}';
  }
  return _encodeJson(v.toString());
}

Object? _decodeJson(String raw) {
  try {
    return _MiniJsonParser(raw).parse();
  } catch (_) {
    return null;
  }
}

class _MiniJsonParser {
  _MiniJsonParser(this.src);
  final String src;
  int _i = 0;

  Object? parse() {
    _skipWs();
    final v = _value();
    _skipWs();
    return v;
  }

  Object? _value() {
    _skipWs();
    if (_i >= src.length) return null;
    final c = src[_i];
    if (c == '{') return _object();
    if (c == '[') return _array();
    if (c == '"') return _string();
    if (c == 't' && src.startsWith('true', _i)) {
      _i += 4;
      return true;
    }
    if (c == 'f' && src.startsWith('false', _i)) {
      _i += 5;
      return false;
    }
    if (c == 'n' && src.startsWith('null', _i)) {
      _i += 4;
      return null;
    }
    return _number();
  }

  Map<String, Object?> _object() {
    final out = <String, Object?>{};
    _i++; // {
    _skipWs();
    if (_i < src.length && src[_i] == '}') {
      _i++;
      return out;
    }
    while (_i < src.length) {
      _skipWs();
      final key = _string();
      _skipWs();
      if (_i < src.length && src[_i] == ':') _i++;
      out[key] = _value();
      _skipWs();
      if (_i < src.length && src[_i] == ',') {
        _i++;
        continue;
      }
      if (_i < src.length && src[_i] == '}') {
        _i++;
        break;
      }
      break;
    }
    return out;
  }

  List<Object?> _array() {
    final out = <Object?>[];
    _i++; // [
    _skipWs();
    if (_i < src.length && src[_i] == ']') {
      _i++;
      return out;
    }
    while (_i < src.length) {
      out.add(_value());
      _skipWs();
      if (_i < src.length && src[_i] == ',') {
        _i++;
        continue;
      }
      if (_i < src.length && src[_i] == ']') {
        _i++;
        break;
      }
      break;
    }
    return out;
  }

  String _string() {
    final buf = StringBuffer();
    if (_i < src.length && src[_i] == '"') _i++;
    while (_i < src.length) {
      final c = src[_i];
      if (c == '"') {
        _i++;
        break;
      }
      if (c == r'\') {
        _i++;
        if (_i >= src.length) break;
        final n = src[_i];
        switch (n) {
          case 'n':
            buf.write('\n');
            break;
          case 'r':
            buf.write('\r');
            break;
          case 't':
            buf.write('\t');
            break;
          case 'u':
            if (_i + 4 < src.length) {
              final hex = src.substring(_i + 1, _i + 5);
              buf.writeCharCode(int.tryParse(hex, radix: 16) ?? 63);
              _i += 4;
            }
            break;
          default:
            buf.write(n);
        }
        _i++;
        continue;
      }
      buf.write(c);
      _i++;
    }
    return buf.toString();
  }

  num _number() {
    final start = _i;
    while (_i < src.length) {
      final c = src[_i];
      if ((c.codeUnitAt(0) >= 48 && c.codeUnitAt(0) <= 57) ||
          c == '-' ||
          c == '+' ||
          c == '.' ||
          c == 'e' ||
          c == 'E') {
        _i++;
      } else {
        break;
      }
    }
    final s = src.substring(start, _i);
    return num.tryParse(s) ?? 0;
  }

  void _skipWs() {
    while (_i < src.length) {
      final c = src[_i];
      if (c == ' ' || c == '\n' || c == '\r' || c == '\t') {
        _i++;
      } else {
        break;
      }
    }
  }
}
