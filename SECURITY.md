# Security Policy / 安全策略

## Architecture & Protections / 防护机制

### English
- **Kernel Sandbox**: On startup, Trio calls `sandbox_init` (`Sources/CSystem/CSystem.c`) to enforce `(deny network*)`, `(deny process-exec*)`, and `(deny process-fork)`. If isolation fails, clipboard recording is disabled.
- **Process Hardening**: Built with Hardened Runtime (`--options runtime`) and core dumps disabled (`RLIMIT_CORE = 0`).
- **Clipboard Filtering**: History is kept in memory only (default 8-hour expiry, 100 entries / 128 MB total, 20 MB per entry). Trio skips items carrying concealed/transient/auto-generated pasteboard markers, entries originating from listed password managers, suspected secrets (plain text, visible HTML text, RTF, URLs, and known token patterns in HTML source), and remote clipboard items by default.
- **Local-Only Clipboard Writes**: Items written by Trio are marked `currentHostOnly` and do not sync over Universal Clipboard.
- **Encrypted Pinned Vault**: When persistence for pinned items is enabled, data is stored at `~/Library/Application Support/Trio/pins.sealed` using AES-256-GCM with the key stored in the macOS Keychain (`local.trio.app.pins`), POSIX permissions `0700`/`0600`, and excluded from backup.
- **Minimal Input Monitoring**: Trio uses system global hotkey APIs during normal operation. Key interception is active only while the window switcher overlay is open and does not record keystrokes.
- **Redaction Isolation**: Ink and mosaic redaction modes sample exclusively from visible pixels surrounding the starting region; obscured pixels are not read into the rendered result (verified by unit tests).

### 简体中文
- **内核沙箱**：启动时调用 `sandbox_init`（`Sources/CSystem/CSystem.c`），强制执行 `(deny network*)`、`(deny process-exec*)` 与 `(deny process-fork)`；隔离失败则停止记录剪贴板。
- **进程加固**：启用 Hardened Runtime（`--options runtime`），并禁用核心转储（`RLIMIT_CORE = 0`）。
- **剪贴板过滤**：历史默认仅驻留内存（默认 8 小时过期，上限 100 条 / 总计 128 MB，单条上限 20 MB）。默认跳过带隐藏/临时/自动生成标记的内容、内置列表中的密码管理器内容、疑似密钥（检查纯文本、网页可见文字、RTF、链接以及网页源码中的已知令牌格式），以及来自其他设备的内容。
- **本机写入限制**：Trio 写入系统剪贴板的内容限定本机（`currentHostOnly`），不经通用剪贴板同步。
- **固定条目加密**：开启固定条目落盘后，使用 AES-256-GCM 加密写入 `~/Library/Application Support/Trio/pins.sealed`（目录 `0700`、文件 `0600`，排除备份），密钥保存在系统钥匙串（`local.trio.app.pins`）。
- **最小化按键拦截**：日常仅使用系统热键接口；仅在窗口切换器打开期间拦截按键用于搜索与选择，不记录输入内容。
- **打码像素隔离**：油墨与马赛克填充仅从起点周边可见画面取色，不读取被遮挡区域的原始内容（已由单元测试逐字节验证）。

## Known Limitations / 已知边界

- Sandboxing does not prevent indirect exfiltration via system services or other processes. Trio contains no such code, though this is not kernel-enforced isolation.
- macOS allows any running application to read the current system pasteboard item.
- Secrets copied from browser extensions lacking concealed or source metadata rely on heuristic detection and may produce false negatives or false positives.
- Expired entries are released from memory without explicit zeroization and may be swapped to disk by the OS.
- Trio does not protect against malware with administrator privileges or software granted Screen Recording permission.
- Redaction shapes still reveal length and position, and uncovered edges remain visible. Crop highly sensitive content directly. Unredacted originals copied earlier may remain in clipboard history.

## Code Signing Hygiene / 签名安全注意事项

Never commit, upload, or share `.build-work/signing` (or any custom `TRIO_WORK_DIR/signing` directory). That directory contains the private key and keychain password for the local self-signed certificate.

切勿提交、上传或分享 `.build-work/signing`（或自定义 `TRIO_WORK_DIR/signing`）目录，其中包含本地自签名证书的私钥及钥匙串密码。

## Reporting Vulnerabilities / 漏洞反馈

Please report security issues privately or open an issue without including sensitive credentials, personal data, or unredacted screenshots at [github.com/kzwrime/Trio/issues](https://github.com/kzwrime/Trio/issues).
