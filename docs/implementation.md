# cmux-municate 公共施工细节文档

本文档记录 `cmux-municate` 各核心模块的函数级契约、锁序、状态机与排障要点（用于重新实现与定位问题）；总体架构见 [architecture.md](architecture.md)，协议与数据面规范见 [protocol.md](protocol.md)。

---

## 1. 会话身份重绑与跨 Harness 恢复

> **设计依据**：[session-rebind-design.md](session-rebind-design.md)

### 1.1 异窗格防抢占与锁/Trap 约束（`bin/lib/registry.sh`）
- `municate_sid_live_elsewhere "$driver" "$sid" "${exclude_surface:-}"`（三态返回：`0` 确认异窗格存活，`1` 确认无异窗格存活，`2` 终端清单不可用）：
  - 调用 `municate_terminal_inventory`（失败时返回 `2`，调用方必须 fail-closed，仅返回 `1` 时放行）。
  - 排除当前规范窗格（同时比对 UUID 与 `surface:N` ref；`$exclude_surface` 为空时不排除任何窗格，供 `cmux -> api` 场景使用）。
  - 逐窗格检查同 `$driver` 下 `municate_pane_session_id "$driver" "$w" "$s" == "$sid"`，命中返回 `0`，全部未命中返回 `1`。
- **Bash 3.2 `EXIT trap` 约束**：`municate_cmux_target` 与 `municate_bind_pane_hook` 中涉及局部 `tmp` 的 `trap` 必须在注册时捕获 `$(printf '%q' "$tmp")`，否则局部 `tmp` 离开作用域后会因 `set -u` 中断清理并跳过 `agent_operation_unlock`。

### 1.2 显式重绑与失配拦截（`bin/cmd/init`、`bin/lib/core.sh`）
- **命令形态**：`cmux-municate init [bus options] [--opencode] [--rebind] [--as HARNESS] <name>`。
- **`--rebind` 公共校验**：
  - `<name>` 必须已存在于 `.sessions`，否则报 `cannot rebind unknown session '$name'` 并退出 `1`。
  - 旧登记有非空 `old_sid` 时，无论新旧 `session_id` 是否相等、也无论新目标是 `cmux` 还是 `api`，均按旧绑定驱动（`old_session_driver` 优先于旧 `harness` 推导驱动）调用 `municate_sid_live_elsewhere`：仅返回 `1` 放行，返回 `0` 报错仍在其他窗格打开，返回 `2` 报错无法获取存活终端清单。
  - 旧登记为无 `session_id` 的通用 `cmux` 且 `old_address != $address && old_address != $ref` 时，校验 `municate_live_surfaces confirmed`，旧窗格仍存活或清单不可用均退出 `1`。
  - **跨路由字段清理**：`api -> cmux` 置 `route: "cmux"`，删 `opencode_session_id`/`agent`（未传 `--as` 时删旧 `harness`）；`cmux -> api` 置 `route: "api"`、`harness`（默认 `opencode`）、`opencode_session_id`，删 `session_id`/`session_driver`；均保留 `caller`/`spawned_at`/`registered_at`/`self`。
- **`route = "api"` 锁序与多别名回滚**：
  - 必须严格遵守 `context.lock -> registry.lock` 锁序（与 `bin/lib/core.sh` 一致），避免与 `municate_register_target` 互锁。
  - 在 `registry.lock` 下快照 `$name` 的 `before` 与所有待删重复别名 `{key: [addr, meta]}`，原子写盘记录 `after` 后释放 `registry.lock`，再调 `municate_finish_registration "$address" "$name" "$before" "$after" '' null "$aliases"` 写 OpenCode 上下文；RPC 失败时仅在目标仍等于 `$after` 且各别名 key 仍为空时逐条回滚。
- **`route = "cmux"` 行为**：
  - `--rebind` 下若新目标为 Hook 驱动（`agy`/`grok`）却拿不到有效 `$binding.session_id`，报错退出 `1`；清理同窗格指向新 `session_id`（或无 `session_id`）的多余别名，保留同窗格其他 `session_id` 的独立条目。
  - 不带 `--rebind` 的同窗格同名 `init`，若 `old_sid` 与当前窗格 `sid` 失配，直接报错退出 `1` 并提示 `cmux-municate init --rebind $name`。
