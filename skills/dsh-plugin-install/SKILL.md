---
name: dsh-plugin-install
description: DSH 插件手动安装 SOP——安装前检查清单、危险信号识别、npm pack 解压复制流程、manifest 编辑与 dump-config 验证、安全卸载。当需要安装/升级/卸载 dsh 插件或皮肤包，又不想把服务装崩时加载本技能。
---

# dsh-plugin-install：手动安装插件 SOP

> 唯一安全路径：**绝不跑 `pnpm install` / `dsh plugin add/remove` / `npm install`**。
> 标准流程：手动复制 + write 工具改 manifest + dump-config 验证 + 征得同意后重启。

## 0. 为什么绝不跑 pnpm

`pnpm install` 会全量重构 node_modules：重装被运行中进程占用的 node-pty → 残缺目录 → 启动失败 `Cannot find package node-pty/index.js`；还会暴露坏依赖声明（版本不存在、peer 不满足等）。手动复制流程可控、可回滚。

## 0.5 环境前置检查（不同 Windows 环境差异，先做）

| 检查 | 命令 | 说明 |
|---|---|---|
| node/npm 可用 | `node -v`；`npm -v` | 缺失先装 Node.js；npm 不在 PATH 时用全路径（`where.exe npm` 找位置）；**若 `npm` 命令报 `Unknown command: "pm"`（Windows 上 npm 解析到 `npm.ps1` shim 的参数坑），改用 `npm.cmd` 或 `cmd /c npm ...`** |
| npm registry | `npm config get registry` | 国内网络建议 npmmirror（`npm config set registry https://registry.npmmirror.com`）；`npm pack` 下载慢/失败先查这里 |
| 磁盘空间 | `Get-PSDrive C,D \| Select Name,@{n='FreeGB';e={[math]::Round($_.Free/1GB,1)}}` | `%TEMP%` 所在盘（npm pack 下载 tgz）与 `$DSH_HOME` 所在盘（复制 node_modules）都要留足；`npm cache` 默认在 `%LOCALAPPDATA%\npm-cache` 也占空间 |
| 离线/无网 | —— | 无网络时 npm pack 不可用：从已有 node_modules 副本或本地仓库目录复制，跳过 npm 步骤 |
| npx 陷阱 | —— | `npx pnpm install` 与 `pnpm install` 同样危险（危险的是被调用的命令，npx 只是下载器）；npx 每次还会写 npm cache 占空间 |
| 路径含空格/中文 | 命令全路径加引号 | 如 `C:\Users\神牛菌\...`；脚本内部同样用引号包裹 |
| PS 执行策略 | `Get-ExecutionPolicy` | 被"禁止运行脚本"挡住时：`powershell -ExecutionPolicy Bypass -File <script>.ps1` |
| GitHub 直连（schannel TLS） | `git config --global http.sslBackend openssl`（或每条 git 命令加 `-c http.sslBackend=openssl`） | GitHub 直连不通 / `git clone` 报 TLS 错误时先设这个；GitHub 不通时 npm 走 npmmirror |
| codeload tarball 极慢 | —— | 仓库 tarball 下载卡死时优先 `git clone`（openssl 后端）或已发布 npm 包，别死等 |
| 代理/离线 | `npm config get proxy`；系统代理设置 | npm pack / git clone 失败先查代理与 registry；离线时从本地副本/已有 node_modules 复制，跳过 npm（见步骤 2 失败分支） |

> 新手 agent 常见翻车：npm 命令可用，但 CWD 在 profile 目录——`npm pack` 只应在临时目录跑（见步骤 2），绝不在 profile 目录跑任何 npm/pnpm 安装命令。

## 1. 安装前检查清单（三查，每项带命令）

