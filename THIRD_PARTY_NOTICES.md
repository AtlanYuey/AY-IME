# 第三方组件与数据

AY-IME 在构建时下载并打包以下组件。它们不存放在本仓库中，各自遵循原许可。

| 组件 | 用途 | 许可 |
|---|---|---|
| [librime](https://github.com/rime/librime) | 输入法引擎 | BSD-3-Clause |
| [librime-lua](https://github.com/hchunhui/librime-lua) | 引擎插件（万象方案依赖） | BSD-3-Clause |
| [librime-octagram](https://github.com/lotem/librime-octagram) | 语法模型插件 | BSD-3-Clause |
| [Lua](https://www.lua.org/) | librime-lua 依赖 | MIT |
| [Boost](https://www.boost.org/)（仅头文件） | librime 依赖 | BSL-1.0 |
| [LevelDB](https://github.com/google/leveldb) | 用户词库存储 | BSD-3-Clause |
| [marisa-trie](https://github.com/s-yata/marisa-trie) | 词典索引 | BSD-2-Clause / LGPL-2.1 双许可 |
| [OpenCC](https://github.com/BYVoid/OpenCC) | 简繁转换 | Apache-2.0 |
| [yaml-cpp](https://github.com/jbeder/yaml-cpp) | 配置解析 | MIT |
| [万象拼音 rime-wanxiang](https://github.com/amzxyz/rime-wanxiang) | 输入方案与词库；手机版的联想词表与按键触控统计由其词库生成（`tools/predict`） | CC-BY-4.0（署名：amzxyz） |
| [万象语法模型 RIME-LMDG](https://github.com/amzxyz/RIME-LMDG)（wanxiang-lts-zh-hans.gram；Windows 端安装后从上游下载，iOS 和 Android 安装包内是用 `tools/grammar` 删去低分四字词组后的较小版本） | 按上下文选词、整句排序 | CC-BY-4.0（署名：amzxyz） |
| [Chime](https://huggingface.co/mlpupil/chime-models) 的小模型 `ios/micro_8l_q4_v2`（mlpupil；由 `tools/sense/chime.py` 转成 8 位 GGUF） | 理解前文的小模型（[docs/SENSE.md](docs/SENSE.md)） | Apache-2.0 |
| [llama.cpp 与 ggml](https://github.com/ggml-org/llama.cpp) | 在本机运行小模型 | MIT |
| [AtlanYuey Sans / AtlanYuey Sans R](https://github.com/AtlanYuey/AY-Fonts) | 默认字体 | SIL OFL 1.1（许可全文随软件一起安装；基于 [Inter](https://github.com/rsms/inter) 与[思源黑体](https://github.com/adobe-fonts/source-han-sans)） |
| [AY Translate](https://github.com/AtlanYuey/AY_Translate)（源自 Bahaa 的 [Translate Screen](https://github.com/0xffvirus/translate-screen)） | AI 服务目录、语言列表与翻译提示词（`data/ai/catalog.json`） | Apache-2.0（全文与声明见 `data/ai/LICENSE`、`data/ai/NOTICE`） |
| [Android 键盘的西班牙语词表](https://android.googlesource.com/platform/packages/inputmethods/LatinIME/)（The Android Open Source Project） | 西班牙语单词与词频（`data/latin/es_words.tsv`，由 `tools/latin` 改写生成，存放在本仓库） | Apache-2.0 |
| [Tatoeba](https://tatoeba.org/) 西班牙语例句（各句作者） | 统计西班牙语单词的常用程度与下一个词（`data/latin/es_next.tsv`，只含统计结果，不含例句） | CC-BY-2.0 |
| [Tatoeba](https://tatoeba.org/) 中文例句（各句作者），用 [jieba](https://github.com/fxsj/jieba)、[pypinyin](https://github.com/mozillazg/python-pinyin) 与 [OpenCC](https://github.com/BYVoid/OpenCC) 处理 | 统计口语里单个字的常用程度（`data/rime/ay_chars.txt`，由 `tools/spoken` 生成，只含统计结果，不含例句） | CC-BY-2.0 |
| [AndroidX 与 Jetpack Compose](https://developer.android.com/jetpack/androidx)（Material 3、Navigation 3、CameraX、WorkManager 等） | Android 版的界面、扫码与后台更新 | Apache-2.0 |
| [Kotlin](https://github.com/JetBrains/kotlin)、[kotlinx.coroutines](https://github.com/Kotlin/kotlinx.coroutines)、[kotlinx.serialization](https://github.com/Kotlin/kotlinx.serialization) | Android 版的语言与标准库 | Apache-2.0 |
| [OkHttp 与 Okio](https://github.com/square/okhttp) | Android 版的网络请求 | Apache-2.0 |
| [Google Play services（登录）](https://developers.google.com/android/guides/setup) | Android 版登录 Google Drive | [Android SDK 许可协议](https://developer.android.com/studio/terms)（非开源，原样使用） |
| [ZXing](https://github.com/zxing/zxing) | Android 版的二维码 | Apache-2.0 |
| [Lucide](https://github.com/lucide-icons/lucide)（部分源自 [Feather](https://github.com/feathericons/feather)，Cole Bemis） | Android 版的图标（改成矢量资源存放在本仓库） | ISC；源自 Feather 的为 MIT |
| [LobeHub Icons](https://github.com/lobehub/lobe-icons) | AI 服务图标（`data/ai/icons`，存放在本仓库） | MIT（各标志的商标权归原公司所有） |

## 热词与主题词库

热词，以及二次元游戏、剑网三等主题的词，来自搜狗拼音公开的细胞词库和人工整理的 `tools/hotwords/common.txt`，经脚本转换为 Rime 词典格式。词条版权归原权利人所有；游戏名、角色名等商标归各自的公司所有，本项目与它们没有关联。

## 许可全文

### Lucide

ISC License

Copyright (c) 2026 Lucide Icons and Contributors

Permission to use, copy, modify, and/or distribute this software for any purpose with or without fee is hereby granted, provided that the above copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

### Feather

The MIT License (MIT)

Copyright (c) 2013-present Cole Bemis

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
