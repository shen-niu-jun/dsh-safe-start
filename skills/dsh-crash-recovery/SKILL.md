---
name: dsh-crash-recovery
description: DSH 服务故障自愈 SOP——node-pty 残缺、坏 JSON、启动失败、冷启动加载失败、皮肤叠加、kill 进程事故、依赖版本不存在等，按「现象→诊断→修复→验证」组织。当 dsh web 打不开、启动报错、插件加载失败、页面空白或怀疑配置被改坏时加载本技能。
---

# dsh-crash-recovery：故障自愈 SOP

> 原则：先确认备份与现场 → 能回滚先回滚（小问题直接修）→ 不碰运行进程 → 修完必须验证。
> 命令中的端口/路径按本机实际替换（默认 web 端口 3080）。

## 0. 通用诊断（先跑这组，再定位具体故障）

PowerShell：
```powershell
# 1) 配置是否可解析（最常见的失败源）
node "$env:DSH_HOME\profiles\node_modules\@deepseek-ai\dsh\lib\bin.js" --profile web --dump-config
# 2) 服务是否在听
Test-NetConnection 127.0.0.1 -Port 3080 | Select-Object TcpTestSucceeded
# 3) 启动日志尾部（日志位置以启动脚本为准）
Get-Content <日志文件> -Tail 100
```
bash：
```bash
# 1) 配置是否可解析
node "$DSH_HOME/profiles/node_modules/@deepseek-ai/dsh/lib/bin.js" --profile web --dump-config
# 2) 端口检查（bash 内置 /dev/tcp，无需 curl/nc）
(echo > /dev/tcp/127.0.0.1/3080) 2>/dev/null && echo UP || echo DOWN
# 3) 启动日志尾部
tail -100 <日志文件>
```
读文件一律用 read 工具（UTF-8），不要凭终端乱码判断内容损坏。

## 0.5 应急原则（先回滚，再找根因）

新手 agent 的目标是**让服务尽快恢复可用**（用户能继续工作），根因排查其次。

- **优先顺序**：确认有备份 → 服务完全打不开且最近改过配置 → **先 `rollback.ps1 -Latest -Yes` 回滚到最近良好状态** → 验证能起 → 再回头诊断根因。
- **什么情况直接修**：小问题且根因明确（坏 JSON 重写、缺文件复制、版本号改错），修复成本低于回滚。
- **什么情况先回滚**：大规模改动后崩（装了一批插件/改了 manifest）、根因不明、修了一次没好转。
- 回滚前当前状态已被 rollback 自动存成 `pre-rollback-*`，所以回滚本身也是可逆的，放心回滚。
- **回滚的边界**：`rollback.ps1` 只回 manifest（package.json / pnpm-workspace.yaml / cordis.patch.yml），**不包含 node_modules**——node-pty 等目录损坏靠手动复制修复（见 1.1），不要指望回滚能恢复目录。
- **没有快照怎么办**：先 `rollback.ps1 -List` 确认有快照；一个都没有（没跑过 backup）→ 走手动修复（`.bak-*` 复制 / 重写文件），并记住下次先备份。
- **不留中间态**：一次事故只保留一个修复动作的结果；要么修复完成，要么已回滚，不要"改了一半放着"。
- **失败分支约定**：下面每个故障都带「失败分支」——这一步没修好/输出异常时，按标注回滚、换路径或停手求助，不要反复试同一招。

## 1. 故障清单（现象 → 诊断 → 修复 → 验证）

### 1.1 node-pty 残缺
- 现象：启动失败 `Cannot find package node-pty/index.js`；node_modules 里 node-pty 目录残缺（可能残留 `node-pty.broken`）。
- 诊断（注意：**新版 node-pty 的二进制在 `prebuilds\win32-x64\pty.node`，旧版在 `build\Release\pty.node`**——只查 build\Release 会把健康环境误判成残缺，进而误删好目录。用加载测试或双路径检查）：
  ```powershell
  # 1) 加载测试（最可靠）：能 require 说明 node-pty 完好
  node -e "require('$env:DSH_HOME/profiles/node_modules/node-pty'); console.log('node-pty OK')"
  # 2) 或双路径检查二进制实际位置（prebuilds 或 build/Release 任一存在即可）
  Test-Path "$env:DSH_HOME\profiles\node_modules\node-pty\prebuilds\win32-x64\pty.node"
  Test-Path "$env:DSH_HOME\profiles\node_modules\node-pty\build\Release\pty.node"
  Get-ChildItem "$env:DSH_HOME\profiles\node_modules\node-pty" -ErrorAction SilentlyContinue
  ```
  两个 Test-Path 都 False / require 报 `Cannot find module` → 确认残缺。
