import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/services/desktop_lyric_service.dart' show parseLyricOffMainThread;
import '../../core/services/lyric_translation_service.dart';
import '../../core/utils/lyric_pronunciation.dart';
import '../../data/models/song.dart';
import '../../providers/kugou_provider.dart';
import '../../providers/favorites_provider.dart';
import '../../providers/local_favorites_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/listen_together_provider.dart';
import '../../widgets/apple_lyrics/models/lyric_line.dart';
import '../../widgets/apple_lyrics/parsers/lyric_parser_chain.dart';
import '../../widgets/md3_lyric_preferences.dart';
import '../../widgets/song_playlist_dialog.dart';
import '../../widgets/player_artwork_image.dart';
import '../../widgets/player_playlist_view.dart';
import '../listen_together/room_page.dart';
import '../settings/equalizer_settings_page.dart';
import 'comments_view.dart';
import 'dlna_cast_sheet.dart';
import 'lyrics_view.dart';
import 'lyrics_share/lyrics_share_page.dart';
import 'mv_player_page.dart';
import 'sleep_timer_sheet.dart';
import 'song_info_page.dart';
import 'speed_picker_sheet.dart';

/// 酷狗风格播放页（BitoneChao 自用版）。
///
/// 按网页原型 `preview-md3/index.html#player` 复刻：
/// - 顶栏：收起箭头 + 左对齐歌名/歌手 + 标准音质 + ⋯
/// - 中间：方形大封面 + 三行大字歌词（当前行高亮）
/// - 底部控制区上方：左「词」（收起/展开歌词），右 麦克风（伴奏）+ 齿轮（更多功能）
/// - 进度条 + 时间（剩余以 -m:ss 显示）
/// - 控制栏：循环 / 上一首 / 大播放键 / 下一首 / 播放列表
///
/// 原版底部 4 个按钮已取消：歌词 → 「词」；播放列表 → 控制栏最右；
/// 评论 → 齿轮面板；唱片 → 封面常驻主界面。
class KugouFullPlayer extends StatefulWidget {
  const KugouFullPlayer({super.key});

  @override
  State<KugouFullPlayer> createState() => _KugouFullPlayerState();
}

