---
name: dsh-beginner-self-config
description: DSH 新手自配置总纲——当你是第一次配置/维护 dsh web 服务的新手 agent、或用户要求从头到尾完整走一遍"摸底→备份→分类→执行→验证→交差"自配置旅程时，加载本技能；它把安全配置、装插件、崩溃自愈、安全开发四个专业 skill 串成一条可执行路径，并内置新手防呆清单与一键工具速查。
---

# dsh-beginner-self-config：新手自配置 DSH 总纲

> 你是谁：第一次接手 DSH（DeepSeek Harness）服务配置的 agent，用户可能什么都不懂，把服务交给你。
> 你的底线：**服务必须永远可用**——先备份、后修改、再验证、征得用户同意才重启；崩了先回滚再诊断，绝不猜着改。
> 本技能是"总纲"，把四条专业路径串成完整旅程；细节命令在四个兄弟 skill 里，走到哪步读哪步。

## 0. 完整旅程（新手 agent 照此走一遍）

```
Step 0 环境摸底 → Step 1 先备份 → Step 2 任务分类 → Step 3 最小改动
→ Step 4 验证闭环 → Step 5 重启协议 → Step 6 交差
任何一步服务异常 → 跳到"崩溃兜底"（先回滚再诊断）
```

### Step 0：环境摸底（5 分钟，避免环境差异翻车）
PowerShell：
```powershell
# node/npm 可用（DSH CLI 依赖 node）
node -v; npm -v
# PowerShell 版本（5.1 的 Get-Content 默认 ANSI 读 UTF-8 会乱码）
$PSVersionTable.PSVersion
# DSH_HOME 与所在盘剩余空间、文件系统（必须 NTFS）
$env:DSH_HOME
Get-PSDrive C,D | Select Name, @{n='FreeGB';e={[math]::Round($_.Free/1GB,1)}}
# 执行策略（被挡时用 powershell -ExecutionPolicy Bypass -File x.ps1）
Get-ExecutionPolicy
```
- 路径含空格/中文（如 `C:\Users\神牛菌\...`）时命令一律加引号。
- 网络：GitHub 用 `git -c http.sslBackend=openssl`；npm 走 npmmirror。

### Step 1：先备份（永远第一步，不做不许继续）
```powershell
& "$env:DSH_HOME\scripts\dsh-safe-start\backup.ps1" -DshHome $env:DSH_HOME
```
或手动：把 `profiles\<profile>\package.json` / `pnpm-workspace.yaml` / `cordis.patch.yml` 复制成 `.bak-<时间戳>`。

### Step 2：任务分类（对号入座，读对应 skill）
| 用户请求 | 主走 skill | 本总纲的角色 |
|---|---|---|
| "帮我装个插件/皮肤" | `dsh-plugin-install` | 提供前后置流程 |
| "页面打不开/启动报错/加载失败" | `dsh-crash-recovery` | 跳到崩溃兜底 |
| "帮我写个插件/工具/skill" | `dsh-plugin-dev` | 提供试装验证 |
| "改配置/换皮肤/停用插件/重启前检查" | `dsh-safe-config` | 主流程 |

### Step 3：最小改动（一次只改一个点）
- 改完**立即验证**，不要攒着多个改动一起验证——出问题无法定位是谁的锅。
- JSON/YAML 一律用 write 工具整体重写，不用 PowerShell 拼接。

### Step 4：验证闭环（不验证不许说完成）
1. 配置层：`node "$env:DSH_HOME\profiles\node_modules\@deepseek-ai\dsh\lib\bin.js" --profile web --dump-config` → 无 Error/ENOENT、无重复 id
2. 清单层：首页解析到 `window.__DSH_BOOT__`
3. 加载层：全部插件 client.js 200
4. 功能层：入口/工具可见可用
> 自动跑 1-3 层：`& "$env:DSH_HOME\scripts\dsh-safe-start\healthcheck.ps1"`

### Step 5：重启协议（不主动 kill）
- **绝不 kill 运行中的 web 进程**（agent 自己就跑在 web 上）。
- 优先用户重启（桌面启动脚本）；用户明确授权后才代为重启，且一次性完成 修改→备份→验证→重启。

