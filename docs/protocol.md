# cmux-municate 协议与数据面规范

本文档定义 `cmux-municate` 的总线目录结构、原生事件与注册表 Schema、极简门铃格式、标准回执格式及退出码约定。

---

## 1. 总线作用域与目录结构

默认使用本机全局通道，不在业务仓库写入文件。状态根为 `${XDG_STATE_HOME:-~/.local/state}/cmux-municate/`：

```text
default/                 # 全局默认通道
channels/<slug>/         # --channel <slug> 隔离通道
pending/<workspace>/     # agy 工作区状态与待投递门铃；侧边栏按工作区刷新
```

解析顺序：`--state-dir` → `--channel` → `CMUX_MUNICATE_STATE_DIR` → `CMUX_MUNICATE_CHANNEL` → OpenCode 粘性上下文的 `bus_dir` → `default/`。门铃对命名通道携带 `channel=<slug>`，对显式目录携带 `state-dir=<dir>`；全局默认省略后缀，覆盖其他 OpenCode 粘性通道时携带 `channel=default`。收到后用对应选项回复。

通道内 `sessions.json` 记录地址和 `.meta`，`bus.jsonl` 记录事件，`messages/` 保存外置正文；`archived.json` 保存可按短名复活的归档登记。

## 2. 事件 Schema（`bus.jsonl`）

每行必须严格满足以下 JSON 结构（写入前由 `bin/lib/core.sh` 内 `jq` 校验）：

```json
{
  "id": "a3f81c92",
  "ts": "2026-12-04T04:00:00Z",
  "from": "caller-name",
  "to": "callee-name",
  "type": "send | ask | answer | block",
  "ref": "parent-event-id-or-null",
  "status": "open | done | blocked",
  "cwd": "/abs/working/dir",
  "body": "message text"
}
```

| `type` | 默认 `status` | 语义与约束 |
|---|---|---|
| `send` | `done` | 单向通知或冷启动首条简报；天然闭环，不进入 `cmux-municate inbox` |
| `ask` | `open` | 发起独立问答、阻塞上报或只读复审邀请；支持逗号列表或 `all` 广播（`default/` 下仅广播本人派生的活跃子会话，`--channel` 下广播通道内其余活跃会话并自动跳过已死记录） |
| `answer` | `done` | `ref` 绑定目标 `ask.id`；提问的参与者可回复给对端，在 `bus.lock` 内按 `(from, ref)` 原子幂等去重（`dedupe-answer`） |
| `block` | `blocked` | 异常上报人工，仅允许 `to="user"` |

- **跳数保护**：`cmux-municate send` 默认限制同一根线程最多 10 跳（`CMUX_MUNICATE_MAX_HOPS`），超限拒绝写入并提示 `cmux-municate send user block --ref <id>`。
- **正文护栏**：支持 `--body-file <PATH|->` 与 `--task-file <PATH|->`（`jq --rawfile` 原子读取），文件/标准输入模式拒绝空正文或纯空白正文。
- **闭合判定**：指向 `ask` 的回复只闭合该条提问。为兼容历史记录，指向非 `ask` 线程根的回复闭合同根中先于该回复落盘、且接收方是该回答者的未闭合提问。根本身是 `ask` 时优先按直接引用解释。
- **重试与补投**：`answer` 仅允许指向 `ask` 或当前会话自身的 `answer`（拒绝 `send`/`block` 及非原回答者重试）。重复回复返回原 ID、退出 `0` 并跳过投递；若正文不同，向 stderr 提示原正文未更新。投递失败时，`answer --redeliver <ask-id|answer-id>` 使用当前会话保存的原事件补投，不接受正文、不追加日志；无匹配回复时退出 `1`。`user` 无会话投递。

---

## 3. 注册表 Schema（`sessions.json`）

```json
{
  "sessions": {
    "main-oc": "opencode:ses_xxx",
    "feat-oc": "opencode:ses_yyy",
    "review-agy": "A1B2C3D4-..."
  },
  "meta": {
    "main-oc": {
      "harness": "opencode",
      "route": "api",
      "self": true,
      "registered_at": 1764820800
    },
    "feat-oc": {
      "harness": "opencode",
      "route": "api",
      "opencode_session_id": "ses_yyy",
      "agent": "plan",
      "model": "default",
      "caller": "main-oc",
      "spawned_at": "2026-12-04T04:00:00Z",
      "registered_at": 1764820800
    }
  }
}
```