| # | 查什么 | 怎么查 |
|---|---|---|
| 1 | 有 `dsh.bundle.patch` 声明（无则无法作为 bundle 激活） | 读 package.json 的 `dsh` 字段 |
| 2 | 入口文件在不在（`main`/`exports` → lib/index.js） | `Test-Path lib/index.js` / `ls lib/` |
| 3 | 版本真实存在（npm 上常只有 rc 版） | `npm view <pkg> versions` |
| 4 | scripts 有无 postinstall/install/prepare | 读 package.json 的 `scripts` |
| 5 | `files` 字段与实际包内容一致（防漏打包） | `npm pack --dry-run <pkg>@<ver>` 对比 files |
| 6 | `lib/` 是否已随发布（缺则需本地构建） | 解压 tarball 后检查 |
| 7 | 是否原生依赖 / monorepo 相对路径 | 查 dependencies、仓库结构 |
| 8 | 激活行是否与现有插件冲突 | 读 profile 的 cordis.patch.yml 与现有 bundles |
| 9 | release-age 是否拦新包 | 读 `pnpm-workspace.yaml` 的 `minimumReleaseAge`（pnpm 11 默认拒绝新发布包）；有则用发布足够的版本，或把包名加入 `minimumReleaseAgeExclude` |

## 2. 危险信号（看到就停手，先处理）

| 信号 | 风险 | 处理 |
|---|---|---|
| 想跑 `pnpm install` / `dsh plugin add` | node-pty 装坏、全量重构 | 改走手动流程 |
| 原生依赖（node-pty、better-sqlite3、cpu-features） | node-gyp 编译，Windows 无 VS 工具链挂起/EPERM | `--ignore-scripts`；只用已构建产物 |
| monorepo 根包 `file:` 安装 + `../packages/` 相对路径 | 子包解析失败 | 避开，或整仓保留布局 |
| repository-plugin / `.dsh-plugin` 格式 | 当前 DSH 无此机制，装了不激活 | 先验证机制存在 |
| `files` 字段漏了 cordis.patch.yml | ENOENT、装了不激活 | 从仓库源补；**以 `npm pack --dry-run` 实测为准**，勿死记版本号（曾记录 web-ui-settings 旧版漏打包，现版本已包含） |
| 依赖版本不存在（声明 `^0.1.0` 只有 rc） | ERR_PNPM_NO_MATCHING_VERSION / resolve 失败 | 改成实际版本（`^0.1.0-rc.6`） |
| postinstall 下载二进制（cloudflared 等） | 网络不通挂起 | `--ignore-scripts`；或换已发布 npm 包 |
| peer 不满足 | ERESOLVE | 确认 peer 已在 node_modules 再装 |
| release-age 策略 | 新发布包被拒（用 pnpm 时） | 改 `pnpm-workspace.yaml`：`minimumReleaseAge: 0` 或 `minimumReleaseAgeExclude` 加包名（先备份，write 工具改） |
| GitHub 直连不通 / codeload 极慢 | `git clone` 报 TLS 错误 / tarball 卡死 | `git -c http.sslBackend=openssl clone <url>`；或改走 npm 包（npmmirror） |

### 2.5 危险信号逐项详解（现象→诊断→修复→验证）

**S1 想跑 `pnpm install` / `dsh plugin add`**
- 现象：`pnpm install` 全量重构 node_modules → 被运行中进程占用的 node-pty 装成残缺目录 → 启动失败 `Cannot find package node-pty/index.js`。
- 诊断：`node -e "require('$env:DSH_HOME/profiles/node_modules/node-pty')"` 是否成功；或双路径检查二进制（新版在 `prebuilds\win32-x64\pty.node`，旧版在 `build\Release\pty.node`，任一存在即可）。
- 修复：改走本文手动流程；已装坏则按 `dsh-crash-recovery` 1.1 从完好副本复制恢复。
- 验证：`--dump-config` 无错，重启后全插件 client.js 200。

**S2 原生依赖（node-pty、better-sqlite3、cpu-features）**
- 现象：node-gyp 编译挂起 / EPERM（Windows 无 VS 工具链、沙箱禁 spawn）。
- 诊断：读 package.json 的 `dependencies` 与 `scripts`（有无 install/prebuild）；`npm view <pkg>` 看是否提供预编译产物。
- 修复：一律 `--ignore-scripts` 跳过编译；只用已构建产物（lib/ 或 prebuild）；不要在本机尝试编译。
- 验证：解压后 `Test-Path lib/index.js`；dump-config 无错。

