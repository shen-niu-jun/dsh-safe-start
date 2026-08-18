---
name: dsh-safe-config
description: DSH 服务安全配置总 SOP——三查三不碰、配置修改、皮肤管理、重启与四层验证闭环，每步带命令。当需要配置/维护 dsh web 服务、修改 profile 配置（package.json / cordis.patch.yml）、激活或停用插件、管理皮肤、或在重启前做安全验证时，先加载本技能。
---

# dsh-safe-config：DSH 服务安全配置 SOP

> 适用：任何需要修改 DeepSeek Harness 服务配置的场景。
> 底线：**服务必须永远可用**——先备份、后修改、再验证、征得用户同意才重启。
> 命令中的 `$DSH_HOME` / `$env:DSH_HOME` 用实际路径替换（本机示例 `F:\DSH\.dsh`，web 端口 3080，profile 名 `web`）。

## 0. 环境速查

| 项 | 值 |
|---|---|
| DSH_HOME | `$DSH_HOME`（示例 `F:\DSH\.dsh`） |
| 生效配置 | `$DSH_HOME/profiles/<profile>/package.json`（dependencies + `dsh.profile.bundles`） |
| 补丁层 | `$DSH_HOME/profiles/<profile>/cordis.patch.yml` |
| 运行 CLI | `node $DSH_HOME/profiles/node_modules/@deepseek-ai/dsh/lib/bin.js` |
| 配置验证 | `dsh --profile <profile> --dump-config` |
| 网络 | GitHub 用 `git -c http.sslBackend=openssl`；npm/pnpm 走 npmmirror |

### 运行前自检（新手 agent 必跑，避免环境差异翻车）

- [ ] `node -v` / `npm -v` 可用（DSH 的 CLI 依赖 node；缺失先装 Node.js）
- [ ] `$PSVersionTable.PSVersion` 确认 PS 版本：5.1 的 `Get-Content` 默认按 ANSI 读 UTF-8 会乱码、`-Encoding utf8` 写 BOM；7 无此问题——脚本内统一用显式 UTF-8 读写即可通吃
- [ ] `$DSH_HOME` 所在盘是 **NTFS** 且剩余空间充足（FAT32/exFAT 上 node_modules、快照、WSL vhdx 都不可靠）
- [ ] 路径含空格/中文（如 `C:\Users\神牛菌\...`）时，命令参数一律加引号
- [ ] 若 `.ps1` 被"禁止运行脚本"策略挡住：`powershell -ExecutionPolicy Bypass -File <script>.ps1`（本工具包脚本均可这样跑）
- [ ] 公司代理/离线环境：localhost 探测不需要代理；npm/GitHub 下载失败先查 registry 与 git 后端（见环境速查）

## 1. 三查三不碰（碰任何配置/插件前必过）

### 任务路由（新手 agent 第一步：先分类，再动手）

| 用户请求 | 主用 skill | 本 skill 的角色 |
|---|---|---|
| "我是新手，帮我自配置 dsh / 完整走一遍" | `dsh-beginner-self-config`（总纲） | 提供验证闭环与重启协议 |
| "帮我装个插件/皮肤" | `dsh-plugin-install` | 提供验证闭环与重启协议 |
| "页面打不开/启动报错/插件加载失败" | `dsh-crash-recovery` | 提供验证闭环 |
| "帮我写个插件/工具/skill" | `dsh-plugin-dev` | 提供试装后的验证闭环 |
| "改配置/换皮肤/停用插件/重启前检查" | 本 skill（`dsh-safe-config`） | 主流程 |

拿不准先做哪步时：**先备份，再读对应 skill，再动手**；永远不要跳过备份直接改。

### 三查
1. **查结构**（读 package.json）：`dsh.bundle.patch` 存在？（无 = 无法作为 bundle 激活）`main`/`exports` 入口在不在？dependencies 版本真实存在（`npm view <pkg> versions` 验证）？scripts 有无 postinstall？`files` 字段与实际包内容一致？
2. **查构建**：`lib/` 是否已发布？构建是否依赖原生模块（node-gyp：node-pty、better-sqlite3、cpu-features）？是否 monorepo 相对路径（`../packages/`）？
3. **查激活**：`cordis.patch.yml` 激活哪些行？是否与现有插件冲突（`ctx.bash` 只能一个实现、同名 tool、同一 slot 竞争、皮肤叠加）？

