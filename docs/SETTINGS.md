# 设置文件格式（settings.json）

各平台使用同一份 JSON 结构，在设备之间同步的也是它。
未知字段会被忽略，缺失字段使用默认值，所以新旧版本可以互相读取。

| 平台 | 位置 |
| --- | --- |
| iOS | App Group 容器 `group.com.atlanyuey.ayime/settings.json` |
| Windows | `%APPDATA%\AY-IME\settings.json` |
| Android | App 的私有目录 `files/settings.json` |

```jsonc
{
  "version": 1,
  "appearance": {
    "theme": "system",          // system | light | dark
    "fontFamily": "system",     // system（默认，AtlanYuey Sans）| rounded（圆体 AtlanYuey Sans R）| os（手机的系统字体 / 微软雅黑），或其他字体的家族名
    "fontSize": 20,             // 手机：14…30。Windows 用 windows.fontSize
    "fontWeight": 400,          // 100…900。Windows 和 Android 可取任意值（可变字体），iOS 按 100 取整
    "candidateCount": 6,        // 3…9（保留兼容字段；手机为连续滚动候选栏，Windows 使用 windows.candidateCount）
    "showPinyin": true,         // 手机：正在输入的拼音显示在哪里。true 候选栏，false 输入框。Windows 用 windows.showPinyin
    "accent": "system"          // system、#RRGGBB，或 wallpaper（Android 12 起跟随壁纸，其他平台当作 system）
  },
  "input": {
    "fuzzy": {                  // 模糊音（只作用于全拼方案）
      "zh_z": false, "ch_c": false, "sh_s": false,
      "n_l": false, "f_h": false, "r_l": false,
      "an_ang": false, "en_eng": false, "in_ing": false
    },
    "defaultLayout": "qwerty",  // 手机：qwerty（26 键）| t9（九键）
    "spaceSelectsFirst": true,
    "directCapitals": true,     // Windows：中文状态下按住 Shift 打的大写字母直接上屏，不出候选；关闭后可以查英文单词、用 V 计算等
    "typeset": true,            // 自动排版：中文与英文、数字之间加空格，补全省略号和破折号（各平台通用，规则见 docs/TYPESETTING.md）
    "faces": true,              // 打「哈哈」这类词时，候选里带上表情和颜表情（各平台通用）
    "sense": true,              // 理解前文的小模型（docs/SENSE.md），各平台通用
    "fixTypos": true,           // 拼音纠错：nijao → 你好（各平台通用，26 键）
    "traditional": false,       // 繁体输出（各平台通用）
    "nextWords": true,          // 手机：上屏后联想下一个词（学到的搭配在 next-words.json，只存在本机）
    "pairSymbols": true         // 手机：括号、引号成对输入，光标放在中间。Windows 用 windows.pairSymbols
  },
  "keyboard": {                 // 手机和平板
    "heightScale": 1.0,         // 0.85…1.25
    "haptics": true,
    "hapticStrength": "light",  // light | medium | rigid
    "sound": true,
    "keyPopup": true,
    "smartKeys": true,          // 按已输入的字母调整字母键的触控范围
    "toolbarAlignment": "center", // leading | center | trailing：工具栏圆形按钮靠左、居中或靠右
    "bottomRow": "numbers"      // numbers：123｜，｜空格｜中英｜换行；symbols：符号｜中英｜，｜空格｜。｜123｜换行
  },
  "hotwords": {
    "autoUpdate": true
  },
  "sync": {                     // 局域网同步（docs/SYNC.md）
    "enabled": false,           // Windows 默认关闭（打开后才监听端口）；iOS 默认开启，配对后才生效
    "clipboard": true,          // 剪贴板
    "sendCopies": true,         // 仅 iOS：键盘显示时，把这台设备上复制的内容发给其他设备
    "dictionary": true,         // 用户词库（自造词与词频）
    "settings": true,           // 本文件里 sync 以外的设置（局域网和网盘）
    "ai": true                  // AI 翻译的服务、密钥、模型与目标语言（局域网和网盘）
  },
  "windows": {                  // 仅 Windows
    "candidateLayout": "horizontal", // horizontal | vertical
    "fontSize": 16,             // 10…32，候选字号（100% 缩放下的像素）
    "cornerRadius": 14,         // 0…24
    "transparency": 60,         // 0…100，候选窗和设置窗口毛玻璃的透明度
    "trayIcon": false,          // 是否在任务栏通知区域常驻图标
    "toggleKey": "shift",       // shift | ctrl | none：中英切换
    "pageKeys": ["minus_equal", "comma_period"], // 翻页键
    "selectKeys": "none",       // 二三候选：semicolon_quote（; '）或 none
    "spanishShortcut": true,    // Ctrl+Alt+E 切到西班牙文，再按一次（或按中英切换键）回到中文
    "translateShortcut": true,  // Ctrl+Alt+T 打开 / 关闭 AI 翻译
    "grammarModel": true,       // 后台下载万象语法模型（约 390 MB），关闭后删除
    "candidateCount": 9,        // 3…9，每页候选数。选 7 个以上时，候选窗打开期间 7/8/9 用来选词（不再是万象的声调键）
    "showPinyin": false,        // 候选窗内显示拼音；默认只在输入位置显示，候选窗只放候选词
    "pairSymbols": true         // 引号、括号成对输入，光标放在中间；引号的方向始终按前后文字判断
  }
}
```