**S3 monorepo 根包 `file:` 安装 + `../packages/` 相对路径**
- 现象：子包解析失败，启动报找不到 `../packages/...`。
- 诊断：读 package.json 的 dependencies（`file:../packages/*`）。
- 修复：避开 `file:` 安装此类仓库；或整仓保留原始布局（子包一并复制进 node_modules）。
- 验证：dump-config 无 Error/ENOENT；重启后插件行出现。

**S4 repository-plugin / `.dsh-plugin` 格式**
- 现象：装了不激活、无 bundle 效果。
- 诊断：读 package.json 有无 `dsh.bundle.patch`；确认插件格式。
- 修复：当前 DSH 无 repository-plugins 机制 → 不装此类包；只有 bundle 格式可装。
- 验证：不安装即无此故障；误装后从 manifest 两处移除 + 删目录（见第 4 节）。

**S5 `files` 字段漏打包（cordis.patch.yml）**
- 现象：`ENOENT cordis.patch.yml`；装了不激活。
- 诊断：`npm pack --dry-run <pkg>@<ver>` 对比 files；解压后 `Test-Path package/cordis.patch.yml`。
- 修复：从仓库源补该文件。注意：**以实际 `npm pack --dry-run` 输出为准**——曾记录 `@linxin666/dsh-client-ui-web-ui-settings` 旧版漏打包，但实测当前 0.1.12 已包含 `cordis.patch.yml`；不要凭记忆断言某个版本漏打包，每次装前实测。
- 验证：复制后 `Test-Path $dest\cordis.patch.yml`；dump-config 无错。

**S6 依赖版本不存在**
- 现象：`ERR_PNPM_NO_MATCHING_VERSION` / resolve 失败。
- 诊断：`npm view <pkg> versions` 确认实际存在的版本（常只有 rc 版）。
- 修复：manifest 版本改成实际存在的（`^0.1.0` → `^0.1.0-rc.6`）。
- 验证：dump-config 无 Error；重启正常。

**S7 postinstall 下载二进制（cloudflared 等）**
- 现象：安装/构建挂起，卡在下载。
- 诊断：读 package.json 的 `scripts.postinstall`，看是否从 GitHub 下载二进制。
- 修复：`npm pack` 与构建一律 `--ignore-scripts`；或换已发布 npm 包。
- 验证：安装过程秒完成不挂起；包内容完整。

**S8 peer 不满足**
- 现象：ERESOLVE。
- 诊断：读 `peerDependencies`；`Test-Path "$env:DSH_HOME\profiles\node_modules\<peer包>"`。
- 修复：先手动把 peer 包放进 node_modules（按本流程装一次），再装本包。
- 验证：dump-config 无错；重启后无 ERESOLVE。

**S9 release-age 策略**
- 现象：新发布包被拒（仅走 pnpm 时出现；如 ERR_PNPM_NO_MATCHING_VERSION 之外的"发布太新"类拒绝）。
- 诊断：读 `pnpm-workspace.yaml` 的 `minimumReleaseAge`（pnpm 11 默认）。
- 修复：write 工具改 `pnpm-workspace.yaml`：`minimumReleaseAge: 0`，或把包名加进 `minimumReleaseAgeExclude`（先备份）。
- 验证：dump-config 无错；确认无语法/重复行。

**S10 GitHub 直连不通（schannel TLS）/ codeload 极慢**
- 现象：`git clone` 报 TLS/证书错误；仓库 tarball 卡死。
- 诊断：`git -c http.sslBackend=openssl clone <url>` 是否成功；`npm config get registry` 是否可达。
- 修复：git 加 `-c http.sslBackend=openssl`（或 `git config --global http.sslBackend openssl`）；下载优先 git clone 或 npm 包（npmmirror）。
- 验证：clone/pack 完成后文件完整可解压。

