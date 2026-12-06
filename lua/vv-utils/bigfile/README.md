# `vv-utils.bigfile`

## 职责

检测大文件或疑似压缩/单行文件，并在启用后关闭高开销编辑器能力

```lua
require('vv-utils').setup({ bigfile = { size = 1024 * 1024, notify = true } })
```

- `is_big(buf, opts?) → boolean`：只做判断；`filetype=bigfile` 直接返回 `true`，否则按当前内容判定
- `limit_reason(buf, opts?) → reason, bytes`：不读取 `filetype`，可区分内容超限与已有标记。`reason` 为 `'size'`（字节数超限）、`'line_length'`（平均行长超限）或 `nil`（未超限或不可测量）；两种限制同时命中时返回 `'line_length'`。`bytes` 为已加载 buffer 的字节数或未加载文件的磁盘字节数，不可测量时为 `nil`
- `get_limits() → { soft_size, size, extended_size, line_length }`：读取当前阈值的独立快照，无需先调用 setup。除硬限制外，可在 setup 中设置 `soft_size`（默认 512 KiB）和 `extended_size`（默认 4 MiB）；它们供调用方决定何时降级，以及允许豁免字节限制到多大，不会改变 `is_big` 或自动标记。例：编辑器可对超过软阈值的源码保留着色但不挂昂贵缩进，仅在 `reason == 'size'` 时对特定文件放宽到扩展预算
- `setup(opts?)`：安装自动处理，可配置 `size`（默认 1 MiB）、`line_length`（默认 800 字节）和 `notify`。两个判断函数均使用 setup 的阈值，传入 `opts` 可单次覆盖；与阈值相等不算超限

已加载 buffer（含无名 scratch）使用 Neovim 的 UTF-8 字节偏移，按每行扣一个换行字节估算平均行长；不遍历文本。未加载的命名文件只检查磁盘大小，不推测行数

默认处理会在下个 tick 关闭命中 bigfile 的 buffer 的传统 Vim syntax（`syntax = false`），普通文件及原生 Git diff 红绿高亮不受影响。传统 syntax 不等于 Treesitter：在超大文件中跳到深处（例如 Git diff 的首个改动）时，它也可能阻塞重绘。如需恢复原语言的传统高亮，可显式启用：

```lua
require('vv-utils').setup({ bigfile = { syntax = true } })
```

这不是通用性能调优器：它只在模块被启用后工作，具体禁用策略或自定义恢复策略应由调用方明确决定
