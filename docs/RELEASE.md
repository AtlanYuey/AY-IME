# 发布

在 GitHub 上新建发布页，标签写 `v<版本>`，点「Publish release」。其余由 `.github/workflows/release.yml` 完成：把三个安装包放进发布页，填上说明文字（已经写了文字就不改），再下载一遍核对校验值。

发布的是已经测试过的那几个文件，不会重新编译：

- `release/packages.json`：版本、每个文件来自哪次编译、校验值。
- `release/android.sig`：APK 的签名结果。签名密钥不在仓库，也不在 GitHub；在别处签名后，只把签名带来的差异存进来，由 `tools/release/signature.py` 拼回签好名的 APK。
- `release/notes.md`：说明文字，`@SUMS@` 换成校验值。

准备新版本：

1. 三个平台编译、测试通过后，在本机签名 APK：`android/scripts/sign.sh`。
2. `tools/release/signature.py make <未签名.apk> <已签名.apk> release/android.sig`
3. 更新 `release/packages.json` 和 `release/notes.md`。
4. 手动运行一次 Release 工作流。它把安装包集中保存 90 天（编译产物只保留 14 天），并把发布步骤预演一遍，不改动任何发布页。
