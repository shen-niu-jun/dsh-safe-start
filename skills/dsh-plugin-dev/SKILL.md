---
name: dsh-plugin-dev
description: DSH 插件/Skill/脚本安全开发 SOP——新手 agent 自己开发可安装产物（skill、纯脚本、cordis 插件）的隔离开发、构建打包、安全试装、验证与回滚闭环。当用户要求"写一个插件/工具/skill"、需要修改插件源码、或要把本地开发产物装进 dsh 服务时加载本技能。
---

# dsh-plugin-dev：安全开发 SOP（新手 agent 自助）

> 定位：让新手 agent 能**自己开发** DSH 可安装产物，且绝不弄崩运行环境。
> 底线：开发全程隔离；试装可回滚；先验证再让用户重启。
> 命令中的 `$DSH_HOME` / `$env:DSH_HOME` 用实际路径替换（本机示例 `F:\DSH\.dsh`）。

## 0. 开发前：先定产物类型（三层，风险递增）

| 层 | 产物 | 风险 | 生效方式 |
|---|---|---|---|
| L1 | Skill（SKILL.md） | 零 | 复制到 `$DSH_HOME/skills/<name>/`，新会话自动加载，**无需重启** |
| L2 | 纯脚本工具（.ps1/.sh） | 零 | 放独立目录（如 `$DSH_HOME/scripts/<name>/`），按需调用，无需重启 |
| L3 | cordis 插件（bundle：lib + package.json + cordis.patch.yml） | 高 | 需安全试装 + 重启才生效 |

**第一步永远是分类**：用户要的是"能给 agent 看的说明"（L1）、"能跑的命令工具"（L2）、还是"能装进服务的插件"（L3）？拿不准就按低风险做，或问用户一句确认。新手 agent 最常见的错误是把简单需求直接做成 L3。

## 1. 开发三原则

1. **隔离**：开发目录用独立工作区（如 `<workspace>/plugins/<name>/`），**绝不直接改** `$DSH_HOME/profiles/node_modules` 或运行中配置。
2. **可回滚**：每次试装前备份 manifest；失败立即回滚，不留中间态。
3. **先验证**：不验证不告知重启；dump-config 无错是底线。

## 2. L1 Skill 开发

1. 目录：`$DSH_HOME/skills/<name>/SKILL.md`（或先在开发目录写好再复制）。
2. frontmatter 必含：`name` + `description`；description 写清"何时用"（包含"当...时加载本技能"）。
3. 内容规范：中文文档、命令给 PS + bash、每步带验证命令、附"不要做的事"与"何时求助"。
4. 安装：直接复制（可用本工具包 install 流程），新会话自动加载。
5. 验证：新开会话看 skill 是否出现在可用列表；**无需重启服务**。

> 失败分支：
> - 新会话没看到该 skill → 检查目录名与 frontmatter 的 `name` 是否一致、SKILL.md 是否放在 `<name>/` 子目录下；用 `Test-Path "$env:DSH_HOME\skills\<name>\SKILL.md"` 确认复制位置。
> - frontmatter 解析失败（YAML 语法 / 缺 name）→ 用 write 工具重写 frontmatter（UTF-8 无 BOM）。
> - 误装了不想保留的 skill → 直接删除 `$DSH_HOME/skills/<name>/` 目录即可，零风险、无需回滚、无需重启。

## 3. L2 脚本开发

- 放独立目录；要求：幂等、错误处理、参数可覆盖、零第三方依赖、代码注释英文、输出带退出码。
- 先用假路径/假目录做本地 dry-run（参考 dsh-safe-start 的 backup/rollback 写法），再交付。
- 验证：手动跑一次，检查输出与退出码是否符合预期。

