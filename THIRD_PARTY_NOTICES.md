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
| [spdlog](https://github.com/gabime/spdlog) | 日志 | MIT |
| [万象拼音 rime-wanxiang](https://github.com/amzxyz/rime-wanxiang) | 输入方案与词库；iOS 的联想词表与按键触控统计由其词库生成（`tools/predict`） | CC-BY-4.0（署名：amzxyz） |
| [万象语法模型 RIME-LMDG](https://github.com/amzxyz/RIME-LMDG)（wanxiang-lts-zh-hans.gram；Windows 端安装后从上游下载，iOS 安装包内是用 `tools/grammar` 删去低分四字词组后的较小版本） | 按上下文选词、整句排序 | CC-BY-4.0（署名：amzxyz） |
| [Chime](https://huggingface.co/mlpupil/chime-models) 的小模型 `ios/micro_8l_q4_v2`（mlpupil；由 `tools/sense/chime.py` 转成 8 位 GGUF） | 理解前文的小模型（[docs/SENSE.md](docs/SENSE.md)） | Apache-2.0 |
| [llama.cpp 与 ggml](https://github.com/ggml-org/llama.cpp)（源码取自 [llama-cpp-python](https://github.com/abetlen/llama-cpp-python) 的发布包） | 在本机运行小模型 | MIT |
| [AtlanYuey Sans / AtlanYuey Sans R](https://github.com/AtlanYuey/AY-Fonts) | 默认字体 | SIL OFL 1.1（许可全文随软件一起安装；基于 [Inter](https://github.com/rsms/inter) 与[思源黑体](https://github.com/adobe-fonts/source-han-sans)） |
| [Monocypher](https://monocypher.org/) | 同步加密 | CC0-1.0 / BSD-2-Clause |
| [AY Translate](https://github.com/AtlanYuey/AY_Translate)（源自 Bahaa 的 [Translate Screen](https://github.com/0xffvirus/translate-screen)） | AI 服务目录、语言列表与翻译提示词（`data/ai/catalog.json`） | Apache-2.0（全文与声明见 `data/ai/LICENSE`、`data/ai/NOTICE`） |
| [Android 键盘的西班牙语词表](https://android.googlesource.com/platform/packages/inputmethods/LatinIME/)（The Android Open Source Project） | 西班牙语单词与词频（`data/latin/es_words.tsv`，由 `tools/latin` 改写生成，存放在本仓库） | Apache-2.0 |
| [Tatoeba](https://tatoeba.org/) 西班牙语例句（各句作者） | 统计西班牙语单词的常用程度与下一个词（`data/latin/es_next.tsv`，只含统计结果，不含例句） | CC-BY-2.0 |
| [Tatoeba](https://tatoeba.org/) 中文例句（各句作者），用 [jieba](https://github.com/fxsj/jieba)、[pypinyin](https://github.com/mozillazg/python-pinyin) 与 [OpenCC](https://github.com/BYVoid/OpenCC) 处理 | 统计口语里单个字的常用程度（`data/rime/ay_chars.txt`，由 `tools/spoken` 生成，只含统计结果，不含例句） | CC-BY-2.0 |
| [LobeHub Icons](https://github.com/lobehub/lobe-icons) | AI 服务图标（`data/ai/icons`，存放在本仓库） | MIT（各标志的商标权归原公司所有） |

## 热词与主题词库

热词，以及二次元游戏、剑网三等主题的词，来自搜狗拼音公开的细胞词库和人工整理的 `tools/hotwords/common.txt`，经脚本转换为 Rime 词典格式。词条版权归原权利人所有；游戏名、角色名等商标归各自的公司所有，本项目与它们没有关联。
