# AllShut 项目发版约定

（沿用同账号 All Set 项目的发布约定。）

## Git 提交署名

- 由助手代用户创建的提交，作者（Author）和提交者（Committer）都使用 `Cance1ed <49639598+Cance1ed@users.noreply.github.com>`。
- 提交前用 `git var GIT_AUTHOR_IDENT` 与 `git var GIT_COMMITTER_IDENT` 核对；不要修改全局 Git 配置，只在当前仓库设置或命令行指定。
- 推送前核对 `git log --format="%h %an <%ae> | %cn <%ce>"`。

## 发布平台

用户要求发布 AllShut 时，默认同时发布到以下平台（除非当次明确指定其他范围）：

- GitHub 仓库 `Cance1ed/AllShut`：推送 `main`、版本标签 `vX.Y.Z` 和带 `AllShut-X.Y.Z.zip` 安装包的正式 Release。
- CurseForge 项目 `AllShut`，项目 ID `1926440`（游戏 World of Warcraft，Flavor `Forever`，游戏版本 `1.60.1`）。
- 新手盒子项目 `AllShut`，插件 ID `51635`（https://www.wclbox.com/games/1/PluginItem/51635?version=9 ，游戏「魔兽世界：无限」，内容类型插件，分类「聊天」ID 1001）。

三个平台使用相同的插件版本、游戏版本、插件内容和中英双语更新日志。发版后逐个平台核对版本记录；如果新手盒子已从 CurseForge 同步本版，核对文件并补齐双语版本日志，避免重复上传。

### 发布凭据与自动化

- CurseForge 上传 API 令牌（`ALLSET_CURSEFORGE_UPLOAD_TOKEN`）和新手盒子 CLI 令牌（`ALLSET_NEWBEEBOX_CLI_TOKEN`）以 GitHub Actions Secrets 的形式保存在 `Cance1ed/AllSet` 仓库中（值不可读取，但该仓库的 workflow 可以使用）。
- 因此 AllShut 的统一发布工作流位于 `Cance1ed/AllSet` 仓库的 `.github/workflows/allshut-release.yml`（`workflow_dispatch`）：
  - `setup_only=true` + `create_newbeebox=true`：仅检查/创建新手盒子项目，不上传版本（本次已创建 ID `51635`）。
  - `setup_only=false`：从 `Cance1ed/AllShut` 的 `vX.Y.Z` 标签与 Release 资产校验 ZIP 后，用 CurseForge API 上传 `AllShut-X.Y.Z.zip`，并用 `@newbeebox/newbeebox-creator-center-cli@0.1.29` 的 `ncc wow addons push` 上传到新手盒子 ID `51635`，版本名 `AllShut vX.Y.Z`，适配 `1.60.1`，更新日志取 `CHANGELOG.md` 对应段落。
- 触发方式（需有 `Cance1ed/AllSet` 仓库权限的 GitHub 令牌/gh 登录）：
  `gh workflow run allshut-release.yml --repo Cance1ed/AllSet -f version=X.Y.Z -f request_id=allshut-X.Y.Z-publish -f setup_only=false -f newbeebox_id=51635`
- 发布前先在 AllShut 本地完成：更新 `AllShut.toc` 版本号和 `CHANGELOG.md`；运行 `node tests/run_tests.js` 与 `node tools/package_release.js --check`；提交并推送 `main`；打标签 `vX.Y.Z`；创建 GitHub Release 并附上 `AllShut-X.Y.Z.zip`（该 ZIP 必须与标签内容一致，工作流会逐文件 `cmp` 校验）。

## 打包

- 发布包由 `node tools/package_release.js` 生成（默认输出到仓库上级目录的 `AllShut-<version>.zip`）。
- ZIP 顶层目录为 `AllShut/`，包含 `AllShut.toc`、`AllShut_Core.lua`、`AllShut.lua`、`README.md`、`CHANGELOG.md`、`LICENSE`，不包含 `tests/`、`tools/`、`.github/`。
- 版本号以 `AllShut.toc` 的 `## Version:` 为准；生成后运行 `node tests/run_tests.js` 确认测试全部通过。