> 失败分支：
> - dry-run 在假路径就报错 → 修代码，别把坏脚本直接放到生产目录；真路径跑挂也不怕——脚本只该写自己目录 / 传入参数指定的位置。
> - 输出中文乱码 → PS 5.1 的 `Get-Content` 默认 ANSI 读 UTF-8；读写统一用 `[System.IO.File]::ReadAllText/WriteAllText` 显式 UTF-8（见下文 PowerShell 坑）。
> - 参数传错（数组 splat 按位置绑定，把 `-DshHome` 当成了第一个位置参数的值）→ 用哈希表 splat `@{ DshHome = $x }`（见下文坑）。
> - 脚本误改了生产配置 → 立即 `rollback.ps1 -Latest -Yes` 回滚，并给脚本加保护（先备份、显式校验路径），杜绝再次越界。

- **PowerShell 常见坑（新手 agent 必看）**：
  - **`$HOME` / `$PROFILE` 等是只读自动变量**（不区分大小写）：把路径赋给 `$home` / `$profile` 会报 "Cannot overwrite variable HOME because it is read-only"，且赋值失败后路径解析成 `C:\Users\<用户名>\...`，可能把文件写到用户目录——**实测最高频坑（一次实验 20+ 次踩中）**。一律用自定义变量名如 `$svcHome`。
  - 方法调用括号里的逗号是**参数分隔符**：`$list.Add("{0}:{1}" -f $a, $b)` 会把 `-f` 拆开只给一个参数 → 报 "Index ... less than the size of the argument list"。整表达式要再套一层括号：`$list.Add(("{0}:{1}" -f $a, $b))`。
  - **数组 splat 按位置绑定、哈希表 splat 按名字绑定**：`& script.ps1 @("-DshHome", $x)` 会把 `-DshHome` 当作第一个位置参数的值传给 `$DshHome`；要按参数名传必须用哈希表：`& script.ps1 @{ DshHome = $x; Latest = $true }`。
  - 方法链跨行不能用"下一行行首 `.Method()`"（`Unexpected token`），用行尾点号续行。
  - `Get-Content` 默认按 ANSI 读文件（PS 5.1），读 UTF-8 中文会乱码——读写统一用 `[System.IO.File]::ReadAllText/WriteAllText` 显式 UTF-8。
  - **`tar -xzf *.tgz` 通配符不展开**（PS 5.1）：`tar: *.tgz: Cannot open`——先用 `Get-ChildItem *.tgz` 取显式文件名再解压。
  - **`Test-Path` 只见"存在性"不见"内容完好"**：占位/stub 文件 Test-Path 也是 True——涉及二进制/构建产物必须 `Get-FileHash` 或读内容比对，不能只凭存在判断。

## 4. L3 cordis 插件开发（高风险，按闭环走）

### 4.1 开发（隔离目录）
- 结构：`package.json`（含 `dsh.bundle.patch` 声明 + `main`/`exports` 指向 `lib/index.js`）+ `lib/` 源码 + `cordis.patch.yml`（可选，声明激活行）。
- 参考：本机已有插件源码目录（如 `F:\DSH\plugins\dsh-web-ui`）的仓库结构与 cordis 组合写法；DSH 官方 bundle 补丁语义（`config:` 整份覆盖非合并、停用必须用 `disabled:`、行 id 全局唯一）。
- 纯 JavaScript；若环境提供 cordis 开发类 skill，先加载再动手。

**开发期常见坑（写完先自查，省一轮试装）：**
- **`config:` 整份覆盖非合并**：补丁里 `config:` 会整体替换目标配置，不是合并——只想改一个字段也要写全所有字段，否则其它配置被清空。
- **停用必须用 `disabled:`**：不写 `disabled:` 只是"没激活该行"，不代表停用旧行；停用冲突/旧实现要写 `disabled: true`。
- **行 id 全局唯一**：补丁行 id 重复会报重复注册，且同 id 只生效一个；动笔前先读现有 cordis.patch.yml 的行 id。
- **service 重复注册**：`ctx.bash` 等 service 只能一个实现；你的插件再注册同 id 服务会 `service ... has been registered` 启动失败。
- **slot 竞争**：同一 slot 多个插件提供 UI 会互相覆盖（如皮肤叠加）；先查现有补丁谁占了目标 slot。
- **presetHints 无效引用**：`presetHints` 引用了不存在的 preset → 工具 schema 出现无效 `@preset`；写完核对 preset 名真实存在，拿不准就删掉 presetHints。

