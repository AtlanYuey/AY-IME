# 设置文件格式（settings.json）

iOS 与 Windows 使用同一份 JSON 结构，方便以后在设备之间同步设置。
未知字段会被忽略，缺失字段使用默认值，所以新旧版本可以互相读取。

| 平台 | 位置 |
| --- | --- |
| iOS | App Group 容器 `group.com.atlanyuey.ayime/settings.json` |
| Windows | `%APPDATA%\AY-IME\settings.json` |

```jsonc
{
  "version": 1,
  "appearance": {
    "theme": "system",          // system | light | dark
    "fontFamily": "system",     // "system"：iOS 系统字体 / Windows 鸿蒙黑体；或导入字体的家族名
    "fontSize": 20,             // 14…30（pt）
    "fontWeight": 400,          // 100…900，按 100 取整
    "candidateCount": 6,        // 3…6（万象用 7890 输入声调，所以最多 6 个数字选词）
    "showPinyin": true,         // 候选上方显示正在输入的拼音
    "accent": "system"          // system 或 #RRGGBB
  },
  "input": {
    "fuzzy": {                  // 模糊音（只作用于全拼方案）
      "zh_z": false, "ch_c": false, "sh_s": false,
      "n_l": false, "f_h": false, "r_l": false,
      "an_ang": false, "en_eng": false, "in_ing": false
    },
    "defaultLayout": "qwerty",  // iOS：qwerty（26 键）| t9（九键）
    "spaceSelectsFirst": true
  },
  "keyboard": {                 // 仅 iOS
    "heightScale": 1.0,         // 0.85…1.25
    "haptics": true,
    "hapticStrength": "light",  // light | medium | rigid
    "sound": true,
    "keyPopup": true
  },
  "hotwords": {
    "autoUpdate": true
  },
  "windows": {                  // 仅 Windows
    "candidateLayout": "horizontal", // horizontal | vertical
    "cornerRadius": 10,
    "toggleKey": "shift",       // shift | ctrl | none：中英切换
    "pageKeys": ["minus_equal", "comma_period"], // 翻页键
    "selectKeys": "semicolon_quote"             // 二三候选：; ' 或 none
  }
}
```

## 生成的 Rime 补丁

设置里与输入有关的部分会被转换成 Rime 补丁文件，写入 Rime 用户目录：

- `default.custom.yaml`：方案列表（`wanxiang`、`wanxiang_t9`）与 `menu/page_size`
- `wanxiang.custom.yaml`：热词翻译器 `ay_hotwords` 与模糊音规则
- `wanxiang_t9.custom.yaml`：九键的热词翻译器

万象的原始文件从不修改，所以更新万象版本不会和这些设置冲突。
两端的生成逻辑必须保持一致：`ios/Shared/RimeConfigWriter.swift` 与 Windows 版的 `ConfigWriter`。
