import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// 歌词「译」的兜底机器翻译。
///
/// 酷狗的翻译来自 KRC 的 `[language:...]` 块，不是每首歌都有。没有时用
/// MyMemory 免费接口逐行翻译成中文（无需 key）。纯中文行直接以原文作为译文
/// （满足「中文歌词也显示中文译文」的需求）。结果按原文做内存缓存。
class LyricTranslationService {
  LyricTranslationService._();

  /// 原文 → 中文译文 的会话内缓存（同句可跨歌复用）。
  static final Map<String, String> _cache = <String, String>{};

  /// 同句的并发请求去重。
  static final Map<String, Future<String?>> _inflight =
      <String, Future<String?>>{};

  static const int _maxConcurrent = 4;

  static final RegExp _kana = RegExp(r'[\u3040-\u30FF]');
  static final RegExp _hangul = RegExp(r'[\uAC00-\uD7AF\u1100-\u11FF]');
  static final RegExp _cjk = RegExp(r'[\u3400-\u4DBF\u4E00-\u9FFF]');

  /// 大致判断源语言：有假名 → 日语；有谚文 → 韩语；只有汉字 → 中文；
  /// 其余（拉丁字母等）→ 英语。
  static String _sourceLang(String text) {
    if (_kana.hasMatch(text)) return 'ja';
    if (_hangul.hasMatch(text)) return 'ko';
    if (_cjk.hasMatch(text)) return 'zh-CN';
    return 'en';
  }

  /// 批量翻译：[lines] 是 「行下标 → 原文」。返回成功译出的「行下标 → 中文」。
  /// 单行失败不会影响其他行（失败的行直接不出现在返回值里）。
  static Future<Map<int, String>> translateLines(Map<int, String> lines) async {
    final out = <int, String>{};
    final pending = <int>[];
    for (final e in lines.entries) {
      final text = e.value.trim();
      if (text.isEmpty) continue;
      final cached = _cache[text];
      if (cached != null) {
        out[e.key] = cached;
        continue;
      }
      if (_sourceLang(text) == 'zh-CN') {
        // 原文已是中文：直接用原文作为中文译文。
        _cache[text] = text;
        out[e.key] = text;
        continue;
      }
      pending.add(e.key);
    }
    if (pending.isEmpty) return out;

    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        if (cursor >= pending.length) return;
        final key = pending[cursor++];
        final text = lines[key]!.trim();
        final t = await _translateOne(text);
        if (t != null && t.isNotEmpty) {
          _cache[text] = t;
          out[key] = t;
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < _maxConcurrent; i++) worker(),
    ]);
    return out;
  }

  static Future<String?> _translateOne(String text) {
    final existing = _inflight[text];
    if (existing != null) return existing;
    final f = _request(text).whenComplete(() => _inflight.remove(text));
    _inflight[text] = f;
    return f;
  }

  static Future<String?> _request(String text) async {
    final lang = _sourceLang(text);
    final uri = Uri.parse('https://api.mymemory.translated.net/get').replace(
      queryParameters: {'q': text, 'langpair': '$lang|zh-CN'},
    );
    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(utf8.decode(resp.bodyBytes));
      if (json is! Map) return null;
      final data = json['responseData'];
      if (data is! Map) return null;
      final t = (data['translatedText'] ?? '').toString().trim();
      if (t.isEmpty) return null;
      final upper = t.toUpperCase();
      if (upper.contains('MYMEMORY WARNING') || upper.contains('QUERY LENGTH')) {
        return null;
      }
      return t;
    } catch (_) {
      return null;
    }
  }
}