### 4.2 构建与打包（如需）
- `npm pack --dry-run` 检查 `files` 字段是否含 `lib/` 与 `cordis.patch.yml`（防漏打包）。
- 构建命令一律加 `--ignore-scripts`，防原生依赖编译 / postinstall 下载挂起。
- 环境注意：`npm pack` / 构建需要网络与 registry 正常（国内建议 npmmirror）；离线时从本地仓库复制产物，跳过 npm。构建工具（tsdown/tsc 等）会往 `%LOCALAPPDATA%\npm-cache` 下载依赖，注意所在盘空间。

> 失败分支：
> - `npm pack --dry-run` 输出里没有 `cordis.patch.yml` / `lib/` → `files` 字段漏了 → 补进 `files` 再打包（**以实测输出为准**：曾记录 `@linxin666/dsh-client-ui-web-ui-settings` 旧版漏打包，实测当前 0.1.12 已包含；不要凭记忆断言某个版本漏打包）。
> - 构建挂起（下载二进制 / 编译原生模块）→ 加 `--ignore-scripts` 重跑；仍挂 → 换构建工具（rolldown/tsdown，不吃 esbuild 二进制）或改纯 JS 无构建产物。
> - `npm pack` 网络失败 → 查 registry（npmmirror）；GitHub 仓库 tarball 卡死 → `git -c http.sslBackend=openssl clone` 后本地打包。
> - 打包产物与源码不一致 → 每次改代码后**重新构建并重新复制**，不要手改 node_modules 里的产物。

### 4.3 安全试装闭环（每轮可回滚）
1. 备份 manifest（`backup.ps1` 或手动 Copy-Item）。
   > 失败：Copy-Item 被占用/拒绝 → 先 `Test-Path` 确认源文件，逐个复制；备份不成就**停手**，不许无备份试装。
2. 复制 `lib/` + `package.json` + `cordis.patch.yml` 到 `$DSH_HOME/profiles/node_modules/<scope>/<name>/`。
   > 失败：目标目录已有旧版本 → 先改名备份旧目录再复制；复制后 `Test-Path $dest\lib\index.js` 确认完整；报"文件被占用" → 告知用户重启后再试，不强行覆盖。
3. write 工具编辑 profile `package.json`（dependencies + `dsh.profile.bundles`）。
   > 失败：JSON 语法错 → write 工具重写（UTF-8 无 BOM）；补丁行 id 冲突 → 改 id 或停用旧行（见 4.1 坑）。
4. 验证：`node "$env:DSH_HOME\profiles\node_modules\@deepseek-ai\dsh\lib\bin.js" --profile web --dump-config` → 无 Error/ENOENT、无重复 id、插件行出现。
   > 失败：有 Error/重复 id → **不要继续**，立即回滚（见 5）。
5. **失败 → 立即回滚**（`rollback.ps1 -Latest -Yes` 或手动撤销 manifest 改动）→ 修代码 → 重来。
   > 没有快照 → 手动撤销：先备份当前 manifest，从 dependencies/bundles 移除该包，删除刚复制的目录。
6. 通过 → 征得用户同意 → 重启 → boot 验证（`healthcheck.ps1` 一键四层检查）。
   > 失败：重启后插件 client.js 非 200 / 页面报加载失败 → `healthcheck.ps1` 定位失败名单；确认是新插件导致 → 回滚；服务起不来 → 转 `dsh-crash-recovery`。

### 4.4 迭代修改
- 改代码 → 重新复制 `lib/` → 再 dump-config；每轮改动前先备份。
- 已激活插件的新改动需重启才生效，必须告知用户，不主动重启。
> 失败分支：迭代后行为没变 → 确认 `lib/` 确实重新复制了（对比文件时间戳/哈希）；改了 `cordis.patch.yml` 但没一并复制 → 补丁不随 `lib/` 更新，需一起复制；只改代码没重启 → 不生效是正常的，明确告知用户。