- 修复：从同机完好副本**整体复制**（不要只拷几个文件）：
  ```powershell
  $src = "F:\DSH\plugins\DSH-better-sidebar\node_modules\node-pty"   # 完好副本示例
  Remove-Item "$env:DSH_HOME\profiles\node_modules\node-pty" -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item "$env:DSH_HOME\profiles\node_modules\node-pty.broken" -Recurse -Force -ErrorAction SilentlyContinue
  Copy-Item -Recurse $src "$env:DSH_HOME\profiles\node_modules\node-pty"
  ```
  找不到完好副本时，全局搜：`Get-ChildItem F:\DSH\plugins -Recurse -Filter pty.node -ErrorAction SilentlyContinue`。
- 验证：`node -e "require('$env:DSH_HOME/profiles/node_modules/node-pty')"` 成功（或 prebuilds / build\Release 任一 `pty.node` 存在）；重启后启动日志无 `Cannot find package node-pty`；`healthcheck.ps1` 四层过。
- 失败分支：
  - 删除/复制报"文件被占用"（运行中进程加载）→ 不强行删锁文件；告知用户重启时再修，或用户授权后处理。
  - 同机找不到完好副本 → 从其他机器/备份拷贝 node-pty 完整目录；都没有 → 停手求助人工（**不要**用 pnpm 重装，会再次装坏）。
  - 注意 rollback 不恢复 node_modules（见 0.5），此故障只能手动复制。
- 预防：**绝不跑 pnpm install**（全量重构会再次装坏被运行进程占用的 node-pty）。

### 1.2 坏 JSON / YAML
- 现象：dump-config 报解析错误（`Unexpected token` 等）；服务启动即退出。
- 诊断：dump-config 看报错文件与行号；read 该文件确认真实内容（排除终端 GBK 假象）。
- 修复：用 write 工具**整体重写**该文件（先 read 确认再写）；从不手工 `-replace` 拼接。写完确认无 BOM（write 工具写 UTF-8 无 BOM）。
- 验证：dump-config 无 Error；重启正常。
- 失败分支：
  - 重写后仍报解析错误 → read 看文件首字节是否 BOM / 结构是否被弄乱；确认是文件本身问题后再次用 write 整体重写，或 `rollback.ps1 -Latest -Yes` 回滚该文件（package.json / cordis.patch.yml 在快照里）。
  - 终端显示乱码 → 先用 read 工具（UTF-8）确认真实内容，**不要**凭乱码删改正常文件（GBK 显示假象）。
  - 回滚后仍坏 / 不知道坏在哪 → 停手，记录 dump-config 输出与文件内容，求助人工。

### 1.3 启动失败（配置/激活类）
- 现象：dump-config 有 Error/ENOENT；启动日志报 `service bash has been registered`（service 重复注册）等。
- 诊断：dump-config 找 Error 行与重复 id；核对 manifest：`dependencies` 与 `dsh.profile.bundles` 是否一致（装了没声明、声明了没装都会出问题）。
- 修复：write 工具修正 manifest；重复注册 → 只保留一个实现（如 `ctx.bash` 只能一个）；坏改动无法定位时用 `scripts/rollback.ps1 -Latest -Yes` 回滚到最近快照。
- 验证：dump-config 无 Error、无重复 id。
- 失败分支：
  - 修了一处还有别的 Error → 一次只修一个点，每改一次跑一次 dump-config，别批量改。
  - 修两轮仍失败 → `rollback.ps1 -List` 选快照回滚（或 `-Latest`）；回滚后仍起不来 → 记录现场（dump-config 输出、启动日志尾部、改动清单）求助人工。
  - dump-config 是只读检查，服务在跑也能安全执行；不要靠"重启试一下"来定位配置错误。

