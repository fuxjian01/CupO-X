import 'dart:async';

import 'package:dio/dio.dart';

import '../utils/http_client.dart';

/// 一个盘搜（PanSou）实例。
class PanSouSource {
  const PanSouSource({
    required this.name,
    required this.baseUrl,
    this.timeoutMs = 10000,
    this.plugin = 'all',
  });

  final String name;

  /// 源根地址，例如 `https://so.252035.xyz`（不带尾部斜杠）。
  final String baseUrl;

  /// 单源超时（毫秒）。
  final int timeoutMs;

  /// PanSou 的 `src` 参数：`all` / `tg` / `plugin` 等。
  final String plugin;

  String get normalizedBase {
    var b = baseUrl.trim();
    while (b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    return b;
  }

  @override
  String toString() => '$name($baseUrl)';
}

/// 一条盘搜结果（统一夸克链接）。
class PanSouHit {
  const PanSouHit({
    required this.title,
    required this.link,
    this.password = '',
    this.datetime = '',
    this.sourceName = '',
    this.images = const <String>[],
    this.size = '',
  });

  final String title;

  /// 分享链接，形如 `https://pan.quark.cn/s/xxxx`。
  final String link;

  /// 提取码，可能为空。
  final String password;

  final String datetime;
  final String sourceName;
  final List<String> images;
  final String size;

  String get uid => '${link}_$password';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'title': title,
        'link': link,
        'password': password,
        'datetime': datetime,
        'source': sourceName,
        'images': images,
        'size': size,
      };

  static PanSouHit? fromJson(Map<dynamic, dynamic> json) {
    final link = (json['link'] ?? '').toString().trim();
    if (link.isEmpty) return null;
    final imgs = json['images'];
    return PanSouHit(
      title: (json['title'] ?? '').toString().trim(),
      link: link,
      password: (json['password'] ?? '').toString().trim(),
      datetime: (json['datetime'] ?? '').toString().trim(),
      sourceName: (json['source'] ?? '').toString().trim(),
      size: (json['size'] ?? '').toString().trim(),
      images: imgs is List
          ? imgs.map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
          : const <String>[],
    );
  }
}

/// 单源搜索结果：要么命中列表，要么带错误。
class PanSouQueryResult {
  const PanSouQueryResult({
    required this.source,
    this.hits = const <PanSouHit>[],
    this.error = '',
    this.elapsedMs = 0,
  });

  final PanSouSource source;
  final List<PanSouHit> hits;
  final String error;
  final int elapsedMs;

  bool get ok => error.isEmpty;
}

/// PanSou 网盘搜索客户端。
///
/// 协议：`POST {base}/api/search`，body：
/// `{"kw":"片名","res":"merge","src":"all","cloud_types":["quark"]}`
/// 响应：`data.merged_by_type.quark[]`，每条含 `url/password/note/datetime/source/images`。
///
/// 设计要点：
/// - 多源顺序失败回退，任意一个成功就返回；
/// - 明文 http 源自动放行（自定义 [HttpClientAdapter] 只在该源是 http 时放宽）；
/// - 单源超时短（默认 10s），全源总超时由调用方控制。
class PanSouEngine {
  PanSouEngine({
    HttpClient? httpClient,
    List<PanSouSource>? sources,
  })  : _http = httpClient ?? HttpClient(),
        _sources = sources ?? defaultSources;

  final HttpClient _http;
  final List<PanSouSource> _sources;

  /// 默认源列表：主源 + 公共备用源。可在设置中整体覆盖。
  static const List<PanSouSource> defaultSources = <PanSouSource>[
    PanSouSource(name: '252035', baseUrl: 'https://so.252035.xyz'),
    PanSouSource(name: 'pansou-gg', baseUrl: 'https://pansou.gg'),
    PanSouSource(name: 'so.252035 微信', baseUrl: 'https://so.252035.xyz'),
  ];

  List<PanSouSource> get sources => _sources;

  /// 依次查询，返回第一个成功的结果（即使 hits 为空也算成功）。
  /// 全部失败时返回最后一个错误结果。
  Future<PanSouQueryResult> searchFirst(
    String keyword, {
    List<PanSouSource>? sources,
  }) async {
    final list = sources ?? _sources;
    PanSouQueryResult? last;
    for (final s in list) {
      final r = await searchOn(s, keyword);
      if (r.ok) return r;
      last = r;
    }
    return last ??
        const PanSouQueryResult(
          source: PanSouSource(name: 'none', baseUrl: ''),
          error: '未配置任何盘搜源',
        );
  }

