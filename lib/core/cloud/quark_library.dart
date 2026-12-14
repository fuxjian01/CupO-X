import 'dart:async';

import '../utils/http_client.dart';

/// 归类后的媒体类型。决定入库的目标目录。
enum MediaCategory {
  movie('电影'),
  tv('电视剧'),
  anime('动漫'),
  variety('综艺'),
  documentary('纪录片'),
  other('其他');

  const MediaCategory(this.label);

  /// 中文目录名，直接作为夸克网盘一级目录。
  final String label;

  static MediaCategory parse(String raw) {
    final v = raw.trim();
    for (final c in MediaCategory.values) {
      if (c.name == v || c.label == v) return c;
    }
    return MediaCategory.other;
  }
}

/// 一次入库任务的结果。
class SaveToLibraryResult {
  const SaveToLibraryResult({
    required this.category,
    required this.showName,
    required this.rootFid,
    required this.showFid,
    required this.savedFids,
    this.existed = false,
  });

  final MediaCategory category;

  /// 剧名 / 片名（用于建二级目录）。
  final String showName;

  /// 一级目录（电影/电视剧/…）fid。
  final String rootFid;

  /// 二级目录（剧名）fid。
  final String showFid;

  /// 转存成功后回读到的文件 fid。
  final List<String> savedFids;

  /// 二级目录本次是否已存在。
  final bool existed;

  String get targetPath => '${category.label}/$showName';
}

class QuarkLibraryException implements Exception {
  const QuarkLibraryException(this.message);
  final String message;

  @override
  String toString() => 'QuarkLibraryException: $message';
}

/// 夸克网盘「正式入库」通道。
///
/// 与 `QuarkDriveEngine` 的临时转存互补：
/// - [QuarkDriveEngine] 只负责把文件塞进 `/CupO-X_Temp` 供立即播放；
/// - 本类负责按媒体类型 + 剧名建目录、转存到正式位置、并回读确认落点。
///
/// 关键约束（实测口径）：
/// - `stoken` 可能含 `/` `=`，必须 URL 编码，否则返回 `14001 非法token`；
/// - `sharepage/save` 的 `to_pdir_fid` 是目标目录 fid，`pdir_fid` 固定 `0`；
/// - 目录创建走 `POST /1/clouddrive/file`，同名会返回已存在错误，需先查后建。
class QuarkLibraryEngine {
  QuarkLibraryEngine({HttpClient? httpClient})
      : _http = httpClient ?? HttpClient();