### 1.4 冷启动加载失败
- 现象：首次打开页面提示"插件加载失败"，过一会自动好；或刷新后正常。
- 诊断：多为冷启动未就绪窗口，不是真故障——用就绪轮询确认：反复请求首页直到 `__DSH_BOOT__` 出现且全部插件 client.js 返回 200。
  ```powershell
  # 单次就绪检查（退出码 0=UP，1=DOWN）：等首页出现 __DSH_BOOT__
  .\scripts\watchdog.ps1 -Once -CheckUrl http://127.0.0.1:3080/ -RequireBootToken
  # 四层体检（含逐插件 client.js 200 检查与失败名单）
  .\scripts\healthcheck.ps1
  ```
- 修复：等待 + 就绪轮询（`scripts/watchdog.ps1` 循环模式，或本机 `open-when-ready.ps1` 思路）；重启后硬刷新（Ctrl+F5）。
- 验证：`healthcheck.ps1` 输出 L1-L3 全 PASS（退出码 0），浏览器正常显示。
- 失败分支：
  - 轮询一直 DOWN / 首页始终没有 `__DSH_BOOT__` → 不是冷启动，是服务没起来 → 转 1.3 启动失败 / 1.1 node-pty。
  - 某个插件 client.js 一直非 200 → `healthcheck.ps1` 给失败名单，是持久故障 → 按对应故障处理（查 manifest / 皮肤叠加）。
  - 页面白屏但端口通 → 先 Ctrl+F5 硬刷新；仍白屏再查 L2/L3 输出。

### 1.5 皮肤叠加
- 现象：多个皮肤互相覆盖（XP 赢家通吃）；样式错乱。
- 诊断：检查激活的皮肤行数量 > 1，**两处**补丁都要看：
  ```powershell
  # profile 补丁（生效处）
  Select-String -Path "$env:DSH_HOME\profiles\web\cordis.patch.yml" -Pattern "dsh-client-ui-skin"
  # 用户主目录补丁（皮肤"应用"会写这里，与 DSH_HOME 不一致，重启后可能不保持）
  Test-Path "$HOME\.dsh\cordis.patch.yml"
  ```
- 修复：只保留一个皮肤（以用户偏好为准，变更前先确认）；其余从 `bundles` / 补丁中停用（两处补丁都核对）。
- 验证：重启后页面只呈现目标皮肤；`healthcheck.ps1` L2/L3 过。
- 失败分支：停用后仍叠加 → 两处 patch 都检查、确认激活行已清；仍不行 → 停用全部皮肤行恢复默认 UI 再验证；停用/卸载细节见 `dsh-plugin-install`。

### 1.6 kill 进程事故
- 现象：会话中断、服务挂起、端口 3080 被占但页面无响应。
- 诊断：`Get-NetTCPConnection -LocalPort 3080` 看监听进程；确认是否残留孤儿进程。
- 修复：由用户重启（任务管理器结束 node.exe → 双击启动脚本）；确有孤儿进程占用 3080 时，确认安全后清理再重启。
- 验证：等就绪轮询全 200（`healthcheck.ps1`），重新打开页面。
- 失败分支：
  - 端口仍被孤儿进程占用 → 告知用户用任务管理器结束对应 PID（`Get-NetTCPConnection -LocalPort 3080 | Select-Object OwningProcess` 给出 PID），**agent 自己不动手 kill**。
  - 用户重启后仍打不开 → 看启动日志尾部定位（见 1.3 诊断），必要时求助人工。
- 预防：**绝不 kill 运行中的 web 进程**——agent 自己就跑在 web 上，kill = 自杀（本环境真实事故：taskkill 直接断会话）。

### 1.7 依赖版本不存在
- 现象：`ERR_PNPM_NO_MATCHING_VERSION`；或启动时 resolve 失败。
- 诊断：`npm view <pkg> versions` 确认实际存在的版本（常只有 rc 版）。
- 修复：把 manifest 中版本改成实际存在的（如 `^0.1.0` → `^0.1.0-rc.6`）。
- 验证：dump-config 无 Error；重启正常。
- 失败分支：
  - `npm view` 报网络错误（无网 / registry 不通）→ `npm config get registry` 查看，必要时设 npmmirror（`npm config set registry https://registry.npmmirror.com`）；离线时无法确认版本 → 不要猜版本号，回滚该改动。
  - 服务还没崩、只是 dump-config 报版本错误 → 直接改 manifest 版本号再验证，不必回滚。
  - GitHub 直连不通（schannel TLS）是另一类网络问题 → 见 1.8 速查表。