- **出站失配报错（`bin/lib/core.sh`）**：`municate_current_session()` 收集当前窗格失配注册名列表，拦截时保持 `source session identity does not match its registration` 前缀并附带失配原名与 `cmux-municate init --rebind <name>` 提示。

### 1.3 Hook 门铃头溯源自动重绑（`bin/lib/registry.sh`、`bin/drivers/agy.sh`）
- **`municate_bind_pane_hook`（`bin/lib/registry.sh`）**：沿用 `registry.lock -> $state_file.lock` 锁序；完成首次只读补写后，仅在同时满足以下 6 项条件时原地更新 `.meta[$candidate].session_id = $sid`：
  1. `agent_driver_has_hook "$driver" initial_doorbell` 成立（仅 `agy` 实现；`grok` 因 `UserPromptSubmit` 每轮触发无法证明 turn 0，不实现该钩子）。
  2. 注册表中尚无任何条目绑定 `$sid`。
  3. 当前窗格（匹配规范 UUID 与 `surface:N` ref）上同驱动（`session_driver` 优先于 `harness`）且 `old_sid != ""` 的失配候选恰好为 `1` 个。
  4. `"${driver}_initial_doorbell" "$sid"` 返回合法 `kind<TAB>from<TAB>event_id<TAB>bus_suffix`，且 `bus_suffix` 与当前已解析通道一致（默认通道允许空或 `channel=default`，命名通道/显式目录须等于 `municate_frame_suffix`）。
  5. `$CMUX_MUNICATE_FILE`（`bus.jsonl`）存在 `.id == $event_id and .type == $kind and .from == $from and .to == $candidate` 的真实事件。
  6. `municate_sid_live_elsewhere "$driver" "$candidate_sid" "$surface"` 返回 `1`。
- **`agy_initial_doorbell`（`bin/drivers/agy.sh`）**：
  - 校验 `$sid` 仅含 `[A-Za-z0-9_-]`，读取 `${AGY_BRAIN_DIR:-$HOME/.gemini/antigravity-cli/brain}/$sid/.system_generated/logs/transcript.jsonl` 前 10 行（`head -n 10`），用 `jq -nRer` 容错跳过半行/非 JSON 行并取第一条 `.type == "USER_INPUT"` 记录。
  - 按行扫描 `.content`，仅匹配独立行门铃头正则 `^\[cmux-municate (?<kind>send|ask|answer|block) · (?<from>[a-zA-Z0-9_-]+) · (?<id>[A-Za-z0-9]+)(?: ref=[^ \]]+)?(?: (?<bus>(?:channel|state-dir)=.+))?\]$`，输出 `kind\tfrom\tid\tbus`。
  - 注：`SessionStart` 时 `transcript.jsonl` 可能尚未落盘，由后续 `PreInvocation`/`Stop`/`turn-completion` 触发补齐；单测在 `CMUX_MUNICATE_NO_ASYNC_NOTIFY=1` 下需先触发 `Stop` 回 `idle` 再验证实际入站粘贴。

---

## 2. 工作区落位重排与 OpenCode 工作区复用

### 2.1 新工作区落位重排（`bin/drivers/generic.sh`）
- `municate_cmux_place_workspace()` 在 `new_workspace=1` 并解析出新工作区 UUID 后，优先以 `CMUX_SURFACE_ID` 在 `cmux rpc system.tree` 反查源工作区 UUID 与所属 `window.id`（未命中时再回退校验 `CMUX_WORKSPACE_ID` 存在于 `.windows[].workspaces[]`，避免 pane 移动后环境变量过时或误将 window ID 当作工作区）。
- 仅当源工作区与新工作区同属同一 `window.id` 且 UUID 不同时，统一传 UUID best-effort 执行 `cmux reorder-workspace --workspace <new_ws> --after <source_ws>`；失败或旧版 `cmux` 不支持时静默降级。
- 不处理 Workspace Group 归组；源工作区为 pinned 时沿用 `cmux` 行为落到未置顶区首行；同源连续派生呈 LIFO 顺序。

