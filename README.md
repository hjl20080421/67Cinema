# 67影院 · Windows

67影院是 Windows 桌面媒体库和播放器，支持片名搜索、按季选集、下载完成自动入库、断点续播、字幕切换和本机观影统计。

## 下载与安装

**[下载 Windows 首发版 v0.1.0](https://github.com/hjl20080421/67Cinema/releases/download/v0.1.0/67Cinema-Windows-Setup-Shared-TMDB.zip)** · [查看发布说明](https://github.com/hjl20080421/67Cinema/releases/latest)

1. 完整解压 ZIP，双击 `Setup-67Cinema.cmd`。
2. 选择安装、媒体库和下载目录，点击「安装并打开」。安装时请保持联网，安装器会自动准备 mpv、aria2 和 Python。
3. 首次启动选择「简体中文」或「English」。以后可用桌面快捷方式或安装目录里的 `Start-67Cinema.cmd` 打开。

此安装包适用于 **Windows x64**。需要在线中文字幕时，在字幕设置中保存个人 Assrt Token。自动模式按所选音轨判断，英语优先中英双语，缺双语时用简中，其他语言默认简中。现有外挂、手动选择的本地字幕和影片内嵌字幕可以继续使用。字幕服务由 [assrt.net](https://assrt.net/) 提供。观影时长可在左侧「我的」查看。

### 卸载

1. 先退出 67影院。媒体库或下载位置如果设在安装目录内，请先移出要保留的文件。
2. 删除 67影院的安装目录和桌面上的 `67 Cinema` 快捷方式。默认安装目录为 `%LOCALAPPDATA%\67Cinema`。如选过其他位置，请以安装时填写的目录为准。
3. 默认的媒体库和下载目录在「视频」→「67Cinema」内。确认里面的内容无需保留后，可以自行删除。

## 界面预览

![我的页面，显示观影时长、近七天趋势和最近观看](my-activity.png)

![字幕选择面板，提供中文字幕、中英双语字幕、英语字幕和原片字幕](subtitle-preferences.png)

## 反馈

遇到问题时，可以在仓库的 **Issues** 提交。请写明软件版本、Windows 版本和复现步骤。提交截图或日志前，请遮住 Cookie、API Key 和个人路径。

## 源码与构建

此仓库的开发版源码为 **v0.1.1**。主程序是 `package/app/看片神器.ps1`。在 Windows x64 安装 Python 3.11 或更新版本后运行 `python build.py`，构建脚本会获取并校验开发测试所需的组件，生成带版本号的离线测试 ZIP 和 SHA-256 文件。也可用 `--dependency-cache` 指向已准备好的依赖目录。

在 Windows PowerShell 5.1 用 `tests/verify.ps1` 验证安装、取消和原址升级。GitHub Actions 也会构建和运行测试。源码只包含空白配置模板。安装后可在「关于 67影院」配置自己的 TMDB 凭据，或使用公共目录。

仓库文本使用 UTF-8 和 LF 换行。PowerShell 脚本带 BOM，让 Windows PowerShell 5.1 能正确读取中文，其余文本使用无 BOM 的 UTF-8。构建时，安装包中的 `.cmd` 会写成 Windows 使用的 CRLF 换行。可以运行 `python tests/check-encoding.py` 检查已纳入 Git 的文件，GitHub Actions 会在构建前执行相同检查。

在 Windows PowerShell 5.1 运行 `tests/verify-core.ps1` 可验证旧配置兼容、下载目录切换后的会话保留、95% 完播阈值、续播记录和诊断恢复。此测试使用独立的临时目录。

应用在安装目录的 `desktop-diagnostics.json` 中保留最近 100 条事件，用于退出后排查问题。记录只有应用版本、事件类型和时间，可以从「关于 67影院」导出。

Windows 主入口负责组装窗口、切换页面和协调退出。搜索、下载、媒体库和播放器各自注册并处理所属控件的事件。下层 PowerShell 模块通过参数取得所需的数据，可以脱离窗口运行。

| 模块 | 负责的行为 |
| --- | --- |
| `SettingsStore.psm1` | 读取旧配置、补齐默认值、原子写入 JSON |
| `FilePaths.psm1` | 定位本机工具，校验媒体与下载文件的操作范围 |
| `DownloadService.psm1` | 使用调用方传入的配置连接 aria2、管理队列 |
| `MediaLibrary.psm1` | 用显式指定的目录扫描媒体库、按季索引、合并手动链接的文件夹 |
| `PlaybackHistory.psm1` | 按记录文件读写续播状态，写入失败时恢复旧状态 |
| `SearchSession.psm1` | 管理一次搜索会话的结果、返回路径、排队与缓存 |
| `TitleCatalog.psm1` | 解析中文片名与年份，匹配别名并筛选公共目录结果 |

可运行 `tests/verify-architecture.ps1` 验证模块可独立加载，并核对两份配置、媒体索引、续播历史和搜索会话的隔离。GitHub Actions 会在构建 Windows 安装包前运行这项检查。

无 TMDB 凭据时，常用中文片名可从随包提供的中英文别名表匹配。其他中文片名会尝试 Wikidata 与 Cinemeta，覆盖范围取决于公共目录。加入年份可优先显示对应版本。别名表只收录片名、年份、类型和 IMDb 标识，综合了 Wikidata 的公开数据。

每份 ZIP 随附 SHA-256 和 `BuildManifest.json`。清单列出打包提交、每个 ZIP 成员的哈希，以及随包播放器的二进制、对应源码和构建信息哈希。候选流程会在 Windows 和 Linux 分别打包并核对 ZIP。这项检查使用同一份播放器二进制，播放器能否从源码重编译出相同字节需要另外核对。主分支候选的 GitHub 构建证明可用 `gh attestation verify <文件> --repo hjl20080421/67Cinema` 验证。Windows 受信任签名另见代码签名政策。

67影院 自有源码和文档采用 [MIT 许可证](LICENSE)。第三方组件遵循各自的许可证。构建和签名见 [mpv 构建](vendor/mpv/README.md) 和 [Code signing policy / 代码签名政策](CODE_SIGNING.md)。

## 数据致谢

片名、海报和部分元数据由 [The Movie Database（TMDB）](https://www.themoviedb.org/) 提供。在软件左侧「我的」→「关于 67影院」可查看致谢。

> This product uses the TMDB API but is not endorsed or certified by TMDB.