### 1.8 其它已知坑（速查）
| 现象 | 修复 |
|---|---|
| `cannot get property "sessions" without inject` | 插件内 `ctx.sessions` 改为 `ctx.get("sessions")`（拓扑敏感） |
| `ENOENT cordis.patch.yml` | npm 漏打包，从仓库源补该文件 |
| postinstall 挂起（cloudflared 等下载二进制） | 安装时 `--ignore-scripts`；或换已发布 npm 包 |
| monorepo `../packages/` 解析失败 | 避开 `file:` 安装此类仓库，或整仓保留布局 |
| 皮肤中心入口不显示 | 缺 `dsh-client-ui-web-ui-settings` 提供的分区 |
| 原生模块（node-pty 等）被 Defender/杀毒隔离 | 查 Windows 安全中心"保护历史记录"，恢复被隔离文件并加白名单，再重新复制/重装 |
| `.ps1` 被"禁止运行脚本"挡住 | `powershell -ExecutionPolicy Bypass -File <script>.ps1` |
| `Invoke-WebRequest` 走代理失败 | localhost 探测不需要代理；外部下载失败检查系统代理与 registry |
| 工具 schema 出现无效 `@preset` | presetHints 引用了不存在的 preset → 删掉/改正 presetHints（改插件源码后重装重启） |
| GitHub 直连不通（schannel TLS） | git 加 `-c http.sslBackend=openssl`（如 `git -c http.sslBackend=openssl clone <url>`）；codeload tarball 极慢 → 用 git clone 或 npm 包 |
| `.cmd` 启动脚本中文乱码/命令不执行 | 脚本 UTF-8 被 GBK 解析 → 脚本内容纯英文或另存 ANSI；日志看真实内容用 read 工具 |

### 1.9 新手 agent 高频错误（自查表）

| # | 错误 | 后果 | 正确做法 |
|---|---|---|---|
| 1 | 没确认有备份就动手修 | 修坏了无快照可回，只能手工重建 | 修之前先跑 `backup.ps1`，或确认 `.bak-*` / 快照存在 |
| 2 | 崩了先猜根因、不先回滚 | 越改越乱，现场被破坏 | 按 0.5：有备份先 `rollback.ps1 -Latest -Yes`，能起再查根因 |
| 3 | 用 `taskkill` / `Stop-Process` 杀 node.exe | 会话中断，agent 自己消失（真实事故） | 绝不 kill；由用户重启，或用户明确授权后一次性处理 |
| 4 | 凭终端 GBK 乱码判断文件损坏 | 误删/误改正常文件 | 用 read 工具（UTF-8）确认真实内容 |
| 5 | 用 PowerShell `-replace` / `Set-Content` 拼 JSON | BOM、转义问题破坏 JSON.parse | 用 write 工具整体重写 |
| 6 | 修完不跑 dump-config / healthcheck 就宣布恢复 | 配置层其实还坏，用户一刷新又崩 | 四层验证闭环必跑（`healthcheck.ps1` 一键） |
| 7 | 修一处顺手改别处 | 出问题无法定位是谁的锅 | 一次只改一个点，改完立即验证 |
| 8 | 以为 rollback 能恢复 node_modules | node-pty 等目录不在快照里，回滚无效 | 目录损坏走 1.1 手动复制；rollback 只管 manifest |
| 9 | 把冷启动"插件加载失败"当真故障去重装 | 越弄越糟，可能真装坏 | 先就绪轮询 / `healthcheck.ps1` 确认 client.js 是否 200 |
| 10 | 同一故障修 3 次还硬试 | 浪费用户时间，可能越修越坏 | 记录现场（dump-config、日志、改动清单）求助人工 |
| 11 | 只 `Test-Path` 看到文件存在就以为完好 | 实为损坏 stub/占位文件，装上仍崩 | 读内容 / `Get-FileHash` 比对（node-pty 的 pty.node 常见假文件） |
| 12 | 把 3080 端口当成"目标服务的端口"直接探测 | 连上真实服务、误写热行/误操作 | 先确认端口归属（真实 web vs 你的目标 home），必要时指定非监听端口 |
| 13 | 全局环境变量（DSH_HOME/npm 配置）指向别处还不覆盖 | 命令写到错误环境 | 每个操作前显式 `$env:DSH_HOME = <目标>` 并 echo 确认 |

