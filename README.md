# AY-IME · 月影输入法

拼音输入法，支持 iOS 与 Windows。词库每天自动更新热词，个人词库、词频与剪贴板可在设备间同步。

- 引擎：[librime](https://github.com/rime/librime)（BSD-3）
- 词库：[万象拼音](https://github.com/amzxyz/rime-wanxiang)（CC-BY-4.0）+ 每日热词
- 字体：Windows 默认 HarmonyOS Sans SC，iOS 默认系统字体，均可导入替换

## 平台

| 平台 | 技术 | 说明 |
|---|---|---|
| Windows 10 1903+ / 11 | C++20 · TSF · Direct2D/DirectWrite · Windows.UI.Composition · WinUI 3（设置） | 候选窗支持亚克力材质、圆角、阴影、动画，深浅色跟随系统 |
| iOS 17+ | Swift 6 · UIKit 键盘 · SwiftUI 设置 · iOS 26+ Liquid Glass | 26 键与九键，候选栏可展开 |

## 功能

- 全拼输入，九键（iOS），模糊音逐项开关
- 每日热词：云端每天生成，设备在后台自动更新，无需重装
- 外观：字体导入、字号、粗细、候选数量、横排/竖排、圆角、配色、深浅色
- 手感：按键音、震动、键盘高度（iOS）
- 快捷键：中英切换键、翻页键、第二/三候选键（Windows）
- 同步：局域网内个人词库与剪贴板互通（端到端加密），之后加入云端模式

## 目录

```
data/rime/        AY 对万象方案的补丁（热词、模糊音、候选数等）
tools/hotwords/   每日热词生成脚本
windows/          Windows 输入法（TSF 文本服务、引擎服务、设置、安装包）
ios/              iOS App 与键盘扩展
docs/             方案与设计文档
```

构建全部在 GitHub Actions 中完成，见 `.github/workflows/`。

## 许可

本项目代码以 MIT 许可发布。第三方组件与数据的许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
