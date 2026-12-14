import 'package:material_ui/material_ui.dart';

import '../../core/cloud/quark_file_ops.dart';
import '../../core/models/vod_item.dart';
import '../../core/settings/custom_prefs.dart';
import '../../core/sources/source_manager.dart';
import '../theme/cupo_theme.dart';

/// 网盘页：直接把夸克网盘当成一座媒体库。
///
/// - 海报墙 / 列表两种视图，文件夹走豆瓣刮削出图，刮不到就用占位图
/// - 点文件夹进入下一层，点视频以「网盘直链」集数交给现有播放页
/// - 长按条目：重命名 / 移动到… / 删除；顶栏可新建文件夹
class PanLibraryPage extends StatefulWidget {
  const PanLibraryPage({
    super.key,
    required this.sourceManager,
    required this.onPlayVod,
  });

  final SourceManager sourceManager;
  final void Function(VodItem vod) onPlayVod;

  @override
  State<PanLibraryPage> createState() => _PanLibraryPageState();
}

class _PanLibraryPageState extends State<PanLibraryPage> {
  final CustomPrefs _prefs = CustomPrefs();

  QuarkFileOps? _ops;
  List<QuarkFileRef> _files = const [];
  List<(String, String)> _crumbs = const [('0', '我的网盘')];
  final Map<String, String> _posters = {};
  final Map<String, bool> _posterBusy = {};

  bool _wall = true;
  bool _loading = false;
  String _message = '';

  String get _cookie => widget.sourceManager.storage.quarkCookie;

  @override
  void initState() {
    super.initState();
    _load('0');
  }