## 2. 自愈后必做：验证闭环

1. 配置层：dump-config 无 Error/ENOENT、无重复 id
2. 清单层：首页解析到 `window.__DSH_BOOT__`
3. 加载层：全部插件 client.js 返回 200
4. 功能层：目标入口/工具可见可用

> 自动跑 1-3 层：`.\scripts\healthcheck.ps1`（一键输出 PASS/FAIL 与失败插件名单）。退出码：0=全过 / 1=有检查失败 / 2=服务不可达 / 3=配置层无法执行（bin.js 缺失或 `-SkipDumpConfig`）；L4 功能层为 MANUAL，需人工确认。

## 2.5 恢复后继续工作

自愈只是第一步，还要让用户能**无缝继续**：

- 告知用户"服务已恢复"，提醒刷新页面（必要时硬刷新 Ctrl+F5，清冷启动残留）。
- 确认会话/工具可用（功能层）；若用户会话中断过，告知如何找回（重新打开页面、恢复会话）。
- **记录事故**（可选但推荐）：现象、根因、修复动作、备份位置，写进备份目录的 `notes/` 或会话笔记——下次同类事故直接查表。
- **清理现场**：删除临时的 `.broken` 目录/临时文件；确认没有遗留的半成品改动。
- **回到正轨**：如果事故发生在"装插件/改配置"进行中，按 crash-recovery 处理后，回到原任务：要么完成剩余步骤（重新走对应 SOP），要么明确告知用户任务中止原因。

## 3. 何时求助人工

- 同一故障修 3 次仍复发（已按 0.5 先回滚过仍不行）
- 不确定根因时不要猜着改（先备份，保证可回滚）
- 配置文件被进程锁住无法覆盖 → 告知用户，由用户重启后再试
- 需要 kill 进程才能恢复 → 绝不自己 kill，交由用户处理
- 求助前准备好现场：dump-config 输出、启动日志尾部、改动清单、备份位置——减少人工排查成本

## 4. 日常预防（没崩的时候做）

- 改配置前养成本工具包快照习惯：`.\scripts\backup.ps1 -Keep -KeepCount 20`（备份到 `$DSH_HOME/backups/dsh-safe-start/`，自动清理旧快照；快照三件套：package.json / pnpm-workspace.yaml / cordis.patch.yml，`-FileNames` 可自定义）。
- 定期体检：`.\scripts\healthcheck.ps1`；健康时输出 ALL PASS（退出码 0），发现非 200 插件可提前定位。
- 守护兜底（`.ps1` 用 `-AutoRollback` 参数；`.sh` 用 `AUTO_ROLLBACK=1` 环境变量）：`.\scripts\watchdog.ps1 -Port 3080 -IntervalSeconds 10 -StartCommand <启动脚本完整路径> -AutoRollback -LogFile <日志路径>`——挂了自动拉起，连崩到阈值自动 `rollback.ps1 -Latest -Yes` 再重启。先 `-Once` 试一轮再常驻：`.\scripts\watchdog.ps1 -Once`（0=UP，1=DOWN，不触发拉起）。

## 5. 交叉引用

- 配置总 SOP / 三查三不碰 / 四层验证闭环 → `dsh-safe-config`
- 手动安装/卸载插件（预防事故）→ `dsh-plugin-install`
- 自己开发插件/工具/skill（含 presetHints 等开发期问题）→ `dsh-plugin-dev`
- 本 skill 自身：`dsh-crash-recovery`（故障自愈 SOP，本文档）
- 一键体检（四层验证）→ `scripts/healthcheck.ps1`；快照 → `scripts/backup.ps1`；回滚 → `scripts/rollback.ps1`；守护/就绪轮询 → `scripts/watchdog.ps1`（`.sh` 版为 backup.sh / rollback.sh / watchdog.sh / healthcheck.sh）