- **身份识别**：优先匹配 `opencode:${OPENCODE_SESSION_ID}`，未命中再回退 `${CMUX_SURFACE_ID}`。对 `route: "cmux"` 会话，若当前窗格命中了已绑定 `.meta.<name>.session_id` 的登记，按当前窗格同驱动 `.state` 中的 `session_id` 精确匹配唯一短名；无匹配绑定而存在失配绑定、或同窗格存在多个精确匹配短名时，均视为源会话身份偏移/歧义并按阻塞错误退出 `1`（失配报错附带失配原名与 `cmux-municate init --rebind <name>` 提示，不在无登记新窗格主动反查重绑）。
- **全格式寻址**：`cmux-municate send` / `cmux-municate ask` 支持注册短名、`ses_...`、`opencode:ses_...`、`surface:N`、`workspace:N`、`pane:N`、裸 UUID（自动区分运行时 `surface_id` / `workspace_id` / `pane_id` 与持久化 `stableId` / `stableSurfaceId`）、粘贴键值（`workspace_id=<UUID>`、`surface_id=<UUID>`）、以及 `cmux://workspace/<id>[?stable_workspace_id=...]` / `cmux://surface/<id>[?stable_surface_id=...]`（未入表目标自动代注册；多终端工作区 fail-closed 报错并列出候选，详见 [cmux-id-resolution-design.md](cmux-id-resolution-design.md)）。
- **无锁 RPC 登记**：OpenCode 目标在 `registry.lock` 内仅完成本地 `sessions.json` 原子写入并立即释锁；锁外按会话 ID 加轻量 `*.context.lock` 写 `<context key="cmux-municate">`，失败时短暂加锁精确比对回滚 `.sessions[$n]` 与 `.meta[$n]`。
- **同名碰撞、显式重绑与冷表复活**：`spawn` 遇 `sessions.json` 已有同名 key 时免远程判活直接追加 4 位时间短 hash；普通 `route: "cmux"` `init` 遇同名但地址不同时，仅在旧地址经完整终端清单（或 `opencode:` API）确认失效（`stale`）时原地覆盖并保留原名，旧窗格仍存活或探活未知时继续追加 4 位短 hash；同窗格同名执行普通 `init` 若当前 `session_id` 与旧绑定失配则拒绝退出 `1` 并提示 `--rebind`。显式接管使用 `cmux-municate init [--opencode] --rebind <name>`（仅接受既有短名）：保留 `caller`/`spawned_at` 等派生元数据并按新路由清理另一侧残留字段；旧绑定有 `session_id` 时一律按三态探活确认未在异窗格存活（`0` 存活 / `1` 放行 / `2` 清单不可达，仅 `1` 放行），通用 `cmux` 旧活窗格同样不抢占；`--opencode --rebind` 遵循 `context.lock -> registry.lock` 锁序，写上下文失败时精确回滚目标与全部已删重复别名。兜底清理淘汰的条目迁入同通道 `archived.json`（上限 5000 条 FIFO，记录 `{address, meta, archived_at}`），按旧短名访问时自动判活并移回 `sessions.json`；已绑定 `session_id` 的冷表条目适用同一唯一命中重绑规则，0 命中或多命中时退出 `1` 并保留冷表条目供后续恢复。
- **`route: "cmux"` 投递期三点校验与按需重绑**：具备生命周期 Hook 的 `cmux` 驱动（`agy` 与 `grok`）将底层逻辑会话 ID 写入窗格状态文件（`pending/<workspace>/<surface>.state` 或 `<surface>.grok.state` 的 `session_id`，`agy` 兼容读 `conversation`），并在初次登记及 Hook 首次观测到非空值时补齐 `.meta.<name>.session_id`（无显式 `harness` 时同步记录 `meta.session_driver`；常规切换会话时不覆写）。对 `agy` 撤销首条消息原地重发换 `conversationId` 场景，Hook 层支持受控溯源自动重绑：仅在同窗格同驱动失配候选唯一、新 `session_id` 未绑定他处、旧 `session_id` 未在异窗格存活，且新会话 `transcript.jsonl` 前 10 行首个 `USER_INPUT` 含独立门铃头行并匹配当前通道与 `bus.jsonl` 真实 `(id, type, from, to)` 事件时，才原地更新 `.meta.<name>.session_id`。`send` / `ask` / `answer` 投递给已绑定 `session_id` 的目标时，核验「源会话 + `cmux` 窗格 + 目标会话」三点一致：原窗格存活且 `.state` 匹配则直接投递；若原窗格已销毁、进程已退出或已切换为其他会话，则扫描完整存活终端清单中同驱动的 `.state` 按 `session_id` 精确反查——仅恰好命中 1 个存活窗格时原地重绑 `.sessions[$name]` 并完成投递，命中 0 个或多个时均按阻塞错误退出 `1`；异步待投递队列粘贴前同样复核 `session_id`。未绑定 `session_id` 的通用 `cmux` Harness 保持窗格存活校验并以 `init` 原地覆盖 `stale` 兜底。

---

## 4. 门铃协议与标准回执格式

### 4.1 极简门铃格式

独立帧头由 `municate_frame_header()` 生成：

```text
[cmux-municate <type> · <from> · <id>]
```

- `ref=<id>`：仅在 `type` 为 `send` / `ask` / `block` 且 `ref` 非空时附加；`answer` 省略 `ref=`。
- `channel=<slug>` / `state-dir=<dir>`：标明命名通道或显式目录；`channel=default` 覆盖接收方的非默认 OpenCode 粘性上下文。
- **长短文分流**：
  - 路由 B（`api`）：正文 ≤ 32 KB（`CMUX_MUNICATE_INLINE_MAX_BYTES`）以空行区隔全量内联；超限原子落盘 `messages/<id>.md`。
  - 路由 A（`cmux`）：去尾换行单行 ≤ 200B 且无控制符时以 `<header>\n<body>` 内联；超限或多行落盘 `messages/<id>.md`。
- **外置长文三行格式**（纯 `jq` 提取 50 字首行摘要）：
  ```text
  [cmux-municate ask · main-oc · 37280373]
  请只读复审阶段 1 改动清单与回归结果…
  完整正文(973B): <state-dir>/messages/37280373.md
  ```

### 4.2 标准输出与回执格式（OpenCode TUI `[Jump]` 契约）

- `cmux-municate spawn` stdout：`cmux-municate spawn: <name> -> <sid|surface>[ (event <id>)]`
- `cmux-municate send` / `cmux-municate ask` / `cmux-municate answer` stderr 回执：`<type> -> <recipient> (<id>)[ duplicate][ [opencode:<sid>]]`

---

## 5. 退出码规范

| 退出码 | 含义 |
|---|---|
| `0` | 执行成功（含 `cmux-municate answer` 幂等去重命中、`cmux-municate roster` 无活跃总线） |
| `1` | 运行时错误（目标不可达、投递失败、关闭工作区失败、Schema 校验失败等） |
| `2` | 参数或用法错误（未知选项、空正文、路由与 Harness 冲突等） |