### 2.2 OpenCode 统一目录与活跃 TUI 三态检测（`bin/lib/core.sh`、`bin/drivers/opencode.sh`）
- `harness_info.opencode` 默认声明 `"spawn_cwd": "~"`，`agent_harness_spawn_cwd()` 展开为归一化 `$HOME` 传给 `session.create` 的 `location.directory`（`agy` 仍跟随 `$PWD`），统一归属 `~` 主 Resume 列表。
- `agent_opencode_has_live_tui()` 通过 `system.tree` + 单次 `ps -eo pid=,tty=,args=` 纯 Bash `case` 匹配（排除 `mini` 等非分页子命令）+ 位置参数 / `lsof -n -P` 核验真实目录，三态返回：
  - `0`：存在匹配目标目录的活跃 TUI，直接复用；
  - `1`：确认缺失，自动执行 `cmux new-workspace --name OpenCode --cwd "$target_dir" --focus false --command "<opencode> --session <sid>"`（严禁注入 `CMUX_MUNICATE_STATE_DIR`）；
  - `2`：无头环境或进程信息不可用，跳过拉起。

---

## 3. OpenCode TUI 插件实现细节（`integrations/opencode-tui/cmux-municate-ui/`）

- **依赖反转契约**：内层插件 `prompt-toolbar`（`Symbol.for("opencode.tui.prompt-toolbar")` 暴露校验过的 `setSessionPreset`）与 `grok-style-activities`（`Symbol.for("opencode.tui.grok-style-activities")` 消费外部提取器并保留 `status: "error"`）零硬编码知晓 `cmux-municate`；缺失任一侧均通过可选链静默降级。
- **前置预设绑定与零实例竞态补齐**：`syncBusPreset(sid, metadata)` 带去重 `hydrated` 集合，在 `session.created`（校验 `data.parentID` 为空且 `metadata["cmux-municate"].route === "api"`）中先于 `tabs.enabled()` / `sourceIsHere` 与 `tabs.open(sid)` 调用，保留 `null` 哨兵阻断 `lastPresetId` 覆盖显式 `--model`；`setup()` 启动时同步一次 `router.current()` 并监听 `session.viewed` 对 30 秒内新建的 `route === "api"` 会话补齐预设。
- **多窗口防重复弹 Tab**：`from_session` 非空时沿用 `sourceIsHere` 仅在发起方窗口开 Tab；`from_session` 为空（跨 Harness 派发）时，仅当 `normalizeDir(context.location?.directory) === normalizeDir(data.location?.directory)` 时调用 `tabs.open(sid)`。
- **加载顺序无关的活动卡片注册与热重载**：`tui.ts` 以 `??=` 懒初始化 `globalThis[Symbol.for("opencode.tui.grok-style-activities")]` 注册四动词卡片适配器（覆盖 `[Jump]` 跳转与非零退出标红）；`dispose` 同步释放事件监听与活动卡片注册。

---

## 4. `agy` 与 Grok Build 驱动实现细节（`bin/drivers/agy.sh`、`bin/drivers/grok.sh`）

- **`agy` 驱动**：
  - 结合 6 项生命周期 Hook（`SessionStart`/`PreInvocation`/`Notification`/`Stop`/`turn-completion`/`SessionEnd`）状态机与底部 `───` 分隔线屏读识别空输入提示与弹窗保护；忙时/弹窗落盘 `pending/<workspace>/` 等空闲自动排空。
  - 启动前按 `agy models` 目录校验模型并支持 `<base>-<effort>` 目录兼容与降级；直启使用 `initial_prompt_style: "flag:-i"`。
- **`grok` 驱动**：
  - 结合 8 项生命周期 Hook（`SessionStart`/`UserPromptSubmit`/`PreToolUse`/`Notification`/`Stop`/`StopCancelled`/`StopFailure`/`SessionEnd`），过滤带 `subagentType` 的子会话事件，`Notification` 仅 `permission_prompt` 标 `blocked`、`idle_prompt` 标 `idle`，`Stop` 校验 `reason == "end_turn"`。
  - 屏读要求底部 composer 为空（兼容 `Build anything` 占位）且不含 `Ctrl+c:cancel`；直启使用 `positional` 位置参数；支持解析 `grok models` 列表行降级与可选 `context_window`（注册后入队在首个空闲窗口自动发送 `/context-window <size>`）。

