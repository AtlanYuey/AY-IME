# AY-IME · 月影输入法

拼音输入法，支持 Windows、iOS 与 Android，各平台功能一致，数据互通。词库随上游自动更新，无需重装。

- 引擎：[librime](https://github.com/rime/librime)（BSD-3）
- 词库：[万象拼音](https://github.com/amzxyz/rime-wanxiang)（CC-BY-4.0）+ 每日热词 + 主题词库
- 字体：默认 [AtlanYuey Sans](https://github.com/AtlanYuey/AY-Fonts)，内置圆体 AtlanYuey Sans R，也可以换成系统字体或自己导入的字体

## 平台

| 平台 | 技术 | 说明 |
|---|---|---|
| Windows 10 1903+ / 11 | C++20 · TSF · Direct2D/DirectWrite · DirectComposition · WebView2（设置窗口，亚克力） | 候选窗圆角、柔和阴影、高亮动画，深浅色跟随系统，每块屏幕按各自缩放清晰显示 |
| iOS 17+ | Swift 6 · UIKit 键盘 · SwiftUI 设置 · iOS 26+ Liquid Glass | 26 键与九键，候选栏可展开 |
| Android 8+ | Kotlin 2.5 · 自绘键盘 · Jetpack Compose 设置（Material 3 Expressive）· C++ 引擎（arm64、x86-64） | 与 iOS 相同的键盘，强调色可以跟随壁纸 |

## 功能

- 全拼输入，九键（手机和平板），模糊音逐项开关
- 词库：云端全天检查搜狗新词、主题词表和万象的新版本，有变化才重新生成；万象新增、修改和删除的词都会跟上；设备每 2 小时在后台检查并更新，无需重装
- 主题词库：原神、崩坏：星穹铁道、绝区零、鸣潮、明日方舟、蔚蓝档案、恋与深空等二次元游戏，剑网三，以及王者荣耀、我的世界等，共 29 个主题约 11 万词，同样自动更新
- 自动学习：常打哪个主题的词，那个主题的其他词就自动靠前，即使从来没有选过；选过的首字母（`ys` → 原神）下次直接在第一个；逐字找出来的名字会自动连成一个词。都只在本机判断，见 [docs/WORDS.md](docs/WORDS.md)
- 外观：字体导入、字号、粗细、候选数量、横排/竖排、圆角、配色、深浅色
- 手感：按键音、震动、键盘高度（手机和平板）
- 智能触控范围（手机和平板）：按已输入的字母放大可能的键、缩小不可能的键，按键中间永远是它自己。做法来自论文 [Usability Guided Key-Target Resizing for Soft Keyboards](https://www.microsoft.com/en-us/research/publication/usability-guided-key-target-resizing-for-soft-keyboards)（IUI 2010）
- 上屏后联想下一个词（手机和平板），会记住你常连着打的词，只存在本机
- 理解前文：一个很小的语言模型读光标前面的整段话，在同音词里挑对的那个，「我们在海边钓了很多」后面打 `yu` 出来的是鱼。在本机运行，不联网，可以关掉，见 [docs/SENSE.md](docs/SENSE.md)
- 按前文推荐：打了「30」再打「度」给出 ℃，「这个酒精是30」则是 ° 和 %vol；打「哈哈」「生日快乐」时推荐表情和颜表情
- 拼音纠错：按到了旁边的键，或者漏了、多了、打反了字母，也能认出来，`nijao` → 你好；拼得通的照原样，不会乱改
- 自动排版：中文与英文、数字之间自动加空格，「我有 3 辆汽车」；省略号、破折号自动补全；不要的空格删一下就不会再加。规则见 [docs/TYPESETTING.md](docs/TYPESETTING.md)
- v 模式：`v123*456` 得到 56088（末尾加 `=` 得到整个算式），`v123` 得到一百二十三、壹佰贰拾叁和金额大写，`v2026.1.1`、`v18:30` 转成日期和时间的各种写法，`vu4e00` 输入 Unicode 字符。电脑上用字母 a～i 选
- u 模式（拆字）：把不认识的字拆成认识的部件来打，`umumu` → 林，`uniuniuniu` → 犇，旁边标出读音
- i 模式（信息）：`i` 加上想知道的，全拼或首字母都行。`ishijian`（`isj`）→ 14:30，`iriqi`（`irq`）→ 2026年12月28日，还有昨天、明天、下周三（`ixiazhousan`）、星期、农历、节气、节日、倒计时、生肖、北京时间、时间戳、随机数；只打 `i` 会列出常用的
- 西班牙文：手机在语言键上滑、电脑右键点任务栏的「中」或按 <kbd>Ctrl</kbd>+<kbd>Alt</kbd>+<kbd>E</kbd> 选择，再点一次语言键回到中文。22 万词，自动补重音（tambien → también），改正打错的字母，推荐下一个词
- 快捷键：中英切换键、翻页键、第二/三候选键（Windows）
- AI 翻译：打中文，停一下就给出译文，回车上屏。电脑按 <kbd>Ctrl</kbd>+<kbd>Alt</kbd>+<kbd>T</kbd> 打开，手机点键盘上方的「译」。支持 DeepSeek、通义、智谱、Kimi、豆包、OpenAI、Claude、Gemini 等 45 家在线服务、本机模型与任何兼容 OpenAI 的接口，也可以在电脑上用 ChatGPT 账号登录，配对的手机直接共用
- 设备互联：电脑、手机、平板组成一个组，每台只加入一次就和其他设备全部互联。在任意一台上复制，其他设备直接粘贴；自造词、常用词、输入法设置和 AI 翻译的配置也互相同步。端到端加密，不经过任何服务器
- 网盘同步：不在同一个网络时，用自己的 WebDAV（坚果云、Nextcloud、群晖等）、iCloud 云盘（iPhone、iPad 和电脑）或 Google Drive 同步个人词库和全部配置，可以同时连几个。先加密再上传，几台设备同时打字也不会冲突，见 [docs/CLOUD.md](docs/CLOUD.md)

## 安装

安装包都在 [Releases](https://github.com/AtlanYuey/AY-IME/releases/latest)。

**Windows**：运行 `AYIME-Windows-<版本>-setup.exe`。安装包没有购买代码签名证书，Windows 可能提示「已保护你的电脑」，点「更多信息」→「仍要运行」。
安装后按 <kbd>Win</kbd> + <kbd>空格</kbd> 切换到「月影输入法」；开始菜单里的「月影输入法 设置」可以调整外观与按键。
更新时直接安装新版本即可，不需要重启电脑，已经打开的程序会自动换用新版本（从 0.1.42 或更早的版本更新时，已经打开的程序需要重新打开一次）。

> Windows on ARM 电脑：原生 ARM64 程序、模拟运行的 x64 程序和 32 位程序都可以使用（文本服务是 ARM64X 格式）。

**Android**：安装 `AYIME-Android-<版本>.apk`，打开「月影输入法」，按首页的提示打开并切换键盘。

**iOS**：`AYIME-iOS-<版本>-unsigned.ipa` 没有签名，需要用你自己的证书签名后安装。

每次提交的构建在 Actions 里，其中的 APK 也没有签名。

## 设备互联

1. 电脑上打开「月影输入法 设置」→「同步」，打开局域网同步，点「添加设备」。
2. iPhone、iPad 用相机扫描屏幕上的二维码，点弹出的链接；Android 在月影输入法的「设备互联」→「添加设备」里扫。
3. 之后在任意一台设备上复制的文字，其他设备上长按就能粘贴，键盘的候选栏也会直接给出，点一下就输入；电脑上直接 <kbd>Ctrl</kbd> + <kbd>V</kbd>。
4. 再添加设备时，扫组里任意一台的二维码就行（手机上是「设备互联」→「添加设备」），其余设备会自动认识它。

自造词和词频也会自动合并，每 30 分钟一次。设备需要在同一个局域网；电脑连着几个网络时，手机会逐个寻找。协议与安全设计见 [docs/SYNC.md](docs/SYNC.md)。

各系统的区别：

- iPhone 和 iPad 只允许键盘显示着或 App 打开时同步，键盘需要开启「完全访问」。键盘读取刚复制的内容时，iOS 每次都会询问；想不再询问，在系统「设置」→「月影输入法」→「从其他 App 粘贴」里选「允许」。
- Android 上只要月影是当前键盘、屏幕亮着就保持连接，不用先弹出键盘，也不会询问。Android 17 起，第一次配对时要允许「附近的设备」权限。

## 目录

```
data/ai/          AI 翻译的服务目录、语言和图标
tools/hotwords/   热词与主题词库生成脚本
windows/          Windows 输入法（TSF 文本服务、引擎服务、设置、安装包）
ios/              iOS App 与键盘扩展
android/          Android 键盘与设置（core 是不依赖 Android 的输入逻辑和同步协议，app 是键盘和界面）
docs/             方案与设计文档
```

构建全部在 GitHub Actions 中完成，见 `.github/workflows/`。

## 许可

本项目代码以 MIT 许可发布。第三方组件与数据的许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