### 三不碰
1. **不碰 pnpm 安装命令**（`pnpm install` / `dsh plugin add/remove` / `npm install`）——全量重构 node_modules，重装 node-pty → 启动失败 `Cannot find package node-pty/index.js`
2. **不碰运行中的 web 进程**（kill 断会话、文件被锁）
3. **不碰多皮肤/多冲突插件同时激活**

> 装插件细节 → `dsh-plugin-install` skill；已经崩了 → `dsh-crash-recovery` skill。

## 2. 配置修改 SOP

### 步骤 1：备份（永远第一步）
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
> 或直接用本工具包的 `scripts/backup.ps1`（`-DshHome -ProfileName -Keep -KeepCount`） / `scripts/backup.sh`（`-h -p -k`）一键快照。
> 失败分支：Copy-Item 报"拒绝访问/被占用" → 先 `Test-Path` 确认源文件存在，逐个复制；文件被进程锁住 → 不硬来，告知用户重启后再备份。`.bak-*` 与快照都失败 → **停手**，不要在没有可回滚备份的情况下继续改配置。

### 步骤 2：编辑（只用 write 工具写 JSON/YAML）
- JSON/配置一律用 write 工具整体重写；不要用 PowerShell `-replace` 拼接（单引号字符串里 `` `n `` 不转义；`Set-Content -Encoding UTF8` 写 BOM 会破坏 JSON.parse）。
- 编辑前先 read 确认现状。中文乱码先怀疑终端 GBK 显示，用 read 工具（UTF-8）确认真实内容。
> 失败分支：编辑后文件无法解析（BOM/结构错误）→ 立即用 write 工具重写为有效内容（UTF-8 无 BOM），或 `rollback.ps1 -Latest -Yes` 还原该文件；不确定改坏了什么 → 不要继续下一步，先恢复再重来。

### 步骤 3：验证（改后必须验证，不验证不许重启）
PowerShell：
```powershell
# 若 DSH_HOME 未设置环境变量，先补上（示例：F:\DSH\.dsh）
$env:DSH_HOME = "<YOUR_DSH_HOME>"
node "$env:DSH_HOME\profiles\node_modules\@deepseek-ai\dsh\lib\bin.js" --profile web --dump-config
```
bash：
```bash
export DSH_HOME="/path/to/.dsh"   # 示例路径，替换为实际 DSH_HOME
node "$DSH_HOME/profiles/node_modules/@deepseek-ai/dsh/lib/bin.js" --profile web --dump-config
```
验证清单：输出**无 `Error` / `ENOENT`**；无重复插件 id；目标插件行出现。
> 失败分支：出现 Error/ENOENT/重复 id → 看报错文件与行号定位本次改动；一次只撤销一个点再验证；撤销后仍报错 → `rollback.ps1 -Latest -Yes` 回滚；回滚后仍错 → 停手求助。dump-config 是只读检查，服务在跑也能安全反复执行。

### 步骤 4：重启（征得用户同意；不主动 kill）
- 优先由用户重启（桌面启动脚本）。用户明确授权后才代为重启，且须一次性完成：修改 → 备份 → 验证 → 重启。
- 重启后必须做 boot 验证（见下节）。
> 失败分支：
> - **用户拒绝授权 / 暂不重启** → 接受决定，明确告知"改动已就位但**不重启不生效**"，并留下验证结果与回滚方法（快照位置、`rollback.ps1 -Latest -Yes`）；不要擅自重启，也不要反复劝说。
> - 用户授权重启但服务起不来 → 看启动日志尾部 + dump-config；确认是本次改动导致 → `rollback.ps1 -Latest -Yes` 回滚 → 再请用户重启一次。
> - 授权后需要结束旧进程时，只处理明确授权范围内的进程，不要顺手 kill 其它 node.exe。

## 3. 验证闭环（每层都要过）

| 层 | 验证 | 命令（PS / bash） |
|---|---|---|
| 配置层 | dump-config 无 Error、无重复 id | 见步骤 3 |
| 清单层 | 首页解析到 `window.__DSH_BOOT__` | `Invoke-WebRequest -UseBasicParsing http://127.0.0.1:3080/` 内容含 `__DSH_BOOT__` / `curl -s http://127.0.0.1:3080/ \| grep -q __DSH_BOOT__` |
| 加载层 | 逐个插件 client.js 全 200 | 从 `__DSH_BOOT__` 的 entries 取插件名，逐个请求 `/plugins/<name>/client.js` |
| 功能层 | UI 可见入口、工具可用 | 手动浏览：设置 → 插件配置 |

