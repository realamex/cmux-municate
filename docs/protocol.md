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

- **身份识别**：优先匹配 `opencode:${OPENCODE_SESSION_ID}`，未命中再回退 `${CMUX_SURFACE_ID}`。
- **全格式寻址**：`cmux-municate send` / `cmux-municate ask` 支持注册短名、`ses_...`、`opencode:ses_...`、`surface:N`、UUID、`cmux://workspace/<stableId>`、`cmux://surface/<stableSurfaceId>`（未入表目标自动代注册）。
- **无锁 RPC 登记**：OpenCode 目标在 `registry.lock` 内仅完成本地 `sessions.json` 原子写入并立即释锁；锁外按会话 ID 加轻量 `*.context.lock` 写 `<context key="cmux-municate">`，失败时短暂加锁精确比对回滚 `.sessions[$n]` 与 `.meta[$n]`。
- **同名碰撞与冷表复活**：`spawn`/`init` 遇 `sessions.json` 已有同名 key（且非 `init` 对自身地址幂等注册）时免远程判活直接追加 4 位时间短 hash；兜底清理淘汰的条目迁入同通道 `archived.json`（上限 5000 条 FIFO，记录 `{address, meta, archived_at}`），按旧短名访问时自动判活并移回 `sessions.json`。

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