### 4.5 新手 agent 最容易犯的 10 个错误（自查表）

| # | 错误 | 后果 | 正确做法 |
|---|---|---|---|
| 1 | 直接在 `$DSH_HOME/profiles/node_modules` 里改源码 | 污染生产，崩了难定位 | 独立开发目录，隔离开发（见第 1 节） |
| 2 | 改代码不重新构建/不重新复制 `lib/` | 装的还是旧产物，白忙 | 每次改完重新打包复制，对比文件哈希 |
| 3 | 试装前不备份 manifest | 崩了无快照可回 | 每轮先 `backup.ps1` |
| 4 | 补丁用 `config:` 想"只改一个字段" | 整份覆盖，其它配置被清空 | `config:` 写全所有字段，或用最小化补丁 |
| 5 | 停用写"不激活该行"而不是 `disabled: true` | 旧行还在生效 | 停用一律 `disabled: true` |
| 6 | 补丁行 id 与现有重复 | 重复注册 / 同 id 只生效一个 | 行 id 全局唯一，先查现有补丁 |
| 7 | 注册与现有冲突的 service / 抢同一 slot | `service ... has been registered` / UI 互相覆盖 | 先三查激活区（ctx.bash 只能一个、slot 竞争） |
| 8 | presetHints 引用不存在的 preset | 工具 schema 出现无效 @preset | 核对 preset 名真实存在，或删掉 presetHints |
| 9 | 构建/打包不带 `--ignore-scripts` | postinstall 下载 / 原生编译挂起 | 一律 `--ignore-scripts` |
| 10 | dump-config 不过还让用户重启 | 服务起不来 | 验证不过绝不谈重启；失败先回滚再修 |

## 5. 失败与求助

- dump-config 失败 / 服务起不来 → **立即回滚，不要猜着改**。
- 同一问题修 3 次仍失败，或涉及深层 cordis 组合知识（service 冲突、slot 竞争、presetHints 无效引用）→ 记录现场（dump-config 输出、日志、改动清单）并告知用户；不要反复试错。
- 参考 `dsh-crash-recovery` 的故障清单。

### 5.5 与安装 SOP 的衔接（dev 产物 → 正式安装）

- 开发完的 L3 产物（lib + package.json + cordis.patch.yml）就是标准 bundle：正式安装/升级/卸载走 `dsh-plugin-install` 的完整流程（三查 → 复制 → manifest 两处声明 → dump-config → 征得同意重启 → `healthcheck.ps1 -ExpectedPlugin <pkg>`）。
- dev 试装（4.3）与正式安装的区别只在"快照与回滚"：试装每轮可回滚；正式安装要按 install 的"安装失败：立即回滚"处理。
- 卸载 dev 插件与正式插件同路径：从 dependencies/bundles 移除 + 删 node_modules 目录（不用 pnpm remove）。
- 若产物被用户长期使用 → 提醒用户走 `dsh-plugin-install` 规范化安装，别留在开发目录里裸跑。

## 6. 交叉引用

- 新手总纲 / 完整自配置旅程 → `dsh-beginner-self-config`
- 安装/卸载（dev 产物正式安装走这）→ `dsh-plugin-install`
- 配置总 SOP / 验证闭环 → `dsh-safe-config`
- 已经崩了 → `dsh-crash-recovery`
- 本 skill 自身：`dsh-plugin-dev`（安全开发 SOP，本文档）
- 一键体检（四层验证）→ `scripts/healthcheck.ps1`；快照 → `scripts/backup.ps1`；回滚 → `scripts/rollback.ps1`；守护/就绪轮询 → `scripts/watchdog.ps1`（`.sh` 版为 backup.sh / rollback.sh / watchdog.sh / healthcheck.sh）