  static const String _base = 'https://drive-pc.quark.cn/1/clouddrive';
  static const String _referer = 'https://pan.quark.cn/';
  static const String _origin = 'https://pan.quark.cn';
  static const String _pcUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) quark-cloud-drive/2.5.20 Chrome/100.0.4896.160 '
      'Electron/18.3.5.4-b478491100 Safari/537.36 Channel/pckk_other_ch';

  final HttpClient _http;

  Map<String, String> _headers(String cookie) => <String, String>{
        'Cookie': cookie.trim(),
        'Referer': _referer,
        'Origin': _origin,
        'User-Agent': _pcUserAgent,
      };

  static bool _ok(Map<dynamic, dynamic> json) {
    final status = _toInt(json['status']);
    final code = _toInt(json['code']);
    return status == 200 || (status == 0 && code == 0);
  }

  static int _toInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }

  static String _str(Map<dynamic, dynamic> m, String key) =>
      (m[key] ?? '').toString().trim();

  // ---------------------------------------------------------------------------
  // 目录操作
  // ---------------------------------------------------------------------------

  /// 列出目录内容（非递归）。[pdirFid] 传 `'0'` 表示根目录。
  Future<List<QuarkCloudEntry>> listDir(
    String cookie, {
    String pdirFid = '0',
    int pageSize = 150,
  }) async {
    final out = <QuarkCloudEntry>[];
    var page = 1;
    while (page <= 20) {
      final json = await _http.getJson(
        '$_base/file/sort?pr=ucpro&fr=pc'
        '&pdir_fid=${Uri.encodeQueryComponent(pdirFid)}'
        '&_page=$page&_size=$pageSize'
        '&_fetch_total=1&_sort=file_type:asc,file_name:asc',
        headers: _headers(cookie),
      );
      if (json is! Map || !_ok(json)) {
        throw QuarkLibraryException('列目录失败：${(json is Map ? json['message'] : '') ?? '未知错误'}');
      }
      final data = json['data'];
      if (data is! Map) break;
      final list = data['list'];
      if (list is! List || list.isEmpty) break;
      for (final it in list) {
        if (it is Map) out.add(QuarkCloudEntry.fromJson(it));
      }
      final total = _toInt(
        (json['metadata'] is Map) ? (json['metadata'] as Map)['_total'] : 0,
      );
      if (list.length < pageSize || (total > 0 && page * pageSize >= total)) {
        break;
      }
      page++;
    }
    return out;
  }

  /// 在 [parentFid] 下按名查找目录，找不到返回 null。
  Future<QuarkCloudEntry?> findDir(
    String cookie,
    String parentFid,
    String name,
  ) async {
    final entries = await listDir(cookie, pdirFid: parentFid);
    for (final e in entries) {
      if (e.isDir && e.name == name) return e;
    }
    return null;
  }

  /// 确保 [parentFid] 下存在名为 [name] 的目录，返回其 fid。
  /// 返回记录本次是否新建。
  Future<({String fid, bool created})> ensureDir(
    String cookie,
    String parentFid,
    String name,
  ) async {
    final safe = sanitizeFolderName(name);
    if (safe.isEmpty) {
      throw const QuarkLibraryException('目录名为空，无法创建');
    }
    final existing = await findDir(cookie, parentFid, safe);
    if (existing != null) {
      return (fid: existing.fid, created: false);
    }
    final json = await _http.postJson(
      '$_base/file?pr=ucpro&fr=pc',
      headers: _headers(cookie),
      data: <String, dynamic>{
        'pdir_fid': parentFid,
        'file_name': safe,
        'dir_path': '',
        'dir_init_lock': false,
      },
    );
    if (json is Map) {
      final data = json['data'];
      if (data is Map) {
        final fid = _str(data, 'fid');
        if (fid.isNotEmpty) return (fid: fid, created: true);
      }
      // 已存在的情况：部分服务端返回 23008（同名），再查一次。
      final again = await findDir(cookie, parentFid, safe);
      if (again != null) return (fid: again.fid, created: false);
      throw QuarkLibraryException(
        '创建目录「$safe」失败：${(json['message'] ?? '未知错误')}',
      );
    }
    throw const QuarkLibraryException('创建目录响应格式异常');
  }

  /// 文件重命名。
  Future<void> renameFile(String cookie, String fid, String newName) async {
    final json = await _http.postJson(
      '$_base/file/rename?pr=ucpro&fr=pc',
      headers: _headers(cookie),
      data: <String, dynamic>{
        'fid': fid,
        'file_name': sanitizeFolderName(newName),
      },
    );
    if (json is! Map || !_ok(json)) {
      throw QuarkLibraryException(
        '重命名失败：${json is Map ? json['message'] : '响应异常'}',
      );
    }
  }

  /// 移动文件到目标目录。
  Future<void> moveFiles(
    String cookie,
    List<String> fids,
    String toPdirFid,
  ) async {
    if (fids.isEmpty) return;
    final json = await _http.postJson(
      '$_base/file/move?pr=ucpro&fr=pc',
      headers: _headers(cookie),
      data: <String, dynamic>{
        'action_type': 1,
        'filelist': fids,
        'to_pdir_fid': toPdirFid,
        'exclude_fids': const <String>[],
      },
    );
    if (json is! Map || !_ok(json)) {
      throw QuarkLibraryException(
        '移动失败：${json is Map ? json['message'] : '响应异常'}',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 正式入库
  // ---------------------------------------------------------------------------

  /// 把分享里的文件直接转存到 `分类/剧名/` 目录。
  ///
  /// 不做任何「静默降级」：目标目录解析失败、建目录失败、转存任务失败、
  /// 回读不到文件，全部抛 [QuarkLibraryException] 中止，绝不悄悄落到根目录。
  Future<SaveToLibraryResult> saveToLibrary({
    required String cookie,
    required String pwdId,
    required String stoken,
    required List<({String fid, String token})> files,
    required MediaCategory category,
    required String showName,
  }) async {
    if (files.isEmpty) {
      throw const QuarkLibraryException('没有可转存的文件');
    }
    final safeShow = sanitizeFolderName(showName);
    if (safeShow.isEmpty) {
      throw const QuarkLibraryException('剧名为空，无法确定入库目录');
    }

    // 1) 一级目录
    final root = await ensureDir(cookie, '0', category.label);
    // 2) 二级目录（剧名）
    final show = await ensureDir(cookie, root.fid, safeShow);

    // 3) 转存
    final savedFids = await _saveShareFiles(
      cookie: cookie,
      pwdId: pwdId,
      stoken: stoken,
      files: files,
      toPdirFid: show.fid,
    );

    // 4) 回读确认落点
    final entries = await listDir(cookie, pdirFid: show.fid);
    final byFid = <String, QuarkCloudEntry>{
      for (final e in entries) e.fid: e,
    };
    final missing = savedFids.where((f) => !byFid.containsKey(f)).toList();
    if (missing.isNotEmpty) {
      throw QuarkLibraryException(
        '转存任务已完成但目标目录中查不到 ${missing.length} 个文件，已中止',
      );
    }

    return SaveToLibraryResult(
      category: category,
      showName: safeShow,
      rootFid: root.fid,
      showFid: show.fid,
      savedFids: savedFids,
      existed: !show.created,
    );
  }

  Future<List<String>> _saveShareFiles({
    required String cookie,
    required String pwdId,
    required String stoken,
    required List<({String fid, String token})> files,
    required String toPdirFid,
  }) async {
    final json = await _http.postJson(
      '$_base/share/sharepage/save?pr=ucpro&fr=pc&uc_param_str=',
      headers: _headers(cookie),
      data: <String, dynamic>{
        'fid_list': files.map((e) => e.fid).toList(),
        'fid_token_list': files.map((e) => e.token).toList(),
        'to_pdir_fid': toPdirFid,
        'pwd_id': pwdId,
        // stoken 含 `/` `=`，必须编码，否则 14001 非法token。
        'stoken': Uri.encodeQueryComponent(stoken),
        'pdir_fid': '0',
        'scene': 'link',
      },
    );
    if (json is! Map) {
      throw const QuarkLibraryException('转存响应格式异常');
    }
    final data = json['data'];
    if (data is! Map) {
      throw QuarkLibraryException(
        '转存失败：${(json['message'] ?? '未知错误')}',
      );
    }
    final taskId = _str(data, 'task_id');
    if (taskId.isEmpty) {
      throw QuarkLibraryException(
        '转存失败（无 task_id）：${(json['message'] ?? '网盘容量不足或登录失效')}',
      );
    }
    return _awaitSaveTask(cookie, taskId);
  }

  Future<List<String>> _awaitSaveTask(String cookie, String taskId) async {
    for (var retry = 0; retry < 30; retry++) {
      if (retry > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
      final json = await _http.getJson(
        '$_base/task?pr=ucpro&fr=pc'
        '&task_id=${Uri.encodeQueryComponent(taskId)}&retry_index=$retry',
        headers: _headers(cookie),
      );
      if (json is! Map) continue;
      final data = json['data'];
      if (data is! Map) continue;
      final status = _toInt(data['status']);
      if (status == 2) {
        final saveAs = data['save_as'];
        if (saveAs is Map) {
          final top = saveAs['save_as_top_fids'];
          if (top is List && top.isNotEmpty) {
            return top.map((e) => e.toString()).toList();
          }
        }
        return const <String>[];
      }
      if (status == 3) {
        throw QuarkLibraryException(
          '转存任务失败：${(data['message'] ?? '未知原因')}',
        );
      }
    }
    throw const QuarkLibraryException('等待转存任务超时（18 秒）');
  }

  // ---------------------------------------------------------------------------
  // 分享目录树（供多选预览）
  // ---------------------------------------------------------------------------

  /// 列出分享里某一层的目录与文件（不递归），用于多选预览。
  Future<List<QuarkShareEntry>> listShareEntries({
    required String pwdId,
    required String stoken,
    String pdirFid = '0',
    String cookie = '',
  }) async {
    final json = await _http.getJson(
      '$_base/share/sharepage/detail?pr=ucpro&fr=pc'
      '&pwd_id=${Uri.encodeQueryComponent(pwdId)}'
      '&stoken=${Uri.encodeQueryComponent(stoken)}'
      '&pdir_fid=${Uri.encodeQueryComponent(pdirFid)}'
      '&force=0&_page=1&_size=200&_fetch_banner=0&_fetch_share=0&_fetch_total=1'
      '&_sort=file_type:asc,updated_at:desc',
      headers: <String, String>{
        'Referer': _referer,
        'User-Agent': _pcUserAgent,
        if (cookie.trim().isNotEmpty) 'Cookie': cookie.trim(),
      },
    );
    if (json is! Map) return const <QuarkShareEntry>[];
    final data = json['data'];
    if (data is! Map) return const <QuarkShareEntry>[];
    final list = data['list'];
    if (list is! List) return const <QuarkShareEntry>[];
    return list
        .whereType<Map>()
        .map(QuarkShareEntry.fromJson)
        .where((e) => e.fid.isNotEmpty)
        .toList();
  }
}

/// 网盘目录条目。
class QuarkCloudEntry {
  const QuarkCloudEntry({
    required this.fid,
    required this.name,
    required this.isDir,
    this.size = 0,
    this.updatedAtMs = 0,
  });

  final String fid;
  final String name;
  final bool isDir;
  final int size;
  final int updatedAtMs;

  static QuarkCloudEntry fromJson(Map<dynamic, dynamic> json) {
    final isDir = json['dir'] == true ||
        QuarkLibraryEngine._toInt(json['file_type']) == 0;
    var name = (json['file_name'] ?? json['name'] ?? '').toString().trim();
    var ext = (json['file_type'] ?? '').toString();
    if (!isDir && ext.isNotEmpty && name.isNotEmpty && !name.contains('.')) {
      name = '$name.$ext';
    }
    return QuarkCloudEntry(
      fid: (json['fid'] ?? '').toString().trim(),
      name: name,
      isDir: isDir,
      size: QuarkLibraryEngine._toInt(json['size']),
      updatedAtMs: QuarkLibraryEngine._toInt(json['updated_at']),
    );
  }
}

/// 分享内条目（带 share_fid_token，可直接用于转存）。
class QuarkShareEntry {
  const QuarkShareEntry({
    required this.fid,
    required this.name,
    required this.shareFidToken,
    required this.isDir,
    this.size = 0,
  });

  final String fid;
  final String name;
  final String shareFidToken;
  final bool isDir;
  final int size;

  bool get isVideo => RegExp(
        r'\.(mkv|mp4|ts|mov|avi|flv|m4v|wmv|rmvb)$',
        caseSensitive: false,
      ).hasMatch(name);

  static QuarkShareEntry fromJson(Map<dynamic, dynamic> json) {
    final isDir = json['dir'] == true ||
        QuarkLibraryEngine._toInt(json['file_type']) == 0;
    return QuarkShareEntry(
      fid: (json['fid'] ?? '').toString().trim(),
      name: (json['file_name'] ?? '').toString().trim(),
      shareFidToken: (json['share_fid_token'] ?? '').toString().trim(),
      isDir: isDir,
      size: QuarkLibraryEngine._toInt(json['size']),
    );
  }
}

/// 清理网盘目录名：去掉 `\ / : * ? " < > |` 与控制字符，压缩空白，裁剪长度。
String sanitizeFolderName(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return '';
  s = s.replaceAll(RegExp(r'[\u0000-\u001f\u007f]'), '');
  s = s.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  // 去掉首尾的点与空格（部分服务端拒绝）。
  s = s.replaceAll(RegExp(r'^[\.\s]+|[\.\s]+$'), '');
  // 夸克文件名上限 255 字节，中文按 3 字节粗算，保守裁到 80 字符。
  if (s.length > 80) s = s.substring(0, 80).trim();
  return s;
}
