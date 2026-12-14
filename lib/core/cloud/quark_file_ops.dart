import 'dart:convert';

import 'package:dio/dio.dart';

import '../utils/http_client.dart';

/// 网盘里的一个条目（文件或文件夹）。
class QuarkFileRef {
  const QuarkFileRef({
    required this.fid,
    required this.name,
    required this.isDir,
    this.size = 0,
  });

  final String fid;
  final String name;
  final bool isDir;
  final int size;
}

/// 夸克网盘文件管理 + 分类落点。
///
/// 播放链路里的「阅后即焚」临时目录保持不变；这里只服务用户主动保存/追更，
/// 以及网盘页的重命名、移动、删除、新建文件夹。
class QuarkFileOps {
  QuarkFileOps({required this.cookie, HttpClient? client})
      : _client = client ?? HttpClient();

  final String cookie;
  final HttpClient _client;

  static const String _base = 'https://drive-pc.quark.cn/1/clouddrive';

  Map<String, String> get _headers => {
        'Cookie': cookie,
        'Referer': 'https://pan.quark.cn/',
        'Origin': 'https://pan.quark.cn',
        'Content-Type': Headers.jsonContentType,
      };

  void _ensureOk(dynamic json) {
    if (json is! Map) {
      throw StateError('网盘返回格式异常');
    }
    final status = json['status'] ?? 200;
    final code = json['code'] ?? 0;
    if (status != 200 || code != 0) {
      final message = (json['message'] ?? '网盘请求失败').toString();
      throw StateError(message);
    }
  }

  /// 拉完一个目录的所有分页。
  Future<List<QuarkFileRef>> listAll(String folderId) async {
    final out = <QuarkFileRef>[];
    var page = 1;
    while (page <= 50) {
      final json = await _client.postJson(
        '$_base/file/sort?pr=ucpro&fr=pc&uc_param_str=',
        queryParameters: {
          'pdir_fid': folderId,
          '_page': page,
          '_size': 100,
          '_fetch_total': 1,
          'fetch_all_file': 1,
          'fetch_risk_file_name': 1,
          '_sort': 'file_type:asc,updated_at:desc',
        },
        headers: _headers,
      );
      _ensureOk(json);
      final data = (json as Map)['data'];
      final list = (data is Map) ? data['list'] : null;
      if (list is! List || list.isEmpty) break;
      for (final item in list) {
        if (item is! Map) continue;
        final fid = (item['fid'] ?? '').toString();
        if (fid.isEmpty) continue;
        out.add(
          QuarkFileRef(
            fid: fid,
            name: (item['file_name'] ?? '未命名').toString(),
            isDir: item['dir'] == 1 || item['dir'] == true,
            size: int.tryParse((item['size'] ?? 0).toString()) ?? 0,
          ),
        );
      }
      final total = (data is Map && data['metadata'] is Map)
          ? int.tryParse('${(data['metadata'] as Map)['_total'] ?? 0}') ?? 0
          : 0;
      if (list.length < 100 || page * 100 >= total) break;
      page++;
    }
    return out;
  }

  /// 在指定目录里按名字找子项。
  Future<QuarkFileRef?> findChild(
    String parentFid,
    String name, {
    bool dirOnly = true,
  }) async {
    final files = await listAll(parentFid);
    for (final f in files) {
      if (f.name == name && (!dirOnly || f.isDir)) return f;
    }
    return null;
  }

  Future<String> mkdir(String parentFid, String name) async {
    final json = await _client.postJson(
      '$_base/file?pr=ucpro&fr=pc&uc_param_str=',
      data: {
        'pdir_fid': parentFid,
        'file_name': name,
        'dir_path': '',
        'dir_init_lock': false,
      },
      headers: _headers,
    );
    _ensureOk(json);
    final data = (json as Map)['data'];
    final fid = (data is Map ? data['fid'] : null)?.toString() ?? '';
    if (fid.isEmpty) throw StateError('新建文件夹失败：没有返回 fid');
    return fid;
  }

  Future<void> rename(String fid, String name) async {
    final json = await _client.postJson(
      '$_base/file/rename?pr=ucpro&fr=pc&uc_param_str=',
      data: {'fid': fid, 'file_name': name},
      headers: _headers,
    );
    _ensureOk(json);
  }

  Future<void> move(List<String> fids, String toFid) async {
    if (fids.isEmpty) return;
    final json = await _client.postJson(
      '$_base/file/move?pr=ucpro&fr=pc&uc_param_str=',
      data: {
        'action_type': 1,
        'filelist': fids,
        'to_pdir_fid': toFid,
      },
      headers: _headers,
    );
    _ensureOk(json);
  }

  Future<void> deleteFiles(List<String> fids) async {
    if (fids.isEmpty) return;
    final json = await _client.postJson(
      '$_base/file/delete?pr=ucpro&fr=pc&uc_param_str=',
      data: {
        'action_type': 2,
        'filelist': fids,
        'exclude_fids': const <String>[],
      },
      headers: _headers,
    );
    _ensureOk(json);
  }

  /// 按路径逐级找目录，缺哪级建哪级，返回最终 fid。
  ///
  /// 任何一级失败都抛错，调用方必须中止保存——绝不退回根目录，
  /// 否则整季文件会散落在网盘根上。
  Future<String> ensureFolderPath(List<String> path) async {
    var parent = '0';
    for (final raw in path) {
      final name = raw.trim();
      if (name.isEmpty) continue;
      final existing = await findChild(parent, name);
      parent = existing?.fid ?? await mkdir(parent, name);
    }
    return parent;
  }

  /// 把公开分享里的指定文件转存到目标目录，返回提交数量。
  Future<int> saveShareItems({
    required String pwdId,
    required String stoken,
    required List<Map<String, String>> items,
    String toPdirFid = '0',
  }) async {
    if (items.isEmpty) return 0;
    final json = await _client.postJson(
      '$_base/share/sharepage/save?pr=ucpro&fr=pc&uc_param_str=',
      data: {
        'fid_list': items.map((e) => e['fid'] ?? '').toList(),
        'fid_token_list': items.map((e) => e['token'] ?? '').toList(),
        'pwd_id': pwdId,
        'stoken': stoken,
        'to_pdir_fid': toPdirFid,
        'scene': 'link',
      },
      headers: {
        ..._headers,
        'Referer': 'https://pan.quark.cn/s/$pwdId',
      },
    );
    _ensureOk(json);
    final data = (json as Map)['data'];
    final taskId = (data is Map ? data['task_id'] : null)?.toString() ?? '';
    if (taskId.isEmpty) throw StateError('转存任务创建失败');
    return items.length;
  }
}