## 3. 标准安装流程（每步带命令）

> 全程在临时目录操作，不碰 profile 的 node_modules 整体结构。

### 步骤 1：备份 manifest
PowerShell：
```powershell
$ts = Get-Date -Format "yyyyMMdd-HHmmss"
Copy-Item "$env:DSH_HOME\profiles\web\package.json" "$env:DSH_HOME\profiles\web\package.json.bak-$ts"
Copy-Item "$env:DSH_HOME\profiles\web\cordis.patch.yml" "$env:DSH_HOME\profiles\web\cordis.patch.yml.bak-$ts"
```
bash：
```bash
ts=$(date +%Y%m%d-%H%M%S)
cp "$DSH_HOME/profiles/web/package.json" "$DSH_HOME/profiles/web/package.json.bak-$ts"
cp "$DSH_HOME/profiles/web/cordis.patch.yml" "$DSH_HOME/profiles/web/cordis.patch.yml.bak-$ts"
```
> 或用 `scripts/backup.ps1`（`-DshHome -ProfileName -Keep -KeepCount`） / `scripts/backup.sh`（`-h -p -k`）一键快照。
> 失败分支：Copy-Item 报"拒绝访问/被占用" → 先 `Test-Path` 确认源文件存在，逐个复制；文件被进程锁住 → 不硬来，告知用户。

### 步骤 2：下载并解压（临时目录，`--ignore-scripts` 防 postinstall 挂起）
PowerShell：
```powershell
$tmp = Join-Path $env:TEMP "dsh-install-$(Get-Date -f yyyyMMddHHmmss)"
New-Item -ItemType Directory -Path $tmp | Out-Null
Push-Location $tmp
npm pack <pkg>@<ver> --ignore-scripts
tar -xzf *.tgz
Pop-Location
```
bash：
```bash
tmp=$(mktemp -d); cd "$tmp"
npm pack <pkg>@<ver> --ignore-scripts
tar -xzf *.tgz
```
> 失败分支：
> - `npm pack` 报网络/版本错误 → `npm view <pkg> versions` 确认版本存在；`npm config get registry` 检查 registry（国内建议 npmmirror）；GitHub 相关仓库 tarball 卡死 → 改用 `git -c http.sslBackend=openssl clone` 后本地打包或直接复制产物。
> - 完全离线 → 跳过 npm：从本地仓库目录 / 已有 node_modules 复制 `lib/` + `package.json` + `cordis.patch.yml`，跳到步骤 3 三查。
> - `tar -xzf` 失败 → 下载不完整，删除 tgz 重新 pack；仍失败转上面网络排查。

### 步骤 3：三查（对照第 1 节清单）
解压后确认：`lib/` 存在、`dsh.bundle.patch` 声明、无原生编译需求、依赖版本真实存在、files 无缺失。
> 失败分支：`lib/` 缺失 / 无 `dsh.bundle.patch` / 需要 node-gyp 编译 → **停手**：该包不能按本流程装（需构建或不是 bundle 格式），换包或走 `dsh-plugin-dev` 开发流程；绝不硬装。

### 步骤 4：复制到 node_modules
PowerShell：
```powershell
$dest = "$env:DSH_HOME\profiles\node_modules\<scope>\<name>"
New-Item -ItemType Directory -Path $dest -Force | Out-Null
Copy-Item -Recurse "$tmp\package\lib" $dest
Copy-Item "$tmp\package\package.json" $dest
if (Test-Path "$tmp\package\cordis.patch.yml") { Copy-Item "$tmp\package\cordis.patch.yml" $dest }
```
bash：
```bash
dest="$DSH_HOME/profiles/node_modules/<scope>/<name>"
mkdir -p "$dest"
cp -r "$tmp/package/lib" "$dest/"
cp "$tmp/package/package.json" "$dest/"
[ -f "$tmp/package/cordis.patch.yml" ] && cp "$tmp/package/cordis.patch.yml" "$dest/"
```
> 失败分支：目标目录已有旧版本 → 先备份旧目录（改名 `<name>.bak-<时间戳>`）再复制；复制报"文件被占用"（服务运行中）→ 不强行覆盖，告知用户重启时再装；复制后 `Test-Path $dest\lib\index.js` 确认完整。