  Future<void> _load(String fid) async {
    if (_cookie.isEmpty) {
      setState(() => _message = '未登录夸克网盘，请到「设置 → 网盘账号」扫码绑定');
      return;
    }
    setState(() {
      _loading = true;
      _message = '';
      _files = const [];
    });
    try {
      final ops = QuarkFileOps(cookie: _cookie);
      final files = await ops.listAll(fid);
      if (!mounted) return;
      setState(() {
        _ops = ops;
        _files = files;
        _loading = false;
      });
      _scrapePosters(files);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = '读取网盘失败：$e';
      });
    }
  }

  /// 只为文件夹刮削（视频聚合到文件夹里展示，不单独刮）。
  void _scrapePosters(List<QuarkFileRef> files) {
    for (final f in files.where((e) => e.isDir)) {
      if (_posters.containsKey(f.name) || _posterBusy[f.name] == true) continue;
      _posterBusy[f.name] = true;
      widget.sourceManager.mediaMetaService.fetchMeta(f.name).then((meta) {
        if (!mounted) return;
        final url = meta?.posterUrl ?? '';
        if (url.isEmpty) return;
        setState(() => _posters[f.name] = url);
      }).catchError((_) {});
    }
  }

  /// 把当前文件夹里的视频按剧名聚合成一个条目，点进去整季连播。
  Map<String, List<QuarkFileRef>> get _groupedVideos {
    final out = <String, List<QuarkFileRef>>{};
    for (final f in _files.where((e) => !e.isDir)) {
      final title = _titleOf(f.name);
      out.putIfAbsent(title, () => []).add(f);
    }
    return out;
  }

  String _titleOf(String name) {
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  void _openFolder(QuarkFileRef dir) {
    setState(() => _crumbs = [..._crumbs, (dir.fid, dir.name)]);
    _load(dir.fid);
  }

  void _goBack() {
    if (_crumbs.length <= 1) return;
    final next = _crumbs.sublist(0, _crumbs.length - 1);
    setState(() => _crumbs = next);
    _load(next.last.$1);
  }

  void _playGroup(String title, List<QuarkFileRef> videos) {
    final sorted = [...videos]..sort((a, b) => a.name.compareTo(b.name));
    final episodes = <PlayEpisode>[
      for (final v in sorted)
        PlayEpisode(
          name: _titleOf(v.name),
          url: '',
          panProvider: 'quark',
          panFid: v.fid,
          panFileName: v.name,
        ),
    ];
    final vod = VodItem(
      id: 'pan:${_crumbs.last.$1}:$title',
      siteKey: 'pan_local',
      siteName: '夸克网盘',
      title: title,
      remarks: '${episodes.length} 集',
      playSources: [PlaySource(name: '夸克网盘', episodes: episodes)],
    );
    widget.onPlayVod(vod);
  }

  Future<void> _promptRename(QuarkFileRef file) async {
    final controller = TextEditingController(text: file.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || name == file.name) return;
    try {
      await _ops?.rename(file.fid, name);
      _load(_crumbs.last.$1);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('重命名失败：$e')));
    }
  }

  Future<void> _confirmDelete(QuarkFileRef file) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除'),
        content: Text('确定删除「${file.name}」？删除后可在网盘回收站找回。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _ops?.deleteFiles([file.fid]);
      _load(_crumbs.last.$1);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：$e')));
    }
  }

  Future<void> _newFolder() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建文件夹'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    try {
      await _ops?.mkdir(_crumbs.last.$1, name);
      _load(_crumbs.last.$1);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('新建失败：$e')));
    }
  }

  void _showActions(QuarkFileRef file) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(file.name), subtitle: Text(file.isDir ? '文件夹' : '视频')),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('重命名'),
              onTap: () {
                Navigator.pop(ctx);
                _promptRename(file);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('删除'),
              onTap: () {
                Navigator.pop(ctx);
                _confirmDelete(file);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final folders = _files.where((e) => e.isDir).toList();
    final groups = _groupedVideos;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (_crumbs.length > 1)
                IconButton(
                  onPressed: _goBack,
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
              Expanded(
                child: Text(
                  _crumbs.map((e) => e.$2).join(' / '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: CupoTheme.textStyle(
                    color: CupoTheme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: _wall ? '切换列表' : '切换海报墙',
                onPressed: () => setState(() => _wall = !_wall),
                icon: Icon(_wall ? Icons.view_list_rounded : Icons.grid_view_rounded),
              ),
              IconButton(
                tooltip: '新建文件夹',
                onPressed: _newFolder,
                icon: const Icon(Icons.create_new_folder_outlined),
              ),
              IconButton(
                tooltip: '刷新',
                onPressed: () => _load(_crumbs.last.$1),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          if (_message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                _message,
                style: CupoTheme.textStyle(color: CupoTheme.textMuted, fontSize: 12),
              ),
            ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: CircularProgressIndicator()),
            ),
          Expanded(
            child: !_wall
                ? _buildList(folders, groups)
                : _buildWall(folders, groups),
          ),
        ],
      ),
    );
  }

  Widget _buildList(List<QuarkFileRef> folders, Map<String, List<QuarkFileRef>> groups) {
    return ListView(
      children: [
        for (final f in folders)
          ListTile(
            leading: const Icon(Icons.folder_rounded),
            title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: const Text('文件夹'),
            onTap: () => _openFolder(f),
            onLongPress: () => _showActions(f),
          ),
        for (final entry in groups.entries)
          ListTile(
            leading: const Icon(Icons.movie_rounded),
            title: Text(entry.key, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${entry.value.length} 个视频'),
            onTap: () => _playGroup(entry.key, entry.value),
            onLongPress: () => _showActions(entry.value.first),
          ),
      ],
    );
  }

  Widget _buildWall(List<QuarkFileRef> folders, Map<String, List<QuarkFileRef>> groups) {
    final items = <Widget>[
      for (final f in folders) _wallCard(f.name, '', '文件夹', () => _openFolder(f), () => _showActions(f)),
      for (final entry in groups.entries)
        _wallCard(
          entry.key,
          _posters[entry.key] ?? '',
          '${entry.value.length} 集',
          () => _playGroup(entry.key, entry.value),
          () => _showActions(entry.value.first),
        ),
    ];
    if (items.isEmpty) {
      return Center(
        child: Text(
          '这个目录里没有内容',
          style: CupoTheme.textStyle(color: CupoTheme.textMuted, fontSize: 13),
        ),
      );
    }
    return GridView.builder(
      itemCount: items.length,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 0.62,
        crossAxisSpacing: 12,
        mainAxisSpacing: 14,
      ),
      itemBuilder: (_, i) => items[i],
    );
  }

  Widget _wallCard(
    String title,
    String poster,
    String badge,
    VoidCallback onTap,
    VoidCallback onLongPress,
  ) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 2 / 3,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Container(color: const Color(0xFF1A1D24)),
                  if (poster.isNotEmpty)
                    Image.network(
                      poster,
                      fit: BoxFit.cover,
                      headers: const {
                        'Referer': 'https://m.douban.com/',
                        'User-Agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X)',
                      },
                      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                    )
                  else
                    const Center(
                      child: Icon(Icons.movie_filter_outlined, color: Colors.white24, size: 32),
                    ),
                  Positioned(
                    left: 6,
                    bottom: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(badge, style: const TextStyle(color: Colors.white, fontSize: 10)),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: CupoTheme.textStyle(color: CupoTheme.textPrimary, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
