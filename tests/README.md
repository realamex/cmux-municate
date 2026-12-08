# 测试说明

在仓库根目录执行：

```bash
for file in bin/cmux-municate bin/lib/*.sh bin/cmd/* bin/drivers/*.sh install.sh tests/*.sh; do
    bash -n "$file" || exit 1
done
CMUX_MUNICATE_NO_ASYNC_NOTIFY=1 bash tests/run.sh
npx skills add . --list
git diff --check
```

测试在临时主目录与状态目录运行，以桩脚本模拟 `cmux`、OpenCode 和 `agy`，并在同一沙盒验证安装/卸载。覆盖单入口、命名通道与显式目录、消息协议、三种驱动、新工作区落位重排、注册与清理、冷表复活和探活回退。实机验证步骤见[安装与运维](../docs/setup-and-ops.md)。