### 步骤 5：write 工具编辑 manifest
- `package.json`：`dependencies` 加 `"<pkg>": "<ver>"`；`dsh.profile.bundles` 数组加 `"<pkg>"`。
- 若包带 patch（cordis.patch.yml），确认补丁行 id 不与现有冲突、不重复激活同一 service/slot。
> 失败分支：补丁行 id 与现有冲突 / 重复激活 → 先读现有 cordis.patch.yml 与 bundles 列表，改行 id 或停用旧行；JSON/YAML 语法用 write 工具整体重写保证有效（不手工 `-replace` 拼接）。

### 步骤 6：验证
PowerShell：
```powershell
# 若 DSH_HOME 环境变量未设置，先补上（示例：F:\DSH\.dsh）
$env:DSH_HOME = "<YOUR_DSH_HOME>"
node "$env:DSH_HOME\profiles\node_modules\@deepseek-ai\dsh\lib\bin.js" --profile web --dump-config
```
bash：
```bash
export DSH_HOME="/path/to/.dsh"   # 示例路径，替换为实际 DSH_HOME
node "$DSH_HOME/profiles/node_modules/@deepseek-ai/dsh/lib/bin.js" --profile web --dump-config
```
检查：无 Error/ENOENT；无重复 id；目标插件行出现。
> 失败分支：出现任何 Error/ENOENT/重复 id → **不要继续，立即回滚**（见下节"安装失败：立即回滚"），先恢复再排查。

### 步骤 7：征得同意 → 重启 → boot 验证
- 不主动重启；告知用户后由用户重启（或用户明确授权后一次性完成）。
- 重启后：首页解析 `__DSH_BOOT__`、全部插件 client.js 200、功能层入口可见。
- 快速验证用 `scripts/healthcheck.ps1 -ExpectedPlugin <pkg>`（一键四层检查）。
> 失败分支：healthcheck 报新插件 client.js 非 200 / ExpectedPlugin 缺失 → 确认是新装插件导致后回滚；服务起不来 → 转 `dsh-crash-recovery`；页面"插件加载失败"但过会自好 → 冷启动未就绪，硬刷新（Ctrl+F5）。

### 安装失败：立即回滚（必读）
- 步骤 6 的 dump-config 有 Error/ENOENT/重复 id → **不要继续**，立即回滚：
  - `scripts/rollback.ps1 -Latest -Yes`（还原到安装前快照），或手动撤销 manifest 改动 + 删除刚复制的 node_modules 目录。
  - 没有快照（没跑过 backup）→ 手动撤销：先用 write 工具把当前 manifest 备份成 `.bak-<时间戳>`，再从 `dependencies` 与 `bundles` 移除该包，最后删除刚复制的 node_modules 目录。
- 重启后插件行异常 / 页面报加载失败 → 先 `healthcheck.ps1` 定位（哪个 client.js 非 200），确认是新装插件导致 → 回滚。
- 回滚后服务恢复 → 告知用户"安装失败，已回滚"，附根因（dump-config 输出）；不要反复重试同一种装法。

### 安装后验证清单（重启后逐项打勾）
- [ ] `--dump-config` 无 Error/ENOENT、无重复 id
- [ ] 首页有 `window.__DSH_BOOT__`，且新插件出现在 entries
- [ ] 新插件的 client.js 返回 200（healthcheck L3）
- [ ] 功能层：新插件入口/工具可见可用
- [ ] 未破坏既有功能（原有插件仍 200、皮肤仍是用户偏好那一个）

## 4. 安全卸载

不用 `pnpm remove`：
1. 备份 manifest
2. write 工具：从 `dependencies` 与 `dsh.profile.bundles` 移除该包
3. 删除 `node_modules/<scope>/<name>/` 目录
4. dump-config 验证（无 Error、无残留引用）→ 征得同意 → 重启

