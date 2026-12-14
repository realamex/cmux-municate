# cmux 多 ID 区分与全格式目标寻址设计

本文档说明 `cmux` 中三类工作区/窗格标识的生命周期差异，以及 `cmux-municate` 对裸 UUID、粘贴键值、短引用与 `cmux://` 深链接的分层解析策略；协议规范见 [protocol.md](protocol.md)，函数级契约见 [implementation.md](implementation.md) 第 5 节。

## 1. cmux 三类 ID 的生命周期与差异

| 标识类型 | 典型来源与格式 | 内部字段与数据源 | 生命周期 | 控制 Socket / RPC 兼容性 |
|---|---|---|---|---|
| **运行时 UUID** | `Copy Workspace ID`（`workspace_id=<UUID>`）、`cmux tree --json`、`$CMUX_WORKSPACE_ID`、`$CMUX_SURFACE_ID` | `Workspace.id` / `Panel.panelId`（实时 `system.tree` 与 `surface.catalog` 的 `workspace_id` / `surface_id`） | **每次重启重新签发**，仅当前进程存活期有效 | 所有查询与输入 RPC 的**唯一权威路由 ID** |
| **稳定 UUID** | `Copy Workspace Link`（`cmux://workspace/<stableId>`）、新版 `Copy Surface Link` 的 `?stable_workspace_id=` / `?stable_surface_id=` | `Workspace.stableId` / `Panel.stableSurfaceId`（`surface.catalog` `.projections[]` 与 `session-com.cmuxterm.app.json`） | **跨重启保留**（仅恢复副本与存活实例冲突时重生成）；Pane 无稳定 ID | 控制 socket 与 `cmux tree` **不直接接受**，必须先换算为运行时 UUID |
| **短引用 Ref** | `cmux tree` 默认输出的 `workspace:<N>`、`surface:<N>`、`pane:<N>` | 会话内顺序句柄（`workspace_ref` / `surface_ref`） | **不跨重启**，关闭后编号会被复用 | 仅作入口入参即时换算，严禁跨重启持久化或直传输入类 RPC |

> **关键坑点**：
> 1. `Copy Workspace Link`（`cmux://workspace/<stableId>`）与 `Copy Workspace ID`（`workspace_id=<workspaceId>`）**不是同一个 UUID**；将 `stableId` 直接传给控制 socket 会报 `not_found`。
> 2. 将短引用 `workspace:N` 直接传给输入类 RPC 可能导致静默误投到当前焦点窗格，必须先解析为规范运行时 `surface_id`。
> 3. `session-com.cmuxterm.app.json` 存在刷盘滞后，只能作为旧版 cmux（无 `surface.catalog`）的最终兜底，且映射结果必须回查实时 `system.tree` 确认存活。

---

## 2. 分层解析架构

遵循官方 `CmuxNavigationTargetResolver` 的**“运行时优先、稳定 ID 兜底、多终端显式报歧义”**原则：

```mermaid
flowchart TD
  IN["输入目标 &lt;to&gt;<br/>先剥离 workspace_id= / surface_id= 等键值前缀"]
  P1{"前缀快判"}
  OC["ses_* / opencode:ses_*<br/>OpenCode 路由"]
  URL["cmux://workspace/* 或 cmux://surface/*<br/>同时提取路径 UUID 与 stable_* query"]
  REF["workspace:N / surface:N / pane:N<br/>直接查实时 system.tree"]
  BARE["裸 UUID（无法靠格式区分类型）"]

  L1["第 1 层：实时 system.tree<br/>surface.id -> workspace.id -> pane.id"]
  L2["第 2 层：实时 surface.catalog<br/>.projections[] 查 stable_surface_id / stable_workspace_id"]
  L3["第 3 层：session-*.json 快照兜底<br/>仅前两层未命中时查 stableId，且必回查 system.tree 存活"]
  OUT["输出唯一运行时 surface UUID<br/>多终端工作区 fail-closed 列出候选与短名"]

  IN --> P1
  P1 -->|OpenCode| OC
  P1 -->|深链接| URL --> L1
  P1 -->|短引用| REF --> OUT
  P1 -->|裸 UUID| BARE --> L1
  L1 -->|未命中| L2
  L2 -->|命中后回查 tree| OUT
  L2 -->|未命中或旧版不支持| L3
  L3 -->|命中且 tree 存活| OUT
  L1 -->|命中| OUT
```

---

## 3. 核心不变量与安全边界

1. **统一以运行时 `surface_id` 出站与登记**：无论输入是 `workspace_id`、`stableId`、`workspace:N` 还是 `cmux://` 链接，进入注册表与投递链路前必须归一为当前存活的运行时 `surface` UUID。
2. **禁止按标题 / `cwd` / 列表顺序猜测目标**：所有映射只认精确 ID（忽略大小写）；同名工作区或同目录窗格严禁启发式匹配。
3. **多终端工作区 fail-closed 报错**：无论输入为 `cmux://workspace/...`、`workspace_id=...`、`workspace:N`、`pane:N` 还是裸 `workspace`/`pane` UUID，只要实时 `system.tree` 中其下存在多个存活终端 `surface`，一律不取焦点、不按快照交集猜测，直接拒绝并在 stderr 列出全部候选 `surface_id` 及对应已登记短名。
4. **明确区分报错原因**：未命中时不再笼统报 `no live terminal`，而是区分“未在 live surface/workspace/pane 及稳定 ID 映射中找到”与“工作区存在多个终端窗格”。
5. **Skill 保持精简**：上述识别与换算全部收敛在 `cmux-municate` 代码层完成，`SKILL.md` 无需增加转写补丁，仅同步更新 `send --help` 参数说明。
