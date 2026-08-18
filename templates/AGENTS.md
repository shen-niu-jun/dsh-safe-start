<!-- 本文件由 dsh-safe-start 安装脚本生成：begin/end 标记之间的内容为"受管块"，
     每次重新安装会整体替换，不会叠加重复；请勿手工修改标记行。
     模板占位符 {{DSH_HOME}} / {{PROFILE}} / {{WEB_PORT}} 已在安装时按本机填充。 -->

# AGENTS.md — DSH 服务自配置铁律（全局，所有会话生效）

> 适用于任何配置/维护 DeepSeek Harness 服务的 agent。规则来自真实事故，违反任一条都可能让服务打不开。

## 底线：服务必须永远可用

- **绝不 kill 运行中的 web 进程**（端口 {{WEB_PORT}}）。agent 运行在 web 上，杀进程会中断会话并可能让服务挂起。需要重启时：先完成全部文件修改 → 备份 → 征得用户同意 → 由用户自己重启，或用户明确授权后才代为重启。
- **任何配置修改先备份**（package.json / pnpm-workspace.yaml / cordis.patch.yml），备份到带时间戳的 `.bak` 或快照目录。
- 修改后必须验证组合配置无错误：`node {{DSH_HOME}}/profiles/node_modules/@deepseek-ai/dsh/lib/bin.js --profile {{PROFILE}} --dump-config`（确认无 Error/ENOENT、无重复 id），再考虑重启。

## 装插件：绝不跑 pnpm 安装命令

- **禁止**在 profile 目录（`{{DSH_HOME}}/profiles/{{PROFILE}}`）跑 `pnpm install` / `dsh plugin add/remove` / `npm install`。它们会全量重构 node_modules：重装 node-pty（被运行中进程占用 → 残缺目录 → 启动失败 `Cannot find package node-pty/index.js`）、暴露坏依赖声明。
- 装插件的唯一安全流程（手动复制）：
  1. `npm pack <pkg>@<ver>` → `tar -xzf` 解压（`--ignore-scripts` 防 postinstall 挂起）
  2. 复制 `lib/` + `package.json` + `cordis.patch.yml` 到 `node_modules/<scope>/<name>/`
  3. 用 write 工具编辑 package.json（加 dependencies + bundles）
  4. `--dump-config` 验证（无 Error、无重复激活）
  5. 重启前告知用户

## 皮肤/UI 规则

- 皮肤包一次只激活一个，多个同时激活会互相覆盖（赢家通吃）。
- 皮肤中心入口在 设置 → 插件配置 → Web UI 插件（需 `dsh-client-ui-web-ui-settings` 提供该分区）。
- 尊重用户皮肤偏好，变更前先确认；皮肤互斥（一次一个）。

## 编码与文件

- 写 JSON/配置用 write 工具；不用 PowerShell `-replace` 拼接（`` `n `` 不转义、`Set-Content -Encoding UTF8` 写 BOM）。
- 中文乱码通常是终端 GBK 显示问题，用 read 工具（UTF-8）确认真实内容。
- GitHub 直连不通：git 用 `-c http.sslBackend=openssl`；npm 走 npmmirror。

## 环境速查（安装时替换）

- DSH_HOME: `{{DSH_HOME}}`
- 生效配置: `{{DSH_HOME}}/profiles/{{PROFILE}}/package.json` + `cordis.patch.yml`
- web 端口: {{WEB_PORT}}；profile: {{PROFILE}}
- 备份/回滚/守护脚本: `{{DSH_HOME}}/scripts/dsh-safe-start/`
