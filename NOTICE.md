# NOTICE · 修改说明

本仓库 **BitoneChao** 是基于 [zzyoxml/md3Music](https://github.com/zzyoxml/md3Music) 的衍生作品。
上游项目采用 **GNU Affero General Public License v3.0 (AGPL-3.0)**，本仓库同样以 AGPL-3.0 发布，
上游的 `LICENSE` 原文保留在仓库根目录。

- 上游仓库：https://github.com/zzyoxml/md3Music
- 上游分支：`rust-local-force`
- 修改开始日期：2026-12-29
- 本仓库不包含上游的 `.github/` CI 工作流（push 时不会触发上游的自动发布）
- 本仓库不包含上游 `img/` 里的旧版界面截图（界面已改，旧图不再对应）

## 主要修改列表（2026-12-29 ~ 2026-12-30）

- **品牌**：应用名 / 界面文案 `MD3Music` → `BitoneChao`。
  启动图标、`assets/images/app_icon.webp`、通知栏小图标改为**自绘原创图形**
  （暖色渐变圆角方块 + 白色 B + 声波条），不含第三方卡通角色。
- **包名（applicationId）**：`com.md3music.md3music` → `com.zbbdcac.bitonechao`
  （`android/app/build.gradle.kts` 的 `md3ApplicationId` 默认值），
  可以和原版 MD3Music 同时安装；namespace / Kotlin 包路径 / MethodChannel 名未变。
- **播放页**：新建酷狗风格播放页（`lib/modules/player/kugou_full_player.dart`）：
  方形圆角封面 + 三行歌词 + 「词」；工具行（喜欢 / 评论 / 麦克风伴奏 / 设置）；
  进度条；上一首 / 播放 / 下一首 / 播放列表。
- **歌词**：
  - 三行歌词与整页歌词（`LyricsView`）都支持 KRC 逐字扫光；LRC 无逐字时间戳时按整行时长均摊。
  - 整页歌词顶部、底部各约 5 行渐隐（`ShaderMask`）。
  - 新增「音」「译」两个互斥开关（`Md3LyricPreferences.showPronunciation` 为新加）：
    - 「音」= 音译/罗马音（酷狗 `romaContent` / KRC `language=1`），整页每句显示；
    - 「译」= 翻译（酷狗 KRC `language=0` 优先），没有时走 MyMemory 免费翻译接口
      逐行机翻成中文（`lib/core/services/lyric_translation_service.dart` 新增）。
    - 副行用浅灰小字显示在歌词下面。
- **桌面歌词**：
  - 锁定时不再加 `FLAG_NOT_TOUCHABLE`，改为**长按约 0.6 秒解锁**；
  - 修复反复开关状态栏/原子岛歌词时旧视图叠加不消失（`onDestroy` 遗漏 `statusLyricView` 移除）；
  - 桌面歌词通知小图标改用自绘剪影。
- **状态栏 / 原子岛歌词**：
  - 新增已唱/未唱颜色设置（`StatusBarLyricView.setColors`）；
  - 字号下限放宽到 10dp，颜色/字号/宽度全部持久化；
  - 删除了之前固定写死的「灵动岛适配」预设（不再强制 10dp/22%/挖孔对齐）。
- **底栏迷你播放条**：新增上一首；新增播放列表按钮；歌词按钮改为一个（短按按保存的模式开关，
  长按弹「桌面歌词 / 原子岛歌词」二选一，互斥）。
- **宝藏库**：原 `LaunchPad` 改名为「宝藏库」，从底部导航 Tab 移出，改在「我的」页进入
  （`TabConfigProvider` 默认隐藏 + 一次性迁移）。
- **加入歌单**：改为带小封面 + 小复选框的歌单清单，已在该歌单里的自动勾选，可勾选/取消后保存
  （`lib/widgets/song_playlist_dialog.dart` 新增）。
- **更多功能**：去掉 K歌 入口；下载入口提示「这个版本没有下载功能」。
- **其它小修**：删除卡比兽悬浮窗；默认忽略音频焦点打断、伴奏默认开启、桌面歌词默认单行等个人偏好。
- **打包**：`pubspec.yaml` 的 description 改为 BitoneChao。

## 数据 / 服务

- 所有乐库数据来自酷狗公开 API，经内嵌的本地 Rust 服务（`kugou_api_server/`）转发；
  本仓库不提供任何自有服务器。
- 「译」的机翻兜底使用 https://mymemory.translated.net/ 的免费公共接口（新增的外部依赖，仅翻译用）。
