import 'dart:async';

import 'package:dio/dio.dart';

import '../utils/http_client.dart';

/// 夸克 Cookie 补强：刷新 + 401/400 自动重放。
///
/// 现状（[QuarkDriveEngine]）只识别 403/41020 token 失效，没有刷新重放，
/// 登录态过期后所有请求直接失败。本类补上三件事：
///
/// 1. `refreshCookie()`：用一个能过期的 Cookie 走 `account/info`，
///    把响应的 `set-cookie` 合并回本地 Cookie（夸克每次请求都会续期
///    `__puus` / `__pus`，这就是「刷新」）；
/// 2. `withRefresh()`：包装任意异步调用，遇到 400/401/403 或
///    `41020/14001` 时刷新一次再重放，最多一次，避免死循环；
/// 3. `verify()`：判定 Cookie 是否仍然有效（昵称非空即有效）。
class QuarkAuthService {
  QuarkAuthService({HttpClient? httpClient})
      : _http = httpClient ?? HttpClient();

  final HttpClient _http;

  static const String _accountInfoUrl =
      'https://pan.quark.cn/account/info?fr=pc&platform=pc';
  static const String _drivePcUrl =
      'https://drive-pc.quark.cn/1/clouddrive/config?pr=ucpro&fr=pc';
  static const String _referer = 'https://pan.quark.cn/';
  static const String _origin = 'https://pan.quark.cn';
  static const String _pcUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) quark-cloud-drive/2.5.20 Chrome/100.0.4896.160 '
      'Electron/18.3.5.4-b478491100 Safari/537.36 Channel/pckk_other_ch';

  Map<String, String> _headers(String cookie) => <String, String>{
        'Cookie': cookie.trim(),
        'Referer': _referer,
        'Origin': _origin,
        'User-Agent': _pcUserAgent,
      };

  /// 校验 Cookie 有效性，返回昵称；无效返回 null。
  Future<QuarkAccountProbe?> verify(String cookie) async {
    if (cookie.trim().isEmpty) return null;
    try {
      final res = await _http.getResponse(
        _accountInfoUrl,
        headers: _headers(cookie),
        validateStatus: (s) => s != null && s < 500,
      );
      final merged = HttpClient.mergeSetCookieHeaders(
        res.headers['set-cookie'],
        existingCookie: cookie,
      );
      final json = HttpClient.decodeLenientJson(res.data ?? '');
      if (json is! Map) {
        return QuarkAccountProbe(cookie: merged, nickname: '', valid: false);
      }
      final data = json['data'];
      final nickname = data is Map
          ? (data['nickname'] ?? data['nick_name'] ?? '').toString().trim()
          : '';
      return QuarkAccountProbe(
        cookie: merged.isEmpty ? cookie : merged,
        nickname: nickname,
        valid: nickname.isNotEmpty,
      );
    } catch (_) {
      return null;
    }
  }

  /// 刷新 Cookie：串行请求 `account/info` 与 `drive-pc/config`，
  /// 把 Set-Cookie 合并回传。任一成功即返回更新后的 Cookie。
  ///
  /// 返回 null 表示两个端点都拿不到新 Cookie（可能已彻底失效）。
  Future<String?> refreshCookie(String cookie) async {
    final trimmed = cookie.trim();
    if (trimmed.isEmpty) return null;
    var current = trimmed;
    var touched = false;

    for (final url in <String>[_accountInfoUrl, _drivePcUrl]) {
      try {
        final res = await _http.getResponse(
          url,
          headers: _headers(current),
          validateStatus: (s) => s != null && s < 500,
        );
        final setCookies = res.headers['set-cookie'];
        if (setCookies != null && setCookies.isNotEmpty) {
          final merged = HttpClient.mergeSetCookieHeaders(
            setCookies,
            existingCookie: current,
          );
          if (merged.isNotEmpty && merged != current) {
            current = merged;
            touched = true;
          }
        }
      } catch (_) {
        // 单个端点失败不影响另一个。
      }
    }
    return touched ? current : null;
  }

  /// 包装一次调用：失败时刷新 Cookie 并重放一次。
  ///
  /// [call] 拿当前 Cookie 执行真实请求；[onCookieUpdated] 用于把刷新后的
  /// Cookie 写回持久化存储。返回结果与是否刷新过。
  Future<RefreshOutcome<T>> withRefresh<T>({
    required String cookie,
    required Future<T> Function(String cookie) call,
    Future<void> Function(String cookie)? onCookieUpdated,
  }) async {
    try {
      final value = await call(cookie);
      return RefreshOutcome<T>(value: value, refreshed: false);
    } on DioException catch (e) {
      if (!_shouldRefresh(e)) rethrow;
      final renewed = await refreshCookie(cookie);
      if (renewed == null) rethrow;
      if (onCookieUpdated != null) await onCookieUpdated(renewed);
      final value = await call(renewed);
      return RefreshOutcome<T>(value: value, refreshed: true);
    } on Exception catch (e) {
      if (!RegExp(r'41020|14001|401|403|token 失效|登录失效')
          .hasMatch(e.toString())) {
        rethrow;
      }
      final renewed = await refreshCookie(cookie);
      if (renewed == null) rethrow;
      if (onCookieUpdated != null) await onCookieUpdated(renewed);
      final value = await call(renewed);
      return RefreshOutcome<T>(value: value, refreshed: true);
    }
  }

  /// 判定是否值得刷新重放。
  static bool _shouldRefresh(DioException e) {
    final status = e.response?.statusCode ?? 0;
    if (status == 400 || status == 401 || status == 403) return true;
    final raw = (e.response?.data ?? '').toString();
    if (raw.contains('41020') || raw.contains('14001')) return true;
    return false;
  }

  /// 从粘贴的 Cookie 文本里抽出纯 `k=v; k=v` 串。
  ///
  /// 用户常直接从浏览器「复制请求头」或 F12 里整段粘贴，带
  /// `Cookie: ` 前缀、换行、多余空格，这里统一清理。
  static String normalizePastedCookie(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    // 去掉 `Cookie:` 前缀
    s = s.replaceFirst(RegExp(r'^cookie\s*:\s*', caseSensitive: false), '');
    // 合并换行为分隔符
    s = s.replaceAll(RegExp(r'[\r\n]+'), '; ');
    // 压缩多余分号与空格
    s = s.replaceAll(RegExp(r';\s*;+'), ';');
    s = s.replaceAll(RegExp(r'\s{2,}'), ' ');
    // 只保留 k=v 对
    final pairs = <String>[];
    for (final part in s.split(';')) {
      final p = part.trim();
      if (p.isEmpty) continue;
      final idx = p.indexOf('=');
      if (idx <= 0) continue;
      final k = p.substring(0, idx).trim();
      final v = p.substring(idx + 1).trim();
      if (k.isEmpty || v.isEmpty) continue;
      // 跳过 set-cookie 属性
      final lk = k.toLowerCase();
      if (lk == 'path' ||
          lk == 'domain' ||
          lk == 'expires' ||
          lk == 'max-age' ||
          lk == 'samesite' ||
          lk == 'secure' ||
          lk == 'httponly') {
        continue;
      }
      pairs.add('$k=$v');
    }
    return pairs.join('; ');
  }

  /// 检查 Cookie 里是否含夸克登录必需的键，返回缺失项列表。
  static List<String> missingKeys(String cookie) {
    final need = <String>['__uid', '__pus', '__kps'];
    final jar = <String>{};
    for (final part in cookie.split(';')) {
      final idx = part.indexOf('=');
      if (idx > 0) jar.add(part.substring(0, idx).trim());
    }
    return need.where((k) => !jar.contains(k)).toList();
  }
}

/// Cookie 探测结果。
class QuarkAccountProbe {
  const QuarkAccountProbe({
    required this.cookie,
    required this.nickname,
    required this.valid,
  });

  /// 合并 Set-Cookie 后的最新 Cookie（可能比传入时更长）。
  final String cookie;
  final String nickname;
  final bool valid;
}

/// [QuarkAuthService.withRefresh] 的返回值。
class RefreshOutcome<T> {
  const RefreshOutcome({required this.value, required this.refreshed});

  final T value;
  final bool refreshed;
}
