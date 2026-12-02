# 67影院 · Windows

67影院是 Windows 桌面媒体库和播放器，支持片名搜索、按季选集、下载完成自动入库、断点续播、字幕切换和本机观影统计。

## 下载与安装

**[下载 Windows 首发版 v0.1.0](https://github.com/hjl20080421/67Cinema/releases/download/v0.1.0/67Cinema-Windows-Setup-Shared-TMDB.zip)** · [查看发布说明](https://github.com/hjl20080421/67Cinema/releases/latest)

1. 完整解压 ZIP，双击 `Setup-67Cinema.cmd`。
2. 选择安装、媒体库和下载目录，点击「安装并打开」。安装时请保持联网，安装器会自动准备 mpv、aria2 和 Python。
3. 首次启动选择「简体中文」或「English」。以后可用桌面快捷方式或安装目录里的 `Start-67Cinema.cmd` 打开。

此安装包适用于 **Windows x64**。装好后可直接用 TMDB 搜索。需要查找更多在线字幕时，在媒体库打开字幕入口，点击「配置 SubHD Cookie」，按内置教程登录验证。观影时长从安装支持统计的版本后开始累计，可在左侧「我的」查看。

## 界面预览

![我的页面，显示观影时长、近七天趋势和最近观看](my-activity.png)

![字幕选择面板，提供中文字幕、中英双语字幕、英语字幕和原片字幕](subtitle-preferences.png)

## 反馈

遇到问题时，可以在仓库的 **Issues** 提交。请写明软件版本、Windows 版本和复现步骤。提交截图或日志前，请遮住 Cookie、API Key 和个人路径。

## 源码与构建

此仓库的开发版源码为 **v0.1.1**。主程序是 `package/app/看片神器.ps1`。在 Windows x64 安装 Python 3.11 或更新版本后运行 `python build.py`，构建脚本会获取并校验开发测试所需的组件，生成带版本号的离线测试 ZIP 和 SHA-256 文件。也可用 `--dependency-cache` 指向已准备好的依赖目录。

在 Windows PowerShell 5.1 用 `tests/verify.ps1` 验证安装、取消和原址升级。GitHub Actions 也会构建和运行测试。源码只包含空白配置模板。安装后可在「关于 67影院」配置自己的 TMDB 凭据，或使用公共目录。

67影院 自有源码和文档采用 [MIT 许可证](LICENSE)。第三方组件和标识遵循各自的条款。发行候选包的第三方材料状态见 [组件说明](package/第三方组件.txt)。签名和发布流程见 [代码签名政策](CODE_SIGNING.md)。

## 数据致谢

片名、海报和部分元数据由 [The Movie Database（TMDB）](https://www.themoviedb.org/) 提供。在软件左侧「我的」→「关于 67影院」可查看致谢。

> This product uses the TMDB API but is not endorsed or certified by TMDB.
