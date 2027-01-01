# 月影输入法隐私政策 / AY-IME Privacy Policy

更新日期 / Last updated: 2027-01-01

月影输入法（AY-IME）是免费的开源输入法，没有自己的服务器，没有账号，没有广告，也不做任何统计。你输入的内容只在你自己的设备上处理。

## 保存在你设备上的内容

- 设置、个人词库和词频：保存在本机。输入法按您选过的词判断您常写哪些主题，也只在本机进行。
- 剪贴板历史：电脑上只在内存里，退出即清空；手机和平板上保存在本机，可以在键盘的剪贴板面板里清空。密码框里复制的、或者被其他 App 标记为敏感的内容不会记录。
- 密钥和登录凭证：Windows 用系统的 DPAPI 加密，iOS 用钥匙串保存，Android 用系统密钥库（Keystore）加密。

## 什么时候会联网

| 功能 | 发送的内容 | 发给谁 |
|---|---|---|
| 热词和语言模型更新 | 普通的下载请求，不含任何输入内容 | GitHub |
| 局域网互联（可选） | 剪贴板、个人词库、输入法设置、AI 翻译设置和网盘账号，端到端加密 | 只发给你自己配对的设备 |
| AI 翻译（可选） | 你要翻译的那段文字 | 你自己选择并填写密钥或登录的翻译服务，适用该服务的隐私政策 |
| 网盘同步（可选） | 加密后的个人词库、输入法设置、AI 翻译设置（包括密钥）、网盘账号和设备列表 | 你自己选择的 WebDAV、iCloud 或 Google Drive |

可选功能不打开就不会联网。除此之外，月影输入法不会发送任何内容，开发者也收不到你的任何数据。

## 手机会询问的权限

- **iPhone / iPad 的「完全访问」**：键盘要联网更新词库、与其他设备同步，就需要它。
- **Android 的「附近的设备」**（Android 17 起）：只在与自己的其他设备互联时使用。
- **Android 的「相机」**：只在扫描另一台设备上的配对二维码时使用，画面只在本机识别，不保存。

## Google 用户数据

只有在你选择用 Google Drive 同步并登录 Google 账号之后，才会用到 Google 的数据：

- **访问范围**：只能读写月影输入法自己在你的 Google Drive 里创建的文件，看不到你的其他文件。
- **用途**：只用来在你自己的设备之间同步个人词库和输入法的配置。
- **存放**：文件在上传之前已经在你的设备上加密，密钥只在你的设备上。
- **分享**：不会分享、出售或转移给任何人，不用于广告，不用于训练 AI 模型，也没有任何人会查看。
- **登录凭证**：只保存在你自己的设备上，并且只会加密后传给你自己的其他设备：通过局域网的加密连接，或者放在你连接的网盘里（用只有你的设备知道的同步密码加密）。
- **停用和删除**：在设置里关闭网盘同步即可停用；在 Google Drive 里删除对应文件即可删除数据；在 [Google 账号的第三方连接](https://myaccount.google.com/connections) 里可以随时撤销授权。

## 联系方式

有任何问题，请在 [GitHub Issues](https://github.com/AtlanYuey/AY-IME/issues) 提出。

---

## English

AY-IME is a free, open-source input method. It has no servers of its own, no accounts, no ads and no analytics. What you type is processed on your own devices, and the developer receives none of your data.

**Network use.** Updates of the word list and language model are plain downloads from GitHub. Everything else is optional and off until you turn it on: sync between your own paired devices on the local network (end-to-end encrypted), AI translation (the text you translate goes to the service you chose), and cloud sync of your personal dictionary, the input method's settings, your AI services with their keys, your storage accounts and your device list (encrypted on your device, stored in the WebDAV, iCloud or Google Drive storage you chose).

**Google user data.** Only if you choose Google Drive for sync and sign in:

- *Access*: AY-IME can only read and write the files that it created itself in your Google Drive. It cannot see your other files.
- *Use*: solely to sync your personal dictionary and the input method's configuration between your own devices.
- *Storage*: files are encrypted on your device before upload; the key stays on your devices.
- *Sharing*: the data is never shared, sold or transferred to anyone, never used for advertising or to train AI models, and never read by humans.
- *Credentials*: sign-in tokens are kept only on your own devices, protected by Windows DPAPI, the iOS Keychain or the Android Keystore, and are passed only to your own other devices: over an encrypted connection, or inside a file in the storage you connected, encrypted with a sync password that only your devices know.
- *Deletion*: turn cloud sync off in the settings, delete the files in Google Drive, and revoke access at any time in your [Google Account](https://myaccount.google.com/connections).

AY-IME's use and transfer to any other app of information received from Google APIs will adhere to the [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy), including the Limited Use requirements.

**Contact.** Please open an issue on [GitHub](https://github.com/AtlanYuey/AY-IME/issues).
