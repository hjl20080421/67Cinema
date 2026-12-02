# Code signing policy / 代码签名政策

67影院 的公开源码在 GitHub 的 `hjl20080421/67Cinema` 仓库维护。安装器使用该仓库中的构建脚本生成。产品名称为 67 Cinema，版本和源码树中的 `package/app/version.txt` 一致。

## 构建和审核

- 仓库维护者管理构建脚本与 Release。外部贡献由维护者审核。
- 安装器的 GitHub Actions 构建和升级验证见 [Windows release checks](.github/workflows/windows.yml)。
- 对将要发布的可执行文件，维护者核对构建来源、安装测试、发布说明和第三方组件材料，再审批签名。
- 正式签名后的 EXE 需要验证签名和可信时间戳。Release 同时提供 SHA-256 校验文件。

## 当前状态

项目正在准备 SignPath Foundation 申请。已有 GitHub 发行版没有该机构的签名。当前离线候选包中的 mpv 和 DirectX 组件的分发材料正在补齐。CI 在 Windows 运行器上构建和测试，公开留存校验值。详见 [第三方组件](package/第三方组件.txt)。

## 用户数据和外部服务

播放进度、观影统计、下载会话和字幕站登录信息保存在本机。片名搜索以及在线字幕会连接相应服务。可选的 TMDB 凭据只应在软件中由使用者配置。请查看 [TMDB 隐私政策](https://www.themoviedb.org/privacy-policy) 和 [SubHD 网站](https://subhd.tv/) 了解第三方服务。