class _KugouFullPlayerState extends State<KugouFullPlayer> {
  PlayerProvider? _player;
  String? _lyricSongId;
  List<LyricLine> _lines = const [];
  String _lyricRaw = '';
  bool _loadingLyrics = false;
  bool _lyricsFull = false;
  int _lyricReq = 0;
  bool _hasTranslation = false;
  bool _hasRoma = false;
  bool _translating = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 「音」与「译」互斥：修复旧版本可能留下的「两个都开」状态（保翻译）。
    final lyricPrefs = Md3LyricPreferences.instance;
    if (lyricPrefs.showAuxiliary && lyricPrefs.showPronunciation) {
      unawaited(lyricPrefs.setShowPronunciation(false));
    }
    final p = context.read<PlayerProvider>();
    if (!identical(_player, p)) {
      _player?.removeListener(_onPlayerChanged);
      _player = p;
      p.addListener(_onPlayerChanged);
      _syncLyrics();
    }
  }

  @override
  void dispose() {
    _player?.removeListener(_onPlayerChanged);
    super.dispose();
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    _syncLyrics();
    setState(() {});
  }

  void _syncLyrics() {
    final song = _player?.currentSong;
    if (song == null) return;
    if (song.id == _lyricSongId) return;
    _lyricSongId = song.id;
    unawaited(_loadLyrics(song));
  }

  Future<void> _loadLyrics(Song song) async {
    final req = ++_lyricReq;
    setState(() {
      _lines = const [];
      _lyricRaw = '';
      _loadingLyrics = true;
      _translating = false;
    });
    try {
      final kugou = context.read<KugouProvider>();
      final lyric = await kugou.getLyric(
        song.id,
        songName: song.title,
        durationMs: song.duration.inMilliseconds,
        albumAudioId: song.albumAudioId,
      );
      if (!mounted || req != _lyricReq) return;
      final raw = lyric?.displayLyric ?? '';
      var parsed = const <LyricLine>[];
      if (raw.trim().isNotEmpty) {
        try {
          // 带上翻译 / 罗马音，解析成带 words 逐字时间戳的 LyricLine。
          parsed = await parseLyricOffMainThread(
            raw,
            translationText: lyric?.translatedContent,
            romaText: lyric?.romaContent,
          );
        } catch (_) {
          parsed = LyricParserChain.parse(raw);
        }
      }
      if (!mounted || req != _lyricReq) return;
      final lines =
          parsed.where((l) => l.text.trim().isNotEmpty).toList(growable: false);
      setState(() {
        _lines = lines;
        _hasTranslation =
            lines.any((l) => (l.translation ?? '').trim().isNotEmpty);
        _hasRoma = lines
            .any((l) => LyricPronunciation.lineReading(l).trim().isNotEmpty);
        _lyricRaw = raw;
        _loadingLyrics = false;
      });
      // 开了「译」但酷狗没带翻译 → 用机翻兜底。
      if (lines.isNotEmpty &&
          !_hasTranslation &&
          Md3LyricPreferences.instance.showAuxiliary) {
        unawaited(_ensureAutoTranslation());
      }
    } catch (_) {
      if (!mounted || req != _lyricReq) return;
      setState(() {
        _lines = const [];
        _lyricRaw = '';
        _loadingLyrics = false;
      });
    }
  }

  /// 「译」没有酷狗自带翻译时的兜底：逐行机器翻译成中文（MyMemory 免费接口）。
  /// 结果写回 `_lines[i].translation`，三行歌词与整页 LyricsView 同时生效。
  Future<void> _ensureAutoTranslation() async {
    if (_translating || _lines.isEmpty) return;
    final req = _lyricReq;
    final missing = <int, String>{};
    for (var i = 0; i < _lines.length; i++) {
      final line = _lines[i];
      if ((line.translation ?? '').trim().isNotEmpty) continue;
      if (line.text.trim().isEmpty) continue;
      missing[i] = line.text;
    }
    if (missing.isEmpty) return;
    _translating = true;
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('正在翻译歌词…')));
    }
    Map<int, String> result = const {};
    try {
      result = await LyricTranslationService.translateLines(missing);
    } catch (_) {}
    if (!mounted) {
      _translating = false;
      return;
    }
    if (req != _lyricReq) {
      _translating = false;
      return;
    }
    setState(() {
      _translating = false;
      if (result.isNotEmpty) {
        _lines = [
          for (var i = 0; i < _lines.length; i++)
            result.containsKey(i) &&
                    (_lines[i].translation ?? '').trim().isEmpty
                ? _lines[i].copyWith(translation: result[i])
                : _lines[i],
        ];
        _hasTranslation = true;
      }
    });
    if (result.isEmpty) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('翻译失败，请检查网络')),
      );
    }
  }

  int _currentLineIndex(int ms) {
    if (_lines.isEmpty) return -1;
    var lo = 0;
    var hi = _lines.length - 1;
    var ans = 0;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (_lines[mid].startTime <= ms) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  String _fmt(Duration d) {
    final t = d.isNegative ? Duration.zero : d;
    final m = t.inMinutes;
    final s = t.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PlayerProvider>();
    final scheme = Theme.of(context).colorScheme;
    final song = p.currentSong;
    final tint = Color.alphaBlend(
      scheme.primary.withValues(alpha: 0.10),
      scheme.surface,
    );

    return Scaffold(
      backgroundColor: scheme.surface,
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0, 0.46, 1],
            colors: [tint, scheme.surface, scheme.surface],
          ),
        ),
        child: SafeArea(
          child: song == null
              ? _buildEmpty(context, scheme)
              : Column(
                  children: [
                    _buildTopBar(context, p, song, scheme),
                    Expanded(
                      child: _lyricsFull
                          ? _buildFullLyrics(p)
                          : Center(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.symmetric(horizontal: 18),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _buildCover(song),
                                    const SizedBox(height: 16),
                                    GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () => setState(() => _lyricsFull = true),
                                      child: _buildLyrics(p, scheme),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                    ),
                    _buildAuxToggles(scheme),
                    _buildToolsRow(context, p, scheme),
                    _buildProgress(p, scheme),
                    _buildControls(context, p, scheme),
                    const SizedBox(height: 6),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildEmpty(BuildContext context, ColorScheme scheme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.music_note, size: 48, color: scheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text('还没有正在播放的歌曲', style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Text('返回'),
          ),
        ],
      ),
    );
  }

  // ==================== 顶栏 ====================

  Widget _buildTopBar(
    BuildContext context,
    PlayerProvider p,
    Song song,
    ColorScheme scheme,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 0, 2, 0),
      child: Row(
        children: [
          IconButton(
            tooltip: '收起',
            onPressed: () => Navigator.of(context).maybePop(),
            icon: Icon(Icons.keyboard_arrow_down, color: scheme.onSurface),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  song.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  song.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(100),
            ),
            child: Text(
              '标准音质',
              style: TextStyle(fontSize: 10, color: scheme.onPrimaryContainer),
            ),
          ),
          IconButton(
            tooltip: '更多',
            onPressed: () => _openToolsSheet(p),
            icon: Icon(Icons.more_horiz, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  // ==================== 封面 ====================

  Widget _buildCover(Song song) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(26),
      child: SizedBox(
        width: 238,
        height: 238,
        child: PlayerArtworkImage(
          artworkUri: song.artworkUri,
          fit: BoxFit.cover,
          highResolution: true,
        ),
      ),
    );
  }

  // ==================== 三行歌词 ====================

  /// 当前行可显示的副行：「译」（翻译）与「音」（音译读音）各自独立开关，
  /// 可同时显示。副行都是浅灰小字，排在当前行下面。
  List<String> _auxLinesFor(LyricLine line) {
    final prefs = Md3LyricPreferences.instance;
    final out = <String>[];
    if (prefs.showAuxiliary) {
      final t = (line.translation ?? '').trim();
      if (t.isNotEmpty) out.add(line.translation!);
    }
    if (prefs.showPronunciation) {
      final r = LyricPronunciation.lineReading(line).trim();
      if (r.isNotEmpty) out.add(r);
    }
    return out;
  }

  Widget _buildLyrics(PlayerProvider p, ColorScheme scheme) {
    return ListenableBuilder(
      listenable: Md3LyricPreferences.instance,
      builder: (context, _) {
        return ValueListenableBuilder<Duration>(
          valueListenable: p.positionNotifier,
          builder: (context, pos, _) {
            final i = _currentLineIndex(pos.inMilliseconds);
            final hasLine = _lines.isNotEmpty && i >= 0;
            final curLine = hasLine ? _lines[i] : null;
            final prev = hasLine && i > 0 ? _lines[i - 1].text : '';
            final next =
                hasLine && i + 1 < _lines.length ? _lines[i + 1].text : '';
            final curText = hasLine
                ? _lines[i].text
                : (_loadingLyrics ? '歌词加载中…' : '暂无歌词');
            final auxLines =
                curLine != null ? _auxLinesFor(curLine) : const <String>[];
            final normal = TextStyle(
              fontSize: 13.5,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
              height: 1.5,
            );
            final curStyle = TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: scheme.primary,
              height: 1.5,
            );
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (prev.isNotEmpty)
                  Text(prev, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: normal),
                if (prev.isNotEmpty) const SizedBox(height: 2),
                if (curLine != null)
                  _KaraokeLine(
                    key: ValueKey(curLine.startTime),
                    line: curLine,
                    positionListenable: p.positionNotifier,
                    isPlaying: p.isPlaying,
                    style: curStyle,
                  )
                else
                  Text(
                    curText,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: curStyle,
                  ),
                for (final aux in auxLines) ...[
                  const SizedBox(height: 2),
                  Text(
                    aux,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
                    ),
                  ),
                ],
                if (next.isNotEmpty) const SizedBox(height: 2),
                if (next.isNotEmpty)
                  Text(next, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: normal.copyWith(color: scheme.onSurfaceVariant.withValues(alpha: 0.8))),
              ],
            );
          },
        );
      },
    );
  }

  /// 整面歌词（点「词」后显示）：封面隐藏，使用旧版 LyricsView
  /// （逐字高亮 / 翻译·罗马音 / 点歌词跳转等能力交给它）。
  Widget _buildFullLyrics(PlayerProvider p) {
    if (_loadingLyrics) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_lyricRaw.trim().isEmpty) {
      return Center(
        child: Text(
          '暂无歌词',
          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );
    }
    return LyricsView(
      lyrics: _lyricRaw,
      parsedLyrics: _lines,
      position: Duration.zero,
      positionListenable: p.positionNotifier,
      onSeek: (d) => p.seek(d),
    );
  }

  // ==================== 词 / 麦克风 / 齿轮 ====================

  Widget _buildToolsRow(BuildContext context, PlayerProvider p, ColorScheme scheme) {
    final active = p.accompanyActive;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          TextButton(
            onPressed: () => setState(() => _lyricsFull = !_lyricsFull),
            child: Text(
              '词',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: _lyricsFull ? scheme.primary : scheme.onSurfaceVariant,
              ),
            ),
          ),
          const Spacer(),
          _buildLikeButton(context, p, scheme),
          IconButton(
            tooltip: '评论',
            onPressed: () => _openComments(context, p),
            icon: Icon(
              Icons.chat_bubble_outline,
              size: 20,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
          ),
          IconButton(
            tooltip: active ? '关闭伴奏' : '伴奏',
            onPressed: () => p.toggleAccompany(),
            icon: Icon(
              Icons.mic,
              size: 20,
              color: active ? scheme.primary : scheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
          ),
          IconButton(
            tooltip: '更多功能',
            onPressed: () => _openToolsSheet(p),
            icon: Icon(Icons.settings, size: 20, color: scheme.onSurfaceVariant.withValues(alpha: 0.6)),
          ),
        ],
      ),
    );
  }

  /// 「译」（翻译）与「音」（音译/读音）两个独立开关，上下排列放在「词」所在
  /// 行的上方，不挤占工具栏的按钮。各自切 Md3LyricPreferences 的持久化开关，
  /// 三行歌词与整页 LyricsView 都会跟着显示/隐藏对应副行。
  Widget _buildAuxToggles(ColorScheme scheme) {
    final prefs = Md3LyricPreferences.instance;
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildAuxToggle(
              context: context,
              scheme: scheme,
              icon: Icons.record_voice_over,
              label: '音',
              hintOn: '隐藏音译',
              hintOff: '显示音译',
              emptyHint: '这首歌暂无音译',
              on: prefs.showPronunciation,
              available: _hasRoma,
              onChanged: (v) async {
                await prefs.setShowPronunciation(v);
                if (v) await prefs.setShowAuxiliary(false);
              },
            ),
            _buildAuxToggle(
              context: context,
              scheme: scheme,
              icon: Icons.translate,
              label: '翻译',
              hintOn: '隐藏翻译',
              hintOff: '显示翻译',
              emptyHint: '这首歌暂无翻译',
              on: prefs.showAuxiliary,
              available: _lines.isNotEmpty,
              onChanged: (v) async {
                await prefs.setShowAuxiliary(v);
                if (v) {
                  await prefs.setShowPronunciation(false);
                  unawaited(_ensureAutoTranslation());
                }
              },
            ),
          ],
        );
      },
    );
  }

  Widget _buildAuxToggle({
    required BuildContext context,
    required ColorScheme scheme,
    required IconData icon,
    required String label,
    required String hintOn,
    required String hintOff,
    required String emptyHint,
    required bool on,
    required bool available,
    required Future<void> Function(bool) onChanged,
  }) {
    final accent = on && available;
    final color = accent
        ? scheme.primary
        : scheme.onSurfaceVariant.withValues(alpha: 0.65);
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 12, top: 2),
        child: Tooltip(
          message: on ? hintOn : hintOff,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () {
              if (!available) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(emptyHint)),
                );
                return;
              }
              onChanged(!on);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: color),
                  const SizedBox(width: 4),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: color,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ==================== 喜欢 / 评论（进度条上方） ====================

  Widget _buildLikeButton(BuildContext context, PlayerProvider p, ColorScheme scheme) {
    final song = p.currentSong;
    if (song == null || !song.supportsLibraryWrite) {
      return const SizedBox(width: 34);
    }
    final isOnline = song.isOnline;
    final fav = isOnline
        ? context.watch<FavoritesProvider>().isFavorite(song.id)
        : context.watch<LocalFavoritesProvider>().isFavorite(song.id);
    return IconButton(
      tooltip: fav ? '取消喜欢' : '喜欢',
      onPressed: () {
        if (isOnline) {
          context.read<FavoritesProvider>().toggleFavorite(song);
        } else {
          context.read<LocalFavoritesProvider>().toggleFavorite(song.id);
        }
      },
      icon: Icon(
        fav ? Icons.favorite : Icons.favorite_border,
        size: 20,
        color: fav ? scheme.error : scheme.onSurfaceVariant.withValues(alpha: 0.6),
      ),
    );
  }

  void _openComments(BuildContext context, PlayerProvider p) {
    final song = p.currentSong;
    if (song == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('评论')),
          body: CommentsView(
            songHash: song.id,
            song: song,
            albumAudioId: song.albumAudioId,
            artworkUri: song.artworkUri,
          ),
        ),
      ),
    );
  }

  // ==================== 进度条 ====================

  Widget _buildProgress(PlayerProvider p, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 0),
      child: ValueListenableBuilder<Duration>(
        valueListenable: p.positionNotifier,
        builder: (context, pos, _) {
          final dur = p.duration ?? Duration.zero;
          final totalMs = dur.inMilliseconds;
          final curMs = totalMs <= 0 ? 0 : pos.inMilliseconds.clamp(0, totalMs);
          final frac = totalMs <= 0 ? 0.0 : curMs / totalMs;
          final remain = dur - pos;
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LayoutBuilder(
                builder: (context, cons) {
                  final w = cons.maxWidth;
                  void doSeek(double dx) {
                    if (totalMs <= 0) return;
                    final ms = (dx / w * totalMs).round().clamp(0, totalMs);
                    p.seek(Duration(milliseconds: ms));
                  }
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (d) => doSeek(d.localPosition.dx),
                    onHorizontalDragUpdate: (d) => doSeek(d.localPosition.dx),
                    child: SizedBox(
                      height: 18,
                      child: Stack(
                        children: [
                          Positioned(
                            left: 0, right: 0, top: 7.5,
                            child: Container(
                              height: 3,
                              decoration: BoxDecoration(
                                color: scheme.outlineVariant.withValues(alpha: 0.6),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                          Positioned(
                            left: 0, width: (w * frac).clamp(0.0, w), top: 7.5,
                            child: Container(
                              height: 3,
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                          Positioned(
                            left: (w * frac - 4).clamp(0.0, w - 8), top: 5,
                            child: Container(
                              width: 8, height: 8,
                              decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              Row(
                children: [
                  Text(_fmt(pos), style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant)),
                  const Spacer(),
                  Text('-${_fmt(remain)}', style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant)),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  // ==================== 控制栏 ====================

  Widget _buildControls(BuildContext context, PlayerProvider p, ColorScheme scheme) {
    final playing = p.isPlaying;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            tooltip: _playModeLabel(p),
            onPressed: () => _cycleThreeModes(p),
            icon: Icon(_playModeIcon(p), size: 22, color: scheme.onSurface),
          ),
          IconButton(
            tooltip: '上一首',
            onPressed: () => p.previous(),
            icon: Icon(Icons.skip_previous, size: 28, color: scheme.onSurface),
          ),
          GestureDetector(
            onTap: () => playing ? p.pause() : p.resume(),
            child: Container(
              width: 62,
              height: 62,
              decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
              child: Icon(
                playing ? Icons.pause : Icons.play_arrow,
                size: 32,
                color: scheme.onPrimary,
              ),
            ),
          ),
          IconButton(
            tooltip: '下一首',
            onPressed: () => p.next(),
            icon: Icon(Icons.skip_next, size: 28, color: scheme.onSurface),
          ),
          IconButton(
            tooltip: '播放列表',
            onPressed: () => _openPlaylistSheet(p),
            icon: Icon(Icons.queue_music, size: 22, color: scheme.onSurface),
          ),
        ],
      ),
    );
  }

  // ==================== 更多功能（齿轮面板） ====================

  void _openToolsSheet(PlayerProvider p) {
    final scheme = Theme.of(context).colorScheme;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: scheme.surface,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;

        void toast(String msg) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
        }

        Widget item(IconData icon, String label, VoidCallback onTap) {
          return InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 22, color: cs.onSurface),
                  const SizedBox(height: 5),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          );
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text('更多功能', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ),
                const SizedBox(height: 6),
                GridView.count(
                  crossAxisCount: 4,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 4,
                  childAspectRatio: 0.95,
                  children: [
                    item(Icons.graphic_eq, '均衡器', () {
                      Navigator.pop(ctx);
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => const EqualizerSettingsPage()),
                      );
                    }),
                    item(Icons.playlist_add, '加入歌单', () {
                      final song = p.currentSong;
                      Navigator.pop(ctx);
                      if (song != null) showSongPlaylistDialog(context, song);
                    }),
                    item(Icons.videocam_outlined, 'MV', () {
                      final song = p.currentSong;
                      Navigator.pop(ctx);
                      if (song == null) return;
                      if (!song.isOnline) {
                        toast('本地歌曲没有 MV');
                        return;
                      }
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => MvPlayerPage(song: song)),
                      );
                    }),
                    item(Icons.share_outlined, '分享', () {
                      Navigator.pop(ctx);
                      final song = p.currentSong;
                      if (song == null) return;
                      if (_lines.isEmpty) {
                        toast('暂无歌词可分享');
                        return;
                      }
                      showLyricsSharePage(
                        context: context,
                        song: song,
                        lyrics: _lines,
                        initialIndex: _currentLineIndex(p.positionNotifier.value.inMilliseconds),
                      );
                    }),
                    item(Icons.download_outlined, '下载', () {
                      Navigator.pop(ctx);
                      toast('这个版本没有下载功能');
                    }),
                    item(Icons.info_outline, '歌曲信息', () {
                      Navigator.pop(ctx);
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => const SongInfoPage()),
                      );
                    }),
                    item(Icons.bedtime_outlined, '睡眠定时', () {
                      Navigator.pop(ctx);
                      showSleepTimerSheet(context: context, player: p);
                    }),
                    item(Icons.speed, '倍速', () {
                      Navigator.pop(ctx);
                      showSpeedPickerDialog(
                        context: context,
                        currentSpeed: p.speed,
                        onSelected: p.setSpeed,
                      );
                    }),
                    item(Icons.headphones, '一起听', () {
                      Navigator.pop(ctx);
                      final session = context.read<ListenTogetherProvider>().session;
                      if (session == null) {
                        toast('还没有一起听房间');
                        return;
                      }
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => RoomPage(roomId: session.roomId)),
                      );
                    }),
                    item(Icons.cast, '投屏', () {
                      Navigator.pop(ctx);
                      showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => const DlnaCastSheet(),
                      );
                    }),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
  // ==================== 播放列表面板（旧版完整：排序/编辑/删除/撤销） ====================

  void _openPlaylistSheet(PlayerProvider p) {
    final anchor = PlaylistScrollAnchor();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.72,
          child: PlayerPlaylistView(scrollAnchor: anchor, useAmColors: false),
        ),
      ),
    );
  }

  // ==================== 三态播放模式：列表循环 / 单曲循环 / 随机 ====================

  String _playModeLabel(PlayerProvider p) {
    switch (p.currentPlayMode) {
      case PlayerPlayMode.one:
        return '单曲循环';
      case PlayerPlayMode.shuffle:
        return '随机播放';
      default:
        return '列表循环';
    }
  }

  IconData _playModeIcon(PlayerProvider p) {
    switch (p.currentPlayMode) {
      case PlayerPlayMode.one:
        return Icons.repeat_one;
      case PlayerPlayMode.shuffle:
        return Icons.shuffle;
      default:
        return Icons.repeat;
    }
  }

  Future<void> _cycleThreeModes(PlayerProvider p) async {
    final cur = p.currentPlayMode;
    if (cur == PlayerPlayMode.shuffle) {
      await p.setShuffle(false);
      await p.setLoopMode(AppLoopMode.all);
    } else if (cur == PlayerPlayMode.one) {
      await p.setLoopMode(AppLoopMode.all);
      await p.setShuffle(true);
    } else if (cur == PlayerPlayMode.all) {
      await p.setLoopMode(AppLoopMode.one);
    } else {
      await p.setShuffle(false);
      await p.setLoopMode(AppLoopMode.all);
    }
  }
}

