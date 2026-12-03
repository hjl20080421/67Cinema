# Code signing policy / 代码签名政策

67影院 的公开源码在 GitHub 的 `hjl20080421/67Cinema` 仓库维护。安装器使用该仓库中的构建脚本生成。产品名称为 67 Cinema，版本和源码树中的 `package/app/version.txt` 一致。

## 构建和审核

- [hjl20080421](https://github.com/hjl20080421) 维护源码和构建脚本，审核外部贡献，并负责审批签名请求。
- 安装器的 GitHub Actions 构建、升级验证和签名流程见 [Verify Windows installer candidate](.github/workflows/installer-candidate.yml)。
- 对将要发布的可执行文件，维护者核对构建来源、安装测试、发布说明和第三方组件材料，再审批签名。
- 正式签名后的 EXE 需要验证签名和可信时间戳。Release 同时提供 SHA-256 校验文件。

## 当前状态

已向 SignPath Foundation 提交申请，正在等待审核。签名目标是 67影院自己编译的 EXE 安装器。mpv 及其他上游工具随离线包安装，沿用各自的许可证。播放器构建将对应源码档案和校验值一并生成。详见 [mpv 构建](vendor/mpv/README.md)。

未签名的 EXE 已发布为 [GitHub 预发行版](https://github.com/hjl20080421/67Cinema/releases/tag/v0.1.1-unsigned.1)。如果 SignPath Foundation 接受申请，维护者会在 GitHub Actions 验证成功后审批签名。签名后的 EXE 必须通过签发者、Windows 信任、时间戳和安装验证。

获批后，使用 [安装器签名配置](setup/signpath-artifact.xml) 配置 SignPath 项目。将组织 ID、项目标识和签名策略标识设为 GitHub Actions 变量 `SIGNPATH_ORGANIZATION_ID`、`SIGNPATH_PROJECT_SLUG` 和 `SIGNPATH_POLICY_SLUG`，将提交者令牌保存为 GitHub Actions 密钥 `SIGNPATH_API_TOKEN`。在主分支手动运行候选安装器流程时启用 `sign_installer`。流程会保留签名并验证通过的 EXE 和校验文件，供发布时使用。

## 用户数据和外部服务

播放进度、观影统计、下载会话和用户配置保存在本机。使用在线搜索或识别片名时，片名会发给所用的目录服务。在线字幕查询使用个人 Assrt Token，仅向 Assrt API 发送该凭据。查找片源或启动下载时会连接所用目录或下载来源。检查更新时会向 GitHub 查询发行版。离线安装和播放本地媒体可以在断网时使用。

有关外部服务，请查看 [TMDB 隐私政策](https://www.themoviedb.org/privacy-policy)、[Wikimedia 隐私政策](https://foundation.wikimedia.org/wiki/Policy:Privacy_policy)、[Assrt API 说明](https://secure.assrt.net/api/doc) 和 [GitHub 隐私声明](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement)。