## 生成的 Rime 补丁

设置里与输入有关的部分会被转换成 Rime 补丁文件，写入 Rime 用户目录：

- `default.custom.yaml`：方案列表与 `menu/page_size`
  （iOS：`wanxiang`、`wanxiang_t9`；Windows：只有 `wanxiang`）
- `wanxiang.custom.yaml`：并入主词典的热词与主题词（`translator/packs`）、纠错、各种模式与模糊音规则；
  Windows 另外写入中英切换键（`ascii_composer`）和翻页、二三候选按键（`key_binder`）
- `wanxiang_t9.custom.yaml`：九键的同样内容（仅 iOS）

万象的原始文件从不修改，所以更新万象版本不会和这些设置冲突。
两端的生成逻辑必须保持一致：`ios/Shared/RimeConfigWriter.swift` 与 `windows/server/Settings.cpp`
（`RenderRimeConfig`）。

## Windows 端的其他文件

都在 `%APPDATA%\AY-IME\` 下：

| 文件 | 内容 |
| --- | --- |
| `settings.json` | 本文件；设置窗口与服务进程共用，服务进程监视它并立即应用 |
| `settings-log.json` | 每一项设置最后修改的时间，设备之间同步设置时用（[SYNC.md](SYNC.md)） |
| `state.json` | 已部署的词库版本、配置哈希、热词与主题词库的版本与上次检查时间 |
| `Rime\` | Rime 用户目录：用户词库、生成的补丁、下载的热词与主题词；`ay_letters.txt` 记着用首字母选过哪些词，`received\`、`inbox\`、`sync\`、`export\` 用于词库同步（[SYNC.md](SYNC.md)） |
| `Fonts\` | 导入的字体 |
| `Logs\` | Rime 日志 |
| `ai.dat` | AI 翻译的服务、密钥、模型与目标语言，用 DPAPI 加密（只有当前 Windows 用户能解开） |
| `chatgpt.dat` | ChatGPT 登录凭证，用 DPAPI 加密，不会同步到其他设备 |
| `sync\devices.json` | 局域网同步：本机 ID、私钥与设备组成员，密钥用 DPAPI 加密 |
| `cloud\` | 网盘同步：账号（用 DPAPI 加密），每个网盘一个文件夹记录进度（[CLOUD.md](CLOUD.md)） |

## iOS 端的其他文件

都在 App Group 容器 `group.com.atlanyuey.ayime` 下：

| 文件 | 内容 |
| --- | --- |
| `sync.json` | 设备互联：本机 ID、设备组成员与地址、词库同步进度。私钥存在钥匙串里 |
| `settings-log.json` | 每一项设置最后修改的时间 |
| `clips.json` | 剪贴板列表：本机和其他设备复制的内容 |
