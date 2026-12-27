# 局域网同步协议（v1）

Windows 的 AYIMEServer 是同步中心，iPhone / iPad 连接它。两边只在同一局域网内直接通信，不经过任何服务器，所有内容端到端加密。

同步的内容：

| 内容 | 方向 | 说明 |
|---|---|---|
| 剪贴板 | 双向 | 电脑上复制的文字出现在 iOS 键盘的剪贴板面板里；iOS 上可以把剪贴板发到电脑 |
| 个人词库与词频 | 双向合并 | 使用 librime 自带的 `sync_user_data` 快照合并，不会互相覆盖；每台设备都留有另一台的快照（`sync/<安装ID>/`），重装或换机后配对一次即可找回 |
| AI 翻译 | 双向合并 | 服务、密钥、模型、目标语言：每一项以最后修改的为准，删除也会同步。ChatGPT 的登录只留在电脑上，手机通过电脑翻译 |

## 发现

- 电脑用 DNS-SD 注册服务 `_ayime._tcp`（实例名为电脑名，TXT 记录 `id=<电脑 ID>`、`v=1`）。
- 默认端口 `47321`，被占用时改用系统分配的端口；实际端口写在服务记录和配对链接里。
- 电脑可能同时连着几个网络（有线、Wi-Fi、虚拟网卡）：配对链接和每次连接后的回复里都带上全部局域网地址（最多 8 个，真实网卡在前）。
- iOS 同时尝试所有已知地址，250 ms 后再加上 Bonjour 服务记录；第一个完成握手的连接获胜，所以别的机器恰好占用同样地址也不影响。

## 配对

电脑上的「设置 → 同步 → 添加设备」生成一次性的 32 字节随机密钥 `S`（5 分钟内有效，只能用一次），显示为二维码：

```
ayime://pair?v=1&id=<电脑ID>&n=<电脑名>&sn=<服务实例名>&a=<IP1>,<IP2>&p=<端口>&s=<S 的 base64url>
```

用 iPhone 相机扫码会打开月影输入法，用户确认后进行配对连接。配对成功后两边保存同一把设备密钥：

```
deviceKey = HKDF-SHA256(ikm = S, salt = "AY-IME pair v1", info = 电脑ID + "|" + 设备ID, 32 字节)
```

电脑用 DPAPI 加密保存设备密钥（`%APPDATA%\AY-IME\sync\devices.json`），iOS 存进共享钥匙串组（`keychain-access-groups` / App Group，App 与键盘扩展共享读取）。

## 连接

TCP。每一帧是 4 字节大端长度加内容。握手前单帧不超过 4 KB，握手后不超过 64 MB。

1. 客户端发送明文 JSON：`{"v":1,"op":"hello","id":"<设备ID>","nonce":"<16 字节 base64>","pair":false}`
2. 服务端回复明文 JSON：`{"v":1,"id":"<电脑ID>","nonce":"<16 字节 base64>"}`，或 `{"v":1,"error":"unpaired" | "no-pairing" | "busy"}` 后断开。
3. 两边计算会话密钥：

   ```
   k = HKDF-SHA256(ikm = deviceKey, salt = nonceC ‖ nonceS, info = "AY-IME session v1", 64 字节)
   c2s = k[0..32]   s2c = k[32..64]
   ```

   配对连接（`"pair":true`）里 deviceKey 按上面的配对公式由 `S` 算出。

4. 之后每一帧都是 AES-256-GCM 密文 ‖ 16 字节标签。nonce 不传输：4 个 0 字节 + 8 字节大端计数器，每个方向从 0 开始各自递增。解密失败立即断开。因为会话密钥每次连接都不同、计数器严格递增，旧的帧无法被重放。

## 请求

握手后客户端发请求，服务端对每个请求回一条响应。内容都是 UTF-8 JSON，二进制用 base64。

