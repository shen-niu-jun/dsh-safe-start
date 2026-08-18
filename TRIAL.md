# dsh-safe-start 试用说明（给朋友）

> 目标：让完全不懂 DSH 技术细节的你，也能安全地让 AI 助手帮你装插件、换皮肤、修故障，服务不会跑崩。
> 你只需要会：解压文件、打开 PowerShell、跟着做 3 步。

## 第 0 步：确认环境（30 秒）

- 你的电脑能正常打开 DSH Web 界面（端口 3080）——是的话环境就绪。
- 需要已安装 Node.js（DSH 本身依赖，通常已有）。

## 第 1 步：解压

把 `dsh-safe-start.zip` 解压到任意位置（例如 `D:\dsh-safe-start`）。

## 第 2 步：安装（一条命令）

1. 按 `Win + R`，输入 `powershell`，回车，打开 PowerShell 窗口。
2. 进入解压目录：
```powershell
cd D:\dsh-safe-start
```
3. 运行安装：
```powershell
.\install.ps1
```
- 脚本会自动找到你的 DSH 目录；如果提示找不到，就手动指定：
```powershell
.\install.ps1 -DshHome <你的DSH目录，如 F:\DSH\.dsh>
```
- 若报"禁止运行脚本"，改用这条（允许本次运行）：
```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

## 第 3 步：验证装好了

```powershell
# 应看到 5 个 skill 目录（dsh-beginner-self-config / dsh-safe-config / dsh-crash-recovery / dsh-plugin-install / dsh-plugin-dev）
Get-ChildItem "$env:DSH_HOME\skills"

# 跑一次健康体检，应显示 ALL PASS
& "$env:DSH_HOME\scripts\dsh-safe-start\healthcheck.ps1"
```

## 开始使用（随便折腾，服务不会坏）

| 你想做什么 | 对 AI 助手说 |
|---|---|
| 装插件 | "帮我根据这个 GitHub 仓库的 README 装个插件：<链接>" 或 "帮我装个皮肤/工具插件" |
| 换皮肤 | "帮我换个皮肤（我想要某个风格，你看着选）" |
| 修故障 | "服务打不开了，帮我看看怎么回事" |
| 体检 | "帮我检查服务健康" |
| 回滚 | "刚才的改动我不想要了，帮我回滚" |

**你不需要懂任何技术细节**——助手会自己：先备份 → 安全安装 → 验证 → 崩了自动回滚；做完会用大白话告诉你改了什么、怎么恢复。

## 常见疑问

- **这会影响我现有配置吗？** 不会。安装是幂等的、带备份；工具包只新增 skills 和脚本，不改你的现有配置。
- **助手会不会把我的服务弄坏？** 工具的 skill 内置了真实事故换来的安全规则（比如禁止会导致服务崩坏的安装方式）；脚本有备份/回滚/体检。万一真出问题，一条"帮我回滚"即可恢复。
- **想卸载？** 见 README 的"卸载"一节。

## 完整手册

`README.md`（同目录）有全部细节：急救表、FAQ、脚本用法。
