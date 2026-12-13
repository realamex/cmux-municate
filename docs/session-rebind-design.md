# 会话身份重绑与跨 Harness 恢复设计

本文档说明 `cmux-municate` 在底层逻辑会话 ID 变更（如撤销首条消息原地重发、Fork、重建）时的身份防串扰边界与两层恢复架构；协议规范见 [protocol.md](protocol.md)，函数级契约与锁序细节见 [implementation.md](implementation.md) 第 1 节。

## 1. 各 Harness 会话 ID 变更特性与处理策略

| Harness / 驱动 | 身份绑定方式 | 底层会话 ID 变更场景 | 恢复策略 |
|---|---|---|---|
| `agy` | 窗格 ID + 逻辑 `conversationId` | 撤销第 0 轮首条消息原地重发会新建 `conversationId` | 自动溯源重绑（核验首条输入门铃头）+ `init --rebind <name>` 显式兜底 |
| `grok` | 窗格 ID + 逻辑 `sessionId` | 同窗格换发新 `sessionId` | 因 `UserPromptSubmit` 每轮触发无法证明 turn 0，统一使用 `init --rebind <name>` 显式接管 |
| `opencode` | 直接绑定 `opencode:<ses_...>` | 原地 `/undo` 不换 ID；Fork 会新建 `ses_new` 且新旧并行存活 | 不自动抢绑，需接管原名时显式执行 `init --opencode --rebind <name>` |
| `generic`（`claude`、`codex`、`opencode-pane` 等） | 仅绑定窗格 ID | 无逻辑 `session_id` 绑定 | 同窗格无影响；跨窗格接管仅在旧窗格失效后允许 `init` / `init --rebind` |

---

## 2. 安全边界与不可破坏的不变量

1. **禁止无条件同窗格覆盖**：在 `agy` / `grok` 窗格内执行 `/new` 或 `/resume <其他会话>` 切换为无关会话时，严禁自动改写 `.meta.<name>.session_id`，保持入站与出站双侧拦截。
2. **禁止抢占异窗格存活会话**：只要原逻辑会话仍在其他存活窗格打开（或终端清单不可达），无论是自动重绑还是显式 `--rebind`，一律 fail-closed 拒绝抢占。
3. **OpenCode Fork 不自动抢绑**：Fork 后新旧会话可并行存活，必须仅在显式执行 `--rebind` 时才切换注册表指向。

---

## 3. 两层恢复架构

遵循**“公共层统一契约 + 驱动层薄适配”**原则：

```mermaid
flowchart TD
  subgraph L1["第一层：全 Harness 统一显式接管"]
    R["cmux-municate init [--opencode] --rebind &lt;name&gt;\n原地接管原名并保留派生元数据"]
    G["普通同窗格同名 init 失配报错拒绝"]
    E["出站 blocked 报错附带原名与 --rebind 提示"]
  end

  subgraph L2["第二层：Hook 驱动受控溯源自动重绑"]
    C["公共层：校验唯一失配 + 旧会话非异窗格存活 + bus.jsonl 门铃事件匹配"]
    A["agy 驱动薄适配：提取首条 USER_INPUT 独立门铃头行"]
  end

  C --> A
  C -.->|未实现或无法溯源时回落| R
```

### 3.1 第一层：全 Harness 统一显式接管
- `cmux-municate init [--opencode] --rebind <name>` 仅接受已注册短名，原地接管并保留 `caller`、`spawned_at`、`registered_at` 等派生元数据，跨路由时自动清理另一侧残留字段。
- 不带 `--rebind` 的同窗格同名 `init` 遇 `session_id` 失配时报错拒绝并提示 `--rebind`，防止静默假成功。
- 出站身份失配报错附带失配原名与恢复命令提示，避免误起新名割断原发起方链路。

### 3.2 第二层：Hook 驱动受控溯源自动重绑
- 公共层仅在同窗格同驱动失配候选唯一、新逻辑会话未绑定他处、旧逻辑会话未在其他存活窗格打开，且新会话首条用户输入携带真实指向 `<name>` 的当前通道门铃事件时，才原地更新逻辑会话 ID。
- 驱动层通过可选钩子提供首条输入门铃头提取能力（当前 `agy` 实现，`grok` 与 `generic` 均静默回落至第一层显式 `--rebind`）。
