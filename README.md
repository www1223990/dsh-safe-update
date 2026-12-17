# dsh-safe-update

一个用于 Windows 的安全更新 **DeepSeek Harness (DSH)** 桌面版的小工具。它不依赖 DSH 内置更新器的重启时序，而是主动完成检查、下载校验、停进程、静默安装和重启。

## 它解决什么问题

DSH 内置更新器在确认更新后，会在旧进程尚未完全退出、安装目录仍被占用时启动安装器。Windows 无法重命名正被占用的安装目录（例如 `D:\deepseek`），安装器报 `MoveFileExW` 错误 5（拒绝访问）并以退出码 2 结束，于是更新包虽然下载成功，重启后版本却仍是旧的，甚至可能留下不完整的 `app.asar`。

这个脚本采用更稳的顺序：

1. 找到 DSH 安装目录（自动检测，也可手动指定）。
2. 读取安装目录里 `resources\app-update.yml` 的 feed 地址和通道（或使用 `-FeedUrl`，缺失时回退官方稳定源）。
3. 下载官方**完整安装包**，按 feed 中的 SHA-512 校验。
4. 找出并停止 DSH 进程及其辅助进程（包括安装目录下的进程、`dsh-cua-*`、`dsh-tailcat-host`，以及该 DSH profile 下运行的 node 辅助进程和 `dsh-local-backup` watcher）。
5. 把工作目录切到用户缓存目录，再静默运行官方安装包，避免安装器继承被占用的目录作为当前工作目录。
6. 轮询到新版本生效，然后重新启动 DSH。

## 系统要求

- Windows 10 / 11
- Windows PowerShell 5.1 或更高（脚本会在普通 PowerShell 或 PowerShell 7 中运行）
- 能访问 DSH 的官方更新源

## 安装与使用

1. 把本仓库放到**不是 DSH 安装目录**、也**不是受保护目录**的位置，例如 `C:\Tools\dsh-safe-update` 或任意用户目录。
2. 关闭 DSH 中正在进行的任务，保存工作。脚本会终止当前 DSH 会话。
3. 双击 `safe-update.cmd`，或在普通 PowerShell 窗口执行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\safe-update.ps1
```

4. 脚本会显示当前版本、最新版本和相关进程；确认后等待下载、校验、安装和重启完成。
5. 可选：运行 `install-shortcut.ps1`，在桌面创建“DeepSeek Harness 安全更新”快捷方式：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-shortcut.ps1
```

> **不要在 DSH 自己的终端/会话中运行脚本**，因为脚本需要关闭 DSH 本身。脚本也会检测到自己由 DSH 进程启动时拒绝继续更新。建议使用桌面快捷方式，或在系统“终端 / PowerShell”窗口中运行。
>
> 如果 DSH 安装在需要管理员权限的位置（如 `C:\Program Files`），请以管理员身份打开 PowerShell 再运行。

## 参数

| 参数 | 说明 |
| --- | --- |
| `-CheckOnly` | 只检查当前版本、最新版本和会停止的进程，不下载、不停止、不安装 |
| `-InstallDir <路径>` | 手动指定 DSH 安装目录（目录内应包含 `DeepSeek Harness.exe` 和 `resources\app.asar`） |
| `-FeedUrl <地址>` | 手动指定更新 feed；默认读取安装目录下 `resources\app-update.yml` |
| `-NoStart` | 更新成功后不自动启动 DSH |
| `-Force` | 跳过“是否停止进程”的确认 |

示例：

```powershell
# 只检查，不影响正在运行的 DSH
powershell -NoProfile -ExecutionPolicy Bypass -File .\safe-update.ps1 -CheckOnly

# 指定安装目录并跳过确认
powershell -NoProfile -ExecutionPolicy Bypass -File .\safe-update.ps1 -InstallDir 'C:\Program Files\DeepSeek Harness' -Force

# 使用自定义 feed
powershell -NoProfile -ExecutionPolicy Bypass -File .\safe-update.ps1 -FeedUrl 'https://download.deepseek.com/dsh-desk/feeds/win-x64/stable.yml' -CheckOnly
```

## 自动检测说明

- **安装目录**：优先使用正在运行的 `DeepSeek Harness.exe` 所在目录，其次读取“DeepSeek Harness”的卸载注册表项（`InstallLocation` / 卸载程序路径），再尝试常见安装位置（`%LOCALAPPDATA%\Programs\DeepSeek Harness`、`%ProgramFiles%\DeepSeek Harness` 等），最后回退 `D:\deepseek`。
- **Feed**：读取 `<安装目录>\resources\app-update.yml` 的 `url` 与 `channel`，拼接成 `<url>/<channel>.yml`；如果读不到，则使用官方稳定源 `https://download.deepseek.com/dsh-desk/feeds/win-x64/stable.yml`。
- **相关进程**：
  - 安装目录下的进程；
  - 名为 `DeepSeek Harness.exe`、`dsh-cua-windows.exe`、`dsh-tailcat-host.exe`、`dsh-cua-animator.exe` 的进程；
  - 命令行中包含当前 DSH profile 路径（`...\profiles\<profile>`）的 `node.exe` 辅助进程；
  - 运行 `dsh-local-backup\lib\watch.mjs` 的 `node.exe` watcher。

脚本会避开当前运行脚本的 PowerShell 自身进程。检查 `-CheckOnly` 不会停止任何进程。

## 日志与缓存

- 日志：`%LOCALAPPDATA%\dsh-safe-update\safe-update.log`
- 安装包缓存：`%LOCALAPPDATA%\dsh-safe-update\deepseek-harness-<version>-win-x64.exe`（下载后先写 `.part`，校验通过才改名）

如果更新失败，请先看日志。常见原因：

- 安装目录不对：用 `-InstallDir` 明确指定，脚本会检查 `DeepSeek Harness.exe` 和 `resources\app.asar` 是否存在。
- 还有其他进程占用安装目录（资源管理器预览、杀毒软件、手动启动的 DSH 辅助进程等）：关闭它们后重试。
- 安装目录权限不足：以管理员身份运行 PowerShell。
- 下载失败或校验失败：检查网络或代理后重试；脚本不会执行未通过 SHA-512 校验的安装包。

## 安全说明

- 只从安装目录的 `app-update.yml` 或你通过 `-FeedUrl` 指定的地址下载安装包，并在执行前校验 feed 提供的 SHA-512。
- 安装包是官方完整 NSIS 安装包，不是自制补丁；脚本不修改 DSH 的 profile、备份或会话数据。
- 脚本只结束与 DSH 相关的进程，不会改动其他程序。
- 建议先运行 `-CheckOnly` 查看检测结果和将要停止的进程列表。

## 已验证范围

- 已在 Windows PowerShell 5.1 下通过语法解析检查。
- 已在 DSH `0.3.0-rc.3` 安装环境验证自动检测安装目录、读取 `app-update.yml`、`-CheckOnly` 检查路径和进程识别；真正静默安装分支依赖新版本可用时运行（当前环境已经是最新版本）。
- 该脚本源于一次真实排障：DSH 自动更新反复失败（安装器退出码 2），最终通过退出相关进程后运行官方完整安装包完成升级。本脚本把该流程整理为可移植、可重复执行的版本。