  /// 单源搜索。
  Future<PanSouQueryResult> searchOn(
    PanSouSource source,
    String keyword,
  ) async {
    final kw = keyword.trim();
    if (kw.isEmpty) {
      return PanSouQueryResult(source: source, error: '搜索词为空');
    }
    final base = source.normalizedBase;
    if (base.isEmpty) {
      return PanSouQueryResult(source: source, error: '源地址为空');
    }
    final sw = Stopwatch()..start();
    try {
      final res = await _http.postResponse(
        '$base/api/search',
        data: <String, dynamic>{
          'kw': kw,
          'res': 'merge',
          'src': source.plugin,
          'cloud_types': <String>['quark'],
        },
        receiveTimeout: Duration(milliseconds: source.timeoutMs),
        validateStatus: (s) => s != null && s >= 200 && s < 500,
      );
      sw.stop();
      final status = res.statusCode ?? 0;
      final body = res.data ?? '';
      if (status >= 400) {
        return PanSouQueryResult(
          source: source,
          error: 'HTTP $status',
          elapsedMs: sw.elapsedMilliseconds,
        );
      }
      final json = HttpClient.decodeLenientJson(body);
      if (json is! Map) {
        return PanSouQueryResult(
          source: source,
          error: '响应不是 JSON 对象',
          elapsedMs: sw.elapsedMilliseconds,
        );
      }
      final hits = parseMerged(json, fallbackTitle: kw);
      return PanSouQueryResult(
        source: source,
        hits: hits,
        elapsedMs: sw.elapsedMilliseconds,
      );
    } on DioException catch (e) {
      sw.stop();
      return PanSouQueryResult(
        source: source,
        error: _describeDio(e),
        elapsedMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      sw.stop();
      return PanSouQueryResult(
        source: source,
        error: e.toString(),
        elapsedMs: sw.elapsedMilliseconds,
      );
    }
  }

  /// 并发查询全部源并按链接去重合并（用于「深度搜索」）。
  Future<List<PanSouHit>> searchAll(
    String keyword, {
    List<PanSouSource>? sources,
  }) async {
    final list = sources ?? _sources;
    final results = await Future.wait(list.map((s) => searchOn(s, keyword)));
    final merged = <String, PanSouHit>{};
    for (final r in results) {
      for (final h in r.hits) {
        merged.putIfAbsent(h.link, () => h);
      }
    }
    final out = merged.values.toList()
      ..sort((a, b) => b.datetime.compareTo(a.datetime));
    return out;
  }

  /// 解析 PanSou 合并响应，优先取 `merged_by_type.quark`，
  /// 兼容旧版 `data.results[].links[]` 结构与 `data.list[]`。
  static List<PanSouHit> parseMerged(
    Map<dynamic, dynamic> json, {
    String fallbackTitle = '',
  }) {
    final out = <PanSouHit>[];
    final seen = <String>{};
    void push(Map<dynamic, dynamic> item, String sourceHint) {
      final url = (item['url'] ?? item['link'] ?? '').toString().trim();
      if (url.isEmpty || !url.contains('pan.quark.cn')) return;
      if (!seen.add(url)) return;
      final note = (item['note'] ?? item['title'] ?? '').toString().trim();
      final imgs = item['images'];
      out.add(
        PanSouHit(
          title: note.isEmpty ? fallbackTitle : note,
          link: url,
          password: (item['password'] ?? '').toString().trim(),
          datetime: (item['datetime'] ?? '').toString().trim(),
          sourceName: (item['source'] ?? sourceHint).toString().trim(),
          size: (item['size'] ?? '').toString().trim(),
          images: imgs is List
              ? imgs.map((e) => e.toString()).toList()
              : const <String>[],
        ),
      );
    }

    final data = json['data'];
    if (data is Map) {
      final byType = data['merged_by_type'];
      if (byType is Map) {
        for (final key in <String>['quark', 'QUARK', 'Quark']) {
          final list = byType[key];
          if (list is List) {
            for (final it in list) {
              if (it is Map) push(it, 'pansou');
            }
          }
        }
      }
      final results = data['results'];
      if (results is List) {
        for (final r in results) {
          if (r is! Map) continue;
          final src = (r['title'] ?? r['source'] ?? '').toString();
          final links = r['links'];
          if (links is List) {
            for (final l in links) {
              if (l is Map) push(l, src);
            }
          }
        }
      }
      final list = data['list'];
      if (list is List) {
        for (final it in list) {
          if (it is Map) push(it, 'pansou');
        }
      }
    }
    // 兼容顶层直接给数组。
    if (out.isEmpty && data is List) {
      for (final it in data) {
        if (it is Map) push(it, 'pansou');
      }
    }
    return out;
  }

  static String _describeDio(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
        return '连接超时';
      case DioExceptionType.receiveTimeout:
        return '读取超时';
      case DioExceptionType.sendTimeout:
        return '发送超时';
      case DioExceptionType.badResponse:
        return 'HTTP ${e.response?.statusCode ?? 0}';
      case DioExceptionType.connectionError:
        return '连接失败（源不可达或证书错误）';
      case DioExceptionType.cancel:
        return '已取消';
      default:
        return e.message ?? e.toString();
    }
  }
}
