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
| [万象拼音 rime-wanxiang](https://github.com/amzxyz/rime-wanxiang) | 输入方案与词库 | CC-BY-4.0（署名：amzxyz） |
| [万象语法模型 RIME-LMDG](https://github.com/amzxyz/RIME-LMDG)（wanxiang-lts-zh-hans.gram，Windows 端安装后从上游下载） | 整句排序 | 遵循上游仓库所附许可（署名：amzxyz） |
| [HarmonyOS Sans](https://developer.huawei.com/consumer/cn/design/resource/) | Windows 端默认字体 | HarmonyOS Sans Fonts License Agreement：允许随软件免费分发未修改的字体文件，须在软件中显著声明并保留许可文本 |
| [Monocypher](https://monocypher.org/) | 同步加密 | CC0-1.0 / BSD-2-Clause |

## 每日热词数据

每日热词来自搜狗拼音公开的细胞词库，经脚本转换为 Rime 词典格式。词条版权归原权利人所有。

## 声明

本软件使用了 HarmonyOS Sans 字体。HarmonyOS Sans 版权归华为终端有限公司所有。