## 5. 新手 agent 常见错误（自查：别踩这些）

| 错误 | 后果 | 正确做法 |
|---|---|---|
| 复制了包却没在 `dependencies` 和 `bundles` 两处都声明 | 装了不激活 / dump-config 报缺依赖 | 两处都要加（write 工具） |
| 解压后直接复制整个 `package/` 而不是 `lib/`+`package.json` | node_modules 结构错乱 | 只复制 lib、package.json、（如有）cordis.patch.yml |
| 忘记 `--ignore-scripts` | postinstall 挂起/下载卡死 | npm pack / 构建都加 `--ignore-scripts` |
| 在 profile 目录跑 npm/pnpm 命令 | 全量重构 node_modules → node-pty 装坏 | 只在临时目录跑 npm pack |
| 装完不 dump-config 就让用户重启 | 崩了才后悔 | 验证不过绝不谈重启 |
| 失败后不回滚，直接改第二处 | 锅越甩越多，无法定位 | 失败先回滚，再重来 |
| 用 PowerShell 拼接 JSON | BOM/转义问题破坏 JSON.parse | 用 write 工具整体重写 |
| 一次装多个插件/皮肤 | 冲突叠加，坏了不知道谁的锅 | 一次一个，逐个验证 |
| 不备份就动手 | 崩了没有快照可回，只能手工重建 | 第一步永远 `backup.ps1`（或 Copy-Item 备份 manifest） |
| 装完不告知"需要重启才生效" | 用户以为没装上、反复重装 | 明确告知"改动已就位，重启才生效"，附验证结果 |
| PowerShell 里 `tar -xzf *.tgz` 通配符不展开 | tar 报错/解压失败 | 用显式文件名：`$tgz = Get-ChildItem *.tgz; tar -xzf $tgz.FullName` |
| `Test-Path` 返回 True 就以为文件完好 | 实为损坏 stub/占位文件，装上就崩 | 必须读内容或比对哈希（`Get-FileHash`），不能只看存在性 |
| 把 junction/符号链接当真实目录复制或统计 | 复制出链接、结构错乱 | 用 `Get-Item` 看 `LinkType`；识别链接布局（pnpm/DSH 会用 junction） |
| 复制整个 `package/`（含 src/docs/.git） | node_modules 结构臃肿错乱 | 只复制 `lib/` + `package.json` + `cordis.patch.yml`（+ 被 main/bin 引用的目录） |
| 自己装宿主闭包依赖（cordis/schemastery/@deepseek-ai/*） | 版本冲突、白费功夫 | 这些由 dsh-base 运行时提供，不要手动装；只装插件自身依赖 |
| 全局 npm 配置/DSH_HOME 指向真实环境还直接操作 | 命令写到真实 DSH | 操作前显式覆盖 `$env:DSH_HOME = <目标>` 并确认 |
| 安装器/CLI 探测 3080 误判成"服务在跑" | 写入热行或连上真实服务 | 先确认 3080 归属（真实服务 vs 你的目标 home），必要时指定非监听端口 |
| engines 版本不满足（node 过低）就放弃或无视 | 要么错过可用插件，要么忽略致命问题 | 区分 advisory（warning 不阻塞）与致命（明确报错）；先跑再说 |

## 6. 交叉引用

- 配置总 SOP / 三查三不碰 / 四层验证闭环 → `dsh-safe-config`
- 已经崩了（安装导致或任何故障）→ `dsh-crash-recovery`
- 自己开发插件/工具/skill（含打包/构建）→ `dsh-plugin-dev`
- 本 skill 自身：`dsh-plugin-install`（手动安装 SOP，本文档）
- 一键体检（四层验证）→ `scripts/healthcheck.ps1`；快照 → `scripts/backup.ps1`；回滚 → `scripts/rollback.ps1`；守护/就绪轮询 → `scripts/watchdog.ps1`（`.sh` 版为 backup.sh / rollback.sh / watchdog.sh / healthcheck.sh）