---

## 5. 全格式目标寻址与 cmux 多 ID 分层解析（`bin/lib/core.sh`）

> **设计依据**：[cmux-id-resolution-design.md](cmux-id-resolution-design.md)

### 5.1 输入归一与类型限域（`municate_parse_target`、`municate_resolve_address`）
- `municate_parse_target` 优先匹配 `opencode:ses_*` / `ses_*`；对其余裸 UUID、`cmux://` 链接、短引用（`surface:N` / `workspace:N` / `pane:N`）与粘贴键值（`workspace_id=<UUID>` / `surface_id=<UUID>` / `pane_id=<UUID>`）统一委托 `municate_resolve_address "$target" any terminal`。
- **严格类型限域**：
  - `cmux://surface/<UUID>[?stable_surface_id=<UUID>]` 锁定 `kind=surface`，仅解析路径 `surface` UUID 与 `stable_surface_id`，绝不借 `stable_workspace_id` 降级到同工作区其他终端；
  - `cmux://workspace/<UUID>[?stable_workspace_id=<UUID>]` 锁定 `kind=workspace`，仅解析路径 `workspace` UUID 与 `stable_workspace_id`；
  - `workspace_id=` / `surface_id=` / `pane_id=` 与 `workspace:N` / `surface:N` / `pane:N` 锁定对应 `kind`；仅裸 UUID 保留 `kind=any` 跨类型查表。

### 5.2 三层解析链与实时回查（`municate_live_address` / `municate_cmux_catalog` / `municate_stable_address` / `municate_resolve_workspace`）
- **第 1 层（实时 `cmux rpc system.tree`）**：由 `municate_live_address` 单次扫描实时树，按 `surfaces[].id` → `workspaces[].id` → `panes[].id`（忽略大小写，同时比对 `.ref`）顺序匹配；命中目标即便无存活终端也立即终结，不继续回退。
- **第 2 层（实时 `cmux rpc surface.catalog`）**：仅第 1 层未命中且目标非 `pane`/短引用时由 `municate_cmux_catalog` + `municate_stable_address` 扫描 `.projections[]`（实测 `cmux 0.65.2` 含 `surface_id`、`workspace_id`、`panel_id`、`resource`、`stable_surface_id`、`stable_workspace_id`），跨类型时优先 `surface` 于 `workspace`，多值歧义报错。
- **第 3 层（`~/Library/Application Support/cmux/session-com.cmuxterm.app.json` 快照兜底）**：仅前两层未命中且快照可读时由 `municate_stable_address` 按 `stableSurfaceId` / `stableId` 映射运行时 ID。
- **强制实时回查与 `spawn` 兼容**：第 2/3 层命中后均重新拉取实时 `system.tree` 回查存活；`municate_resolve_workspace` 委托 `municate_resolve_address "$1" workspace "${2:-workspace}"`，保持 `mode=workspace` 返回工作区对象，兼容 `spawn` 既有调用。

### 5.3 多终端工作区消歧与错误契约（`bin/lib/core.sh`、`bin/cmd/send`）
- 当目标解析为终端（`mode=terminal`）时，收集实时树中匹配目标下所有 `type == "terminal"` 的去重存活 `surface`：
  - 恰好 1 个：返回该运行时 `surface` 对象，由 `municate_parse_target` 输出 `.id`；
  - 0 个：stderr 输出 `no live terminal in <kind> <target>`，内部返回 `2`；
  - 大于 1 个：所有工作区/窗格级输入（含 `cmux://workspace/...`、`workspace_id=...`、`workspace:N`、`pane:N` 与裸 `workspace`/`pane` UUID）一律 fail-closed，不取焦点、不按快照交集过滤，stderr 列出全部候选 `surface_id`（附 `sessions.json` 已登记短名），内部返回 `2`。
- `bin/cmd/send`（及 `ask`）遇 `municate_parse_target` 返回 `2` 时直接对外 `exit 1`，透传底层具体诊断信息而不以泛化文案覆盖；`send --help` 同步更新 `to` 说明，`SKILL.md` 保持精简不改。