| 请求 | 响应 |
|---|---|
| `{"op":"pair","name":"iPhone"}`（仅配对连接的第一条） | `{"ok":true,"name":"<电脑名>","addresses":[…],"port":<端口>,"serviceName":"<实例名>"}` |
| `{"op":"ping"}` | `{"ok":true,"name":"<电脑名>","addresses":[…],"port":<端口>,"serviceName":"<实例名>","clipboard":true,"dictionary":true,"ai":true}` |
| `{"op":"clip.get","after":<序号>}` | `{"ok":true,"seq":<最新序号>,"items":[{"seq":1,"text":"…","time":<Unix 秒>,"from":"<来源设备ID>"}]}`（最多 20 条，新的在前） |
| `{"op":"clip.put","text":"…"}` | `{"ok":true}`，电脑剪贴板随即变成这段文字（单次上限 1 MB） |
| `{"op":"dict.get"}` | 电脑先执行一次 `sync_user_data`，再返回 `{"ok":true,"installation":"<电脑安装ID>","files":[{"name":"wanxiang.userdb.txt","data":"<base64>"}]}` |
| `{"op":"dict.put","installation":"<设备安装ID>","files":[…]}` | `{"ok":true}`，电脑写入 `sync/<设备安装ID>/` 后在后台合并（单次最多 64 个文件、合计 44 MB） |
| `{"op":"ai.sync","services":[…],"prefs":{…}}` | 电脑合并后返回同样格式的最新内容，外加 `"account"`：电脑是否登录了 ChatGPT |
| `{"op":"ai.translate","text":"…","service":"chatgpt 或服务 ID","target":"en"}` | `{"ok":true,"text":"<译文>"}`，或 `{"ok":false,"error":"translate","message":"<原因>"}` |

出错时返回 `{"ok":false,"error":"<原因>"}`。文件名必须匹配 `^[A-Za-z0-9_.-]+\.userdb\.txt$`（拒绝 Windows 保留设备名），安装 ID 必须匹配 `^[A-Za-z0-9_-]{1,64}$`。

## 词库合并顺序（由 iOS 键盘发起）

1. `dict.get`：拿到电脑最新的快照，写入 iOS 的 `sync/<电脑安装ID>/`。
2. iOS 执行 `sync_user_data`：合并电脑的快照，并导出自己的快照到 `sync/<设备安装ID>/`。
3. `dict.put`：把自己的快照发给电脑，电脑合并。

librime 的合并按词条的使用次数和时间计算，重复合并同一份快照不会改变结果。

## AI 翻译的合并

`services` 里每一项是 `{"id","provider","name","url","model","key","modified"}`，删除的项只留 `{"id","deleted":true,"modified"}`；
`prefs` 是 `{"service","target","modified"}`。`modified` 是毫秒时间戳，两边都有同一项时保留较新的；
比本机时钟快 24 小时以上的修改会被忽略。

服务地址指向电脑本机（`127.0.0.1`、`localhost`，例如 Ollama）时，手机连不到，也由电脑代为翻译。

## 安全

- 同步默认关闭；只有打开「局域网同步」后电脑才监听端口。
- 只接受来自局域网地址（私有地址、链路本地地址、100.64.0.0/10）的连接；安装程序添加的防火墙规则对所有类型的网络有效（Windows 默认把新网络当作「公用」），但只放行这些局域网地址。规则被改掉时，设置页会提示并可一键恢复（`AYIMEServer.exe /firewall`，需要管理员权限）。
- 电脑剪贴板历史只保存在内存里，最多 20 条，退出即清空；Windows 带有「不记录到剪贴板历史 / 忽略剪贴板查看器」标记、iOS 带有受保护/临时剪贴板标记的内容（密码管理器等）不会被同步。
- AI 密钥只在这条加密连接上传输；电脑用 DPAPI、iOS 用钥匙串保存。ChatGPT 的登录凭证从不离开电脑。
- 移除设备后，它的密钥立即作废，且已建立的活跃连接会被立即切断。
