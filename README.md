# BitoneChao

> 一个基于 [md3Music](https://github.com/zzyoxml/md3Music) 二次创作的第三方酷狗概念版音乐播放器。
> 自己设计的 UI、自己加的功能，**仅供学习交流**。

[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-blue.svg)](LICENSE)

## 关于这个项目

BitoneChao 不是什么新的音乐软件，它是在开源项目 **md3Music**（作者 [zzyoxml](https://github.com/zzyoxml)）的
`rust-local-force` 分支基础上，按自己的喜好改出来的一个个人版本：

- 播放页换成了自己喜欢的布局（方形封面 + 三行歌词 + 一个「词」）
- 加了几个自己想要的小功能（逐字歌词、翻译/音译、原子岛歌词等）
- 改了图标、名字、一些默认行为

**它不是酷狗官方软件，也没有得到酷狗的任何授权。** 仅供个人学习、技术研究，请勿商用，也不要用于任何侵权用途。

- 上游项目：https://github.com/zzyoxml/md3Music
- 上游许可证：GNU AGPL-3.0（本仓库同样是 AGPL-3.0，原许可证见 [LICENSE](LICENSE)）
- 本仓库的改动说明：[NOTICE.md](NOTICE.md)

## 相比上游主要改了什么

| 改动 | 说明 |
|---|---|
| 改名 + 自绘图标 | 应用名 BitoneChao；图标为自绘的原创图形（暖色渐变 + B + 声波条），不含第三方 IP |
| 包名 / 共存 | `applicationId` 从 `com.md3music.md3music` 改为 `com.zbbdcac.bitonechao`，与原版 MD3Music 互不冲突、可同时安装（数据各自独立）；仍可用 `--android-project-arg=md3ApplicationId=…` 覆盖 |
| 新播放页 | 方形圆角封面 + 三行歌词；点「词」或歌词区域进全屏歌词 |
| 逐字歌词 | 当前行按 KRC 逐字时间戳扫光（整页歌词也支持）；无逐字数据时按整行时长均摊 |
| 全屏歌词 | 顶部/底部渐隐（约 5 行）|
| 「音」/「译」 | 两个独立按钮（互斥）：音=罗马音/音译（酷狗 `romaContent`），译=中文翻译（酷狗自带优先，没有时用 MyMemory 免费接口逐行机翻兜底）；浅灰小字显示在每句下面 |
| 桌面歌词 | 字号/颜色/宽度等可调；锁定后**长按约 0.6 秒解锁** |
| 状态栏 / 原子岛歌词 | 可调字号、宽度、已唱/未唱颜色，设置会保存；去掉了固定的「灵动岛适配」预设 |
| 迷你播放条 | 上一首 / 播放暂停 / 下一首 / 播放列表；歌词按钮短按开关，长按选「桌面歌词 / 原子岛歌词」|
| 宝藏库 | 原 LaunchPad 改名「宝藏库」，从底部导航移到了「我的」页面里 |
| 设置默认值 | 默认忽略音频焦点打断、伴奏功能默认开等个人偏好 |
| 其它 | 去掉卡比兽悬浮窗；通知栏小图标换成自绘白色剪影；添加歌单改成带封面+复选框的多选对话框 |

详细改动见 [NOTICE.md](NOTICE.md)。

## 构建

依赖：Flutter（3.50.4 验证）、Dart SDK ^3.12、JDK 17、Android SDK / NDK（28.2.13676358）。
内嵌的 Rust API 服务器预编译产物 `libkugou_server.so` 已提交；只有改了 `kugou_api_server/rust/src/` 才需要重新编译 Rust。

```bash
flutter pub get
flutter build apk --release --flavor lite --split-per-abi --target-platform android-arm64 -t lib/main.dart
```

产物在 `build/app/outputs/flutter-apk/app-arm64-v8a-lite-release.apk`。
（上游的 Windows / TV 构建说明可参见上游仓库 README。）

## 数据来源与依赖

- 播放、搜索、歌词、封面等数据全部通过**酷狗公开 API** 获取（由内嵌的本地 Rust 服务转发，只监听 `127.0.0.1`）。
  本项目不提供任何音乐服务器，也不存储歌曲文件。
- 翻译兜底使用 [MyMemory](https://mymemory.translated.net/) 公共免费接口（无需 key，有额度限制，断网即失败）。
- 除此之外不依赖作者的服务器。

## 免责声明

- 本项目是第三方非官方软件，与酷狗音乐及其关联公司**没有任何关系**。
- 本项目不提供歌曲下载功能。
- 音乐、歌词、封面等版权归原作者及平台所有。
- 本项目仅供学习、研究使用，不得用于商业用途。
- 完整原文见上游的 [DISCLAIMER.md](DISCLAIMER.md)（原作者 zzyoxml 撰写）。

## 致谢

- [md3Music](https://github.com/zzyoxml/md3Music) — 本项目的上游（AGPL-3.0）
- [EchoMusic](https://github.com/hoowhoami/EchoMusic) — 上游 README 中列出的 UI 设计和架构参考
- 上游 README 里列出的其他开源项目与贡献者

## 许可证

[GNU AGPL-3.0](LICENSE)