> 自动跑 1-3 层：`.\scripts\healthcheck.ps1`（退出码 0=全过 / 1=有检查失败 / 2=服务不可达 / 3=配置层无法执行；L4 为 MANUAL 需人工确认）。

> 失败分支：
> - L1 配置层 FAIL → 按步骤 3 的失败分支处理（撤销本次改动 / 回滚）。
> - L2 清单层无 `__DSH_BOOT__` → 服务可能还在冷启动（等就绪轮询：`.\scripts\watchdog.ps1 -Once -CheckUrl http://127.0.0.1:3080/ -RequireBootToken`），或没起来（转 `dsh-crash-recovery`）。
> - L3 加载层某插件 client.js 非 200 → 若涉及本次改动 → 回滚；与本改动无关 → 记下失败名单另行排查，别顺手改别的。
> - L4 功能层入口不见 → 检查皮肤/入口插件是否被本次改动停用（见第 4 节）。

## 4. 皮肤管理（互斥原则）

- 皮肤包（`dsh-client-ui-skin-*`）**一次只激活一个**；多个同时激活会互相覆盖（赢家通吃），同 slot 竞争还会样式错乱。
- 入口：设置 → 插件配置 → Web UI 插件（需 `dsh-client-ui-web-ui-settings` 提供该分区）。
- 试穿皮肤零风险（纯 client 临时）；"应用"会写用户主目录下的 `cordis.patch.yml`，与 `$DSH_HOME` 不一致，重启后可能不保持。
- **尊重用户皮肤偏好，变更前先确认**；皮肤互斥（一次一个）。

**皮肤操作失败分支：**
- **叠加**：查两处补丁的皮肤激活行数量 > 1——`Select-String -Path "$env:DSH_HOME\profiles\web\cordis.patch.yml" -Pattern "dsh-client-ui-skin"` 与 `Test-Path "$HOME\.dsh\cordis.patch.yml"` → 只留一个，其余停用 → 重启验证；仍叠加 → 停用全部皮肤行恢复默认 UI。
- **入口不显示**：确认 `dsh-client-ui-web-ui-settings` 已激活（有 `dsh.bundle.patch` 声明且在 `dsh.profile.bundles` 里）→ 缺则补装（走 `dsh-plugin-install`）→ 重启；补装失败按 install 的"立即回滚"处理。
- **与用户偏好冲突**：用户明确说不要某皮肤 → 即使"应用"成功也停用该皮肤，改回用户偏好的皮肤，并向用户说明。
- **"应用"不生效**：皮肤中心"应用"写的是用户主目录 `cordis.patch.yml`，与 `$DSH_HOME` 不一致 → 改为直接在 `$DSH_HOME/profiles/<profile>/cordis.patch.yml` 激活目标皮肤，再重启。

## 5. 完成自检清单与失败兜底（改动后逐项打勾）

完成任何配置改动后，按此清单自查，缺一项都算没做完：

- [ ] 备份存在（`.bak-*` 或 `backup.ps1` 快照，路径可找回）
- [ ] `--dump-config` 通过（无 Error/ENOENT、无重复 id、目标行存在）
- [ ] 重启方案明确（已征得用户同意 / 用户自己重启 / 明确告知"不重启不生效"）
- [ ] 若已重启：`healthcheck.ps1` 四层全过（或至少首页有 `__DSH_BOOT__`、插件 client.js 全 200）
- [ ] 已告知用户结果与后续（如"需要刷新页面"、"改动 X 已生效"）

