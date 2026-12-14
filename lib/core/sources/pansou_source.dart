import '../utils/http_client.dart';

/// 一条盘搜结果。
class PanSearchHit {
  const PanSearchHit({
    required this.url,
    required this.title,
    this.password = '',
    this.datetime = '',
    this.source = 'pansou',
  });

  final String url;
  final String title;
  final String password;
  final String datetime;
  final String source;

  bool get isQuark => url.contains('pan.quark.cn');
}

/// 自建 / 公开 PanSou 兼容源的客户端。
///
/// 协议：`POST {base}/api/search`，body
/// `{"kw": "...", "cloud_types": ["quark"], "res": "merge"}`，
/// 结果在 `data.merged_by_type.quark[]`。
/// 连接 10 秒、读取 25 秒（自建源常在弱网 NAS 上）。
class PansouSource {
  PansouSource({HttpClient? client}) : _client = client ?? HttpClient();

  final HttpClient _client;

  /// 自建源不可用时用的公开实例。
  static const String publicFallback = 'https://so.252035.xyz';

  Future<List<PanSearchHit>> search(String baseUrl, String keyword) async {
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty || keyword.trim().isEmpty) return const [];
    try {
      final json = await _client.postJson(
        '$base/api/search',
        data: {
          'kw': keyword.trim(),
          'res': 'merge',
          'cloud_types': const ['quark'],
        },
        headers: const {'Content-Type': 'application/json'},
        receiveTimeout: const Duration(seconds: 25),
      );
      return _parse(json);
    } catch (_) {
      return const [];
    }
  }

  /// 先打自建源，没结果再打公开源；两边都空返回空列表。
  /// [onFallback] 只在切公开源时回调一次，用来提示用户。
  Future<List<PanSearchHit>> searchWithFallback(
    String customBase,
    String keyword, {
    void Function()? onFallback,
  }) async {
    if (customBase.trim().isNotEmpty) {
      final hits = await search(customBase, keyword);
      if (hits.isNotEmpty) return hits;
      onFallback?.call();
    }
    return search(publicFallback, keyword);
  }

  List<PanSearchHit> _parse(dynamic json) {
    if (json is! Map) return const [];
    final data = json['data'];
    if (data is! Map) return const [];
    final merged = data['merged_by_type'];
    if (merged is! Map) return const [];
    final list = merged['quark'];
    if (list is! List) return const [];
    final out = <PanSearchHit>[];
    for (final item in list) {
      if (item is! Map) continue;
      final url = (item['url'] ?? item['link'] ?? '').toString();
      if (url.isEmpty) continue;
      out.add(
        PanSearchHit(
          url: url,
          title: (item['note'] ?? item['title'] ?? '').toString(),
          password: (item['password'] ?? item['pwd'] ?? '').toString(),
          datetime: (item['datetime'] ?? '').toString(),
          source: (item['source'] ?? 'pansou').toString(),
        ),
      );
    }
    return out;
  }
}