### Step 6：交差（逐项打勾）
- [ ] 备份存在且可找回
- [ ] dump-config 通过
- [ ] 重启方案明确（已征得同意 / 用户自己重启 / 明确告知"不重启不生效"）
- [ ] 若已重启：healthcheck 四层全过
- [ ] 已告知用户结果与后续（"需要刷新页面"、"改动 X 已生效"）

### 崩溃兜底（任何一步服务异常）
1. 先确认备份存在。
2. 服务打不开且最近改过配置 → **先 `rollback.ps1 -Latest -Yes` 回滚**到最近良好状态 → 验证能起。
3. 能起后再诊断根因；修 3 次仍复发 / 根因不明 → 停手，记录现场（dump-config、日志、改动清单），求助人工。
4. 详情走 `dsh-crash-recovery`。

## 1. 新手十大防呆（浓缩，详细在各 skill）

| # | 千万别 | 因为 | 正确做法 |
|---|---|---|---|
| 1 | 跑 `pnpm install` / `dsh plugin add` / `npm install` | 全量重构 node_modules → node-pty 装坏 → 启动失败 | 手动复制流程（dsh-plugin-install） |
| 2 | kill 运行中的 web 进程 | 会话中断、服务挂起 | 用户重启或用户授权 |
| 3 | 不备份就改配置 | 崩了没法回滚 | 永远先 backup.ps1 |
| 4 | 一次装多个插件/皮肤 | 冲突叠加，坏了找不到锅 | 一次一个，逐个验证 |
| 5 | 改完不 dump-config 就重启 | 崩了才后悔 | 验证不过绝不谈重启 |
| 6 | 用 PowerShell 拼接 JSON | BOM/转义破坏 JSON.parse | write 工具整体重写 |
| 7 | 失败后不回滚，接着改第二处 | 锅越甩越多 | 失败先回滚，再重来 |
| 8 | 凭终端乱码判断文件坏了 | 是 GBK 显示假象 | 用 read 工具（UTF-8）确认 |
| 9 | 装完不验证就让用户用 | "插件加载失败"反复出现 | healthcheck 四层过一遍 |
| 10 | 猜着改根因不明的问题 | 越修越坏 | 先回滚，记录现场，求助 |

## 2. 一键工具速查（本工具包 scripts/）

| 工具 | 用途 | 常用参数 |
|---|---|---|
| `backup.ps1` | 快照三件配置到带时间戳目录（SHA-256 清单） | `-DshHome <路径>`、`-Keep -KeepCount 20` |
| `rollback.ps1` | 列备份 / 一键还原（还原前自动备份当前） | `-List`、`-Latest`、`-Target <名字>`、`-Yes` |
| `healthcheck.ps1` | 四层体检（配置/清单/加载/功能），退出码 0/1/2/3 | `-ExpectedPlugin <pkg>`、`-SkipDumpConfig` |
| `watchdog.ps1` | 10s 轮询 3080，挂了自动拉起；`-AutoRollback` 连崩自动回滚 | `-StartCommand <启动脚本>`、`-DshHome`、`-AutoRollback`、`-LogFile` |
| `install.ps1` | 一键安装本工具包（幂等） | `-DshHome`、`-RegisterWatchdog` |

## 3. 何时求助人工

- 同一故障修 3 次仍复发（已回滚过仍不行）
- 根因不明且回滚也失败
- 需要 kill 进程 / 配置文件被锁
- 求助前备好现场：dump-config 输出、启动日志尾部、改动清单、备份位置

## 4. 交叉引用（走到哪步读哪步）

- 配置修改 / 皮肤 / 验证闭环细节 → `dsh-safe-config`
- 安装/卸载插件 → `dsh-plugin-install`
- 已经崩了 → `dsh-crash-recovery`（先读它的 0.5 应急原则）
- 自己开发插件/工具/skill → `dsh-plugin-dev`
- 一键工具 → 本工具包 `scripts/`（backup、rollback、watchdog、healthcheck）
