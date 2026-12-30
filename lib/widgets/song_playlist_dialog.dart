import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/utils/app_toast.dart';
import '../data/models/song.dart';
import '../providers/favorites_provider.dart';
import '../services/kugou_api/kugou_api_client.dart';
import 'add_to_playlist_dialog.dart' show loadUserPlaylistsSorted;
import 'smart_artwork_image.dart';

/// 「加入歌单」成员管理对话框。
///
/// 与旧版「添加到歌单」（点一个歌单就添加、已在其中则提示）不同：
/// 这里列出全部自建歌单并标出**当前歌曲是否已在其中**（勾选态），
/// 用户可以勾上新歌单、也可以取消原来所在的歌单，最后点「保存」一次性生效。
Future<void> showSongPlaylistDialog(BuildContext context, Song song) async {
  final api = KugouApiClient();
  if (!api.isLoggedIn) {
    showToast('请先登录', long: true);
    return;
  }
  if (!song.supportsLibraryWrite) {
    showToast('云盘歌曲不支持添加到歌单', long: true);
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) => _SongPlaylistDialog(song: song),
  );
}

class _PlaylistEntry {
  _PlaylistEntry({
    required this.listid,
    required this.name,
    required this.songCount,
    this.coverUrl,
    required this.selected,
    required this.original,
    this.fileId,
  });

  final String listid;
  final String name;
  final int songCount;
  final String? coverUrl;
  bool selected;
  final bool original;
  String? fileId;
}

class _SongPlaylistDialog extends StatefulWidget {
  const _SongPlaylistDialog({required this.song});
  final Song song;

  @override
  State<_SongPlaylistDialog> createState() => _SongPlaylistDialogState();
}

class _SongPlaylistDialogState extends State<_SongPlaylistDialog> {
  bool _loading = true;
  bool _saving = false;
  String? _error;
  List<_PlaylistEntry> _entries = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<_PlaylistEntry?> _checkOne(KugouApiClient api, Map<String, dynamic> pl) async {
    final listid = (pl['listid'] ?? pl['list_id'] ?? '').toString();
    if (listid.isEmpty) return null;
    final gid = (pl['global_collection_id'] ?? '').toString();
    final lookup = gid.isNotEmpty ? gid : listid;
    var member = false;
    String? fileId;
    try {
      final tracks = await api.getPlaylistTrackAll(id: lookup, page: 1, pagesize: 100);
      if (tracks != null) {
        for (final t in tracks) {
          if (t.hash.toLowerCase() == widget.song.id.toLowerCase()) {
            member = true;
            fileId = t.fileId?.toString();
            break;
          }
        }
      }
    } catch (_) {}
    return _PlaylistEntry(
      listid: listid,
      name: (pl['name'] ?? pl['specialname'] ?? '未知歌单').toString(),
      songCount: (pl['songCount'] is num) ? (pl['songCount'] as num).toInt() : 0,
      coverUrl: pl['coverUrl']?.toString(),
      selected: member,
      original: member,
      fileId: fileId,
    );
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = KugouApiClient();
      final lists = await loadUserPlaylistsSorted(api);
      if (lists == null) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = '获取歌单失败';
        });
        return;
      }
      final entries = await Future.wait(lists.map((pl) => _checkOne(api, pl)));
      if (!mounted) return;
      setState(() {
        _entries = entries.whereType<_PlaylistEntry>().toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '获取歌单失败';
      });
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final fav = context.read<FavoritesProvider>();
    int added = 0;
    int removed = 0;
    int failed = 0;
    for (final e in _entries) {
      if (e.selected == e.original) continue;
      try {
        if (e.selected) {
          final r = await fav.addTrackToPlaylist(e.listid, widget.song);
          if (r != null) {
            added++;
          } else {
            failed++;
          }
        } else {
          final fid = e.fileId ?? '';
          if (fid.isEmpty) {
            failed++;
            continue;
          }
          final r = await fav.removeTrackFromPlaylist(e.listid, fid);
          if (r != null) {
            removed++;
          } else {
            failed++;
          }
        }
      } catch (_) {
        failed++;
      }
    }
    if (!mounted) return;
    Navigator.of(context).pop();
    final parts = <String>[];
    if (added > 0) parts.add('加入 $added 个歌单');
    if (removed > 0) parts.add('移出 $removed 个歌单');
    if (parts.isEmpty && failed == 0) {
      showToast('没有改动');
    } else {
      final msg = parts.isEmpty ? '保存失败' : '已保存：${parts.join('，')}';
      showToast(failed > 0 ? '$msg（$failed 个失败）' : msg, long: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget body;
    if (_loading) {
      body = const SizedBox(
        width: 320,
        height: 180,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('正在检查歌单…'),
            ],
          ),
        ),
      );
    } else if (_error != null) {
      body = SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            const SizedBox(height: 12),
            TextButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    } else if (_entries.isEmpty) {
      body = const SizedBox(width: 280, height: 100, child: Center(child: Text('暂无歌单，请先在酷狗客户端创建歌单')));
    } else {
      body = SizedBox(
        width: 330,
        height: 380,
        child: ListView.builder(
          itemCount: _entries.length,
          itemBuilder: (context, i) {
            final e = _entries[i];
            void toggle() {
              if (_saving) return;
              setState(() => e.selected = !e.selected);
            }

            return InkWell(
              onTap: toggle,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  children: [
                    SmartArtworkImage(
                      artworkUri: e.coverUrl,
                      size: 40,
                      borderRadius: 6,
                    ),
                    const SizedBox(width: 4),
                    SizedBox(
                      width: 30,
                      height: 30,
                      child: Checkbox(
                        value: e.selected,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        onChanged: _saving ? null : (v) => setState(() => e.selected = v ?? false),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          Text('${e.songCount} 首', style: const TextStyle(fontSize: 12)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    }

    return AlertDialog(
      title: const Text('加入歌单'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '勾选 = 歌曲在这个歌单里；取消勾选会从该歌单移除，点「保存」生效。',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          body,
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: (_loading || _saving || _error != null) ? null : _save,
          child: Text(_saving ? '保存中…' : '保存'),
        ),
      ],
    );
  }
}
