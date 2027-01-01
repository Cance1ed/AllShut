# AllShut 项目发版约定

（沿用同账号 All Set 项目的发布约定。）

## Git 提交署名

- 由助手代用户创建的提交，作者（Author）和提交者（Committer）都使用 `Cance1ed <49639598+Cance1ed@users.noreply.github.com>`。
- 提交前用 `git var GIT_AUTHOR_IDENT` 与 `git var GIT_COMMITTER_IDENT` 核对；不要修改全局 Git 配置，只在当前仓库设置或命令行指定。
- 推送前核对 `git log --format="%h %an <%ae> | %cn <%ce>"`。

## 发布平台

用户要求发布 AllShut 时，默认同时发布到以下平台（除非当次明确指定其他范围）：

- GitHub 仓库 `Cance1ed/AllShut`：推送 `main`、版本标签 `vX.Y.Z` 和带 `AllShut-X.Y.Z.zip` 安装包的正式 Release。
- CurseForge 项目 `AllShut`（游戏 World of Warcraft，Flavor `Forever`，游戏版本 `1.60.1`）。
- 新手盒子项目 `AllShut`（创作者平台 `creator.newbeebox.com`，游戏「魔兽世界：无限」，内容类型插件）。

三个平台使用相同的插件版本、游戏版本、插件内容和中英双语更新日志。发版后逐个平台核对版本记录；如果新手盒子已从 CurseForge 同步本版，核对文件并补齐双语版本日志，避免重复上传。

## 打包

- 发布包由 `node tools/package_release.js` 生成（默认输出到仓库上级目录的 `AllShut-<version>.zip`）。
- ZIP 顶层目录为 `AllShut/`，包含 `AllShut.toc`、`AllShut_Core.lua`、`AllShut.lua`、`README.md`、`CHANGELOG.md`、`LICENSE`，不包含 `tests/`、`tools/`、`.github/`。
- 版本号以 `AllShut.toc` 的 `## Version:` 为准；生成后运行 `node tests/run_tests.js` 确认测试全部通过。