/// 一行歌词的逐字时间：优先用 KRC 的 words 时间戳；没有逐字数据（LRC）时
/// 按整行时长在字符间均摊，保证任何歌词都有「逐字」扫光效果。
List<({int start, int end})> _karaokeCharTimings(LyricLine line) {
  final text = line.text;
  final n = text.length;
  if (n == 0) return const [];
  List<({int start, int end})> uniform() {
    final total = line.duration > 0 ? line.duration : 3000;
    return [
      for (var i = 0; i < n; i++)
        (
          start: line.startTime + total * i ~/ n,
          end: line.startTime + total * (i + 1) ~/ n,
        ),
    ];
  }

  final fallback = uniform();
  if (line.words.isEmpty) return fallback;
  final result = List<({int start, int end})?>.filled(n, null);
  var cursor = 0;
  for (final w in line.words) {
    final units = w.text.codeUnits;
    final count = units.length;
    if (count == 0) continue;
    for (var k = 0; k < count; k++) {
      final code = units[k];
      while (cursor < n && text.codeUnitAt(cursor) != code) {
        final cur = text.codeUnitAt(cursor);
        final isSpace = cur == 0x20 ||
            cur == 0x09 ||
            cur == 0x3000 ||
            cur == 0x0A ||
            cur == 0x0D;
        if (!isSpace) break;
        cursor++;
      }
      if (cursor >= n || text.codeUnitAt(cursor) != code) return fallback;
      final s = w.startTime + (w.duration * k ~/ count);
      final e = w.startTime + (w.duration * (k + 1) ~/ count);
      result[cursor] = (start: s, end: e < s ? s : e);
      cursor++;
    }
  }
  return [for (var i = 0; i < n; i++) result[i] ?? fallback[i]];
}

