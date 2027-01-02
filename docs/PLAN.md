# AY-IME 方案

## 已定决策

| 项目 | 决定 |
|---|---|
| 名称 | AY-IME（月影输入法） |
| 输入方式 | 全拼；iOS 和 Android 另有九键。不做五笔、双拼 |
| 平台 | iOS、Windows、Android |
| 引擎 | librime（BSD；版本见 [versions.env](../versions.env)），含 librime-lua、librime-octagram 插件 |
| 方案与词库 | 万象拼音 base 版（CC-BY-4.0），全拼用 `wanxiang`，九键用 `wanxiang_t9` |
| 热词 | 搜狗公开细胞词库，云端转换为 `ay_hot`、`ay_topics` 两部分，并入主词典，设备后台无感更新（[WORDS.md](WORDS.md)） |
| 同步 | 先做局域网（端到端加密），后做云端（Cloudflare 免费额度） |
| 字体 | 两端默认 AtlanYuey Sans SC，内置圆体 AtlanYuey Sans R SC；都可换成系统字体或导入字体 |
| 许可 | MIT |
| 成本 | 零成本。iOS 签名使用用户自己的开发者账号 |

## 技术选型（各平台最新、最原生）

**Windows**
- 文本服务：C++20 COM DLL，实现 TSF（`ITfTextInputProcessorEx`、`ITfKeyEventSink`、组合与显示属性、输入模式图标）。x86 / x64 / ARM64 三种 DLL，供不同架构的程序加载。
- 引擎服务：`AYIMEServer.exe` 独占加载 librime，通过命名管道为所有程序提供服务（LevelDB 用户词库只能被一个进程打开）。
- 候选窗：Windows.UI.Composition 可视化层（亚克力背景、圆角裁剪、阴影、隐式动画）+ Direct2D / DirectWrite 文字渲染。
- 设置：WinUI 3（Windows App SDK，自包含）+ .NET Native AOT。
- 安装包：Inno Setup。

**iOS**
- 主 App：SwiftUI + Observation，Swift 6。
- 键盘扩展：UIKit + Core Animation，按键与候选栏自绘；iOS 26+ 使用 Liquid Glass 材质。
- 引擎：librime 静态库（xcframework），在 GitHub Actions 中从源码编译。
- 主 App 负责部署词库和下载热词，键盘扩展只读共享容器，避免超出扩展内存上限。

## 跟随上游

- librime、万象只读，不改源码；升级时整包替换。
- AY 的改动全部放在补丁文件：`wanxiang.custom.yaml`、`default.custom.yaml`、`ay_hot.dict.yaml`、`ay_topics.dict.yaml`。
- CI 锁定版本，升级先跑测试再发布。

## 每日热词

新版客户端用的词库见 [WORDS.md](WORDS.md)；下面的 `ay_hotwords` 与 `manifest.json` 继续为 0.1.70（Windows）、b20（iOS）及更早的版本发布。

1. GitHub Actions 全天多次运行 `tools/hotwords/build_hotwords.py --check`：比较搜狗细胞词库的哈希和万象的版本号，有变化（或距上次生成超过 7 天）才继续。搜狗「网络流行新词」约每周更新一次。
2. 下载搜狗细胞词库 → 解析 `.scel` → 去掉万象已有的词 → 生成 `ay_hotwords.dict.yaml` 与 `manifest.json`。
3. 发布到 Release `hotwords`（覆盖旧文件）。
4. 设备每 2 小时读取 `manifest.json`，版本更新时下载、校验 SHA-256、替换词典并在后台重新部署（只重编译热词这一部典）。

## 版本路线

| 版本 | 内容 |
|---|---|
| 0.1 | Windows 输入法 + 设置 + 安装包；iOS 键盘（26 键、九键）+ 设置 App；每日热词 |
| 0.2 | 局域网同步：剪贴板、个人词库与词频 |
| 0.3 | 云端同步（Cloudflare），iOS 推送 |
| 0.4 | 语法模型下载、皮肤分享、Android |

## iOS 签名需要的东西

- 证书：Apple Development，团队 `ALAC7Z6FX8`（已提供 p12，存 GitHub Secrets，绝不入库）
- Bundle ID：`com.atlanyuey.ayime`（App）、`com.atlanyuey.ayime.keyboard`（键盘）
- App Group：`group.com.atlanyuey.ayime`
- 两个显式（非通配符）描述文件，均开启 App Groups；App 另开 Push Notifications（0.3 用）
- 或者提供 App Store Connect API Key，由 CI 自动创建以上内容
