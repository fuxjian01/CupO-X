import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 定制版新增的偏好项。
///
/// 单独放一个文件，不动原 StorageService 的键，避免和上游更新冲突。
class CustomPrefs {
  CustomPrefs({SharedPreferences? preferences}) : _prefs = preferences;

  final SharedPreferences? _prefs;

  static const String _kPansouUrl = 'cupox.custom.pansou_url';
  static const String _kDefaultQuality = 'cupox.custom.default_quality';
  static const String _kAutoSave = 'cupox.custom.auto_save';
  static const String _kScannedTop = 'cupox.custom.scanned_top_fids';
  static const String _kScannedNames = 'cupox.custom.scanned_top_names';

  Future<SharedPreferences> get _p async =>
      _prefs ?? await SharedPreferences.getInstance();

  Future<String> pansouUrl() async => (await _p).getString(_kPansouUrl) ?? '';

  Future<void> setPansouUrl(String value) async {
    final prefs = await _p;
    final v = value.trim().replaceAll(RegExp(r'/+$'), '');
    if (v.isEmpty) {
      await prefs.remove(_kPansouUrl);
    } else {
      await prefs.setString(_kPansouUrl, v);
    }
  }

  /// 默认画质：4k / 1080p / 720p / 480p
  Future<String> defaultQuality() async =>
      (await _p).getString(_kDefaultQuality) ?? '1080p';

  Future<void> setDefaultQuality(String value) async {
    await (await _p).setString(_kDefaultQuality, value);
  }

  Future<bool> autoSave() async => (await _p).getBool(_kAutoSave) ?? true;

  Future<void> setAutoSave(bool value) async {
    await (await _p).setBool(_kAutoSave, value);
  }

  /// 「我的库」勾选的顶层文件夹 fid；空 = 扫全部。
  Future<List<String>> scannedTopFids() async {
    final raw = (await _p).getString(_kScannedTop) ?? '';
    if (raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) return decoded.map((e) => e.toString()).toList();
    } catch (_) {}
    return const [];
  }

  Future<void> setScannedTopFids(List<String> fids) async {
    await (await _p).setString(_kScannedTop, jsonEncode(fids));
  }

  Future<String> scannedTopNames() async =>
      (await _p).getString(_kScannedNames) ?? '';

  Future<void> setScannedTopNames(String names) async {
    await (await _p).setString(_kScannedNames, names);
  }
}