/// 播放页当前行歌词的逐字扫光：已唱的字用主色，未唱用淡色，正在唱的字平滑过渡。
class _KaraokeLine extends StatefulWidget {
  const _KaraokeLine({
    super.key,
    required this.line,
    required this.positionListenable,
    required this.isPlaying,
    required this.style,
  });

  final LyricLine line;
  final ValueListenable<Duration> positionListenable;
  final bool isPlaying;
  final TextStyle style;

  @override
  State<_KaraokeLine> createState() => _KaraokeLineState();
}

class _KaraokeLineState extends State<_KaraokeLine>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((_) {
      if (mounted) setState(() {});
    });
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant _KaraokeLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying) _syncTicker();
  }

  void _syncTicker() {
    if (widget.isPlaying) {
      if (!_ticker.isActive) _ticker.start();
    } else if (_ticker.isActive) {
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final line = widget.line;
    final text = line.text;
    final ms = widget.positionListenable.value.inMilliseconds;
    final timings = _karaokeCharTimings(line);
    final base = widget.style;
    final mainColor = base.color ?? const Color(0xFF000000);
    final dimColor = mainColor.withValues(alpha: 0.30);
    final spans = <InlineSpan>[];
    for (var i = 0; i < text.length; i++) {
      final t = timings[i];
      double f;
      if (ms <= t.start) {
        f = 0;
      } else if (ms >= t.end) {
        f = 1;
      } else {
        f = (ms - t.start) / (t.end - t.start);
      }
      spans.add(TextSpan(
        text: text[i],
        style: base.copyWith(color: Color.lerp(dimColor, mainColor, f)),
      ));
    }
    return Text.rich(
      TextSpan(children: spans),
      textAlign: TextAlign.center,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}