**失败兜底（任何一步失败，按序处理）：**
1. 改动未生效且服务正常 → 用 write 工具撤销本次改动 → 重新验证。
2. 服务已异常 → 立即回滚最近备份（`rollback.ps1 -Latest -Yes`）→ 验证恢复。
3. 回滚也失败 / 不确定根因 → **停手**，记录现场（dump-config 输出、日志、改动清单），告知用户求助人工；不要猜着继续改。

**改动最小化原则**：一次只改一个点（一个插件/一个配置项），改完立即验证；多个改动同时做，出问题无法定位是谁的锅。

**改动未生效排查（验证过了但行为没变）：**
1. 改了没重启 → **不重启不生效**，明确告知用户；这不是故障。
2. 重启了但页面缓存 → 硬刷新（Ctrl+F5）清冷启动残留。
3. `package.json` 与 `cordis.patch.yml` 只改了一处 → 两处要一致（dependencies/bundles 与补丁激活行）。
4. 改的是用户主目录 `cordis.patch.yml`（皮肤"应用"写入）而不是 `$DSH_HOME` 的 → 见第 4 节。
5. 停用了旧行但新行没激活 / 行 id 冲突 → dump-config 看重复 id 与激活行。
6. 仍查不出 → 记录现场求助人工；不要为了"试出效果"反复重启。

### 5.5 新手 agent 最容易犯的 10 个错误（自查表）

| # | 错误 | 后果 | 正确做法 |
|---|---|---|---|
| 1 | 不备份就改配置 | 崩了无快照可回，只能手工重建 | 永远第一步 `backup.ps1` / Copy-Item 备份 manifest |
| 2 | 一次改多个点再一起验证 | 出问题无法定位是谁的锅 | 一次只改一个点，改完立即验证 |
| 3 | 用 PowerShell `-replace` / `Set-Content` 拼 JSON | BOM、转义问题破坏 JSON.parse | 用 write 工具整体重写（UTF-8 无 BOM） |
| 4 | 改完不 dump-config 就宣布完成/谈重启 | 配置层其实还坏 | 验证不过绝不谈重启；`healthcheck.ps1` 四层过一遍 |
| 5 | 用户拒绝重启后仍擅自重启 | 违背重启协议、打断用户 | 接受决定，明确告知"不重启不生效"并留回滚方法 |
| 6 | 凭终端 GBK 乱码判断文件损坏 | 误删/误改正常文件 | 用 read 工具（UTF-8）确认真实内容 |
| 7 | kill 运行中的 web 进程 | 会话中断，agent 自己消失 | 绝不 kill；用户重启或用户明确授权 |
| 8 | 多个皮肤同时激活 | 互相覆盖（赢家通吃）、样式错乱 | 一次一个，尊重用户偏好，变更前确认 |
| 9 | 把 profile 补丁与用户主目录补丁搞混 | 改了不生效 / 重启后不保持 | 核对生效处是 `$DSH_HOME/profiles/<profile>/cordis.patch.yml` |
| 10 | 验证过不了还反复重启试 | 越试越乱、可能越修越坏 | 先撤销/回滚，记录现场求助人工 |

## 6. 交叉引用

- 新手总纲 / 完整自配置旅程 → `dsh-beginner-self-config`
- 安装/卸载插件 → `dsh-plugin-install`
- 自己开发插件/工具/skill → `dsh-plugin-dev`
- 已经崩了 → `dsh-crash-recovery`
- 本 skill 自身：`dsh-safe-config`（配置总 SOP，本文档）
- 一键体检（四层验证）→ `scripts/healthcheck.ps1`；快照 → `scripts/backup.ps1`；回滚 → `scripts/rollback.ps1`；守护/就绪轮询 → `scripts/watchdog.ps1`（`.sh` 版为 backup.sh / rollback.sh / watchdog.sh / healthcheck.sh）
