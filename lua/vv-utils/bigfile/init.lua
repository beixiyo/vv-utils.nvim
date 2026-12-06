-- 大文件保护
--
-- 机制：
--   ① 注册 `.*` 的 filetype 探测函数——命中"大小阈值"或"平均行长阈值"(识别 minified)
--      即返回 filetype = 'bigfile'
--   ② 监听 FileType=bigfile，禁用重开销特性（matchparen / folding / statuscolumn /
--      conceal / completion / mini.* 系列），再在下个 tick 按 syntax 选项恢复或关闭传统高亮
--
-- 用法：
--   require('vv-utils.bigfile').setup()
--   require('vv-utils.bigfile').setup({ size = 3 * 1024 * 1024, line_length = 500 })

local api = vim.api
local M = {}

---@class vv-utils.bigfile.Ctx
---@field buf integer
---@field ft  string 原始语言，不受 syntax 开关影响
---@field syntax boolean 默认 setup 是否恢复传统 syntax @default false

---@class vv-utils.bigfile.Opts
---@field notify? boolean                             触发时弹通知 @default true
---@field soft_size? integer                          建议减少高开销能力的字节预算，不触发 bigfile @default 524288（512 KiB）
---@field extended_size? integer                      调用方显式豁免大小限制时的字节预算，不改变 bigfile 判定 @default 4194304（4 MiB）
---@field size? integer                               字节数硬阈值 @default 1048576（1 MiB）
---@field line_length? integer                        平均行长阈值（minified 识别） @default 800
---@field syntax? boolean                             默认 setup 是否恢复传统 syntax，false 可避免大文件深处重绘阻塞 @default false
---@field setup? fun(ctx: vv-utils.bigfile.Ctx): nil  自定义副作用（覆盖默认禁用项） @default 禁用 matchparen、折叠、statuscolumn、conceal、补全与 mini.animate/hipatterns，并按 syntax 恢复或关闭传统高亮
local defaults = {
  notify = true,
  soft_size = 512 * 1024,
  size = 1 * 1024 * 1024,
  extended_size = 4 * 1024 * 1024,
  line_length = 800,
  syntax = false,
  setup = function(ctx)
    if vim.fn.exists(':NoMatchParen') ~= 0 then
      vim.cmd('NoMatchParen')
    end

    for _, win in ipairs(vim.fn.win_findbuf(ctx.buf)) do
      vim.api.nvim_set_option_value('foldmethod', 'manual', { scope = 'local', win = win })
      vim.api.nvim_set_option_value('statuscolumn', '', { scope = 'local', win = win })
      vim.api.nvim_set_option_value('conceallevel', 0, { scope = 'local', win = win })
    end

    vim.b[ctx.buf].completion = false
    vim.b[ctx.buf].minianimate_disable = true
    vim.b[ctx.buf].minihipatterns_disable = true

    vim.schedule(function()
      if vim.api.nvim_buf_is_valid(ctx.buf) then
        vim.bo[ctx.buf].syntax = ctx.syntax and ctx.ft or ''
      end
    end)
  end,
}

-- setup 时解析出的阈值，供 detector 与其他调用方复用
local resolved = defaults

---共享当前生效的阈值；返回独立快照，修改它不会影响 detector 或其他调用方
---@return { soft_size: integer, size: integer, extended_size: integer, line_length: integer } limits # 三档字节预算及平均每行字节上限
function M.get_limits()
  return {
    soft_size = resolved.soft_size,
    size = resolved.size,
    extended_size = resolved.extended_size,
    line_length = resolved.line_length,
  }
end

local function check_limits(buf, opts)
  local lines = api.nvim_buf_line_count(buf)
  -- 只读 buffer 的字节偏移，覆盖未保存的修改与无名 scratch，不扫描文本
  local bytes = api.nvim_buf_get_offset(buf, lines)

  if bytes < 0 then
    -- 未加载时可用磁盘大小判断，行数未知，不能把整个文件当成一行
    local name = api.nvim_buf_get_name(buf)
    local stat = name ~= '' and vim.uv.fs_stat(name) or nil
    if not stat or stat.type ~= 'file' then return nil, nil end
    bytes = stat.size
  elseif lines > 0 and (bytes - lines) / lines > (opts and opts.line_length or resolved.line_length) then
    return 'line_length', bytes
  end

  if bytes > (opts and opts.size or resolved.size) then return 'size', bytes end
  return nil, bytes
end

---判断当前内容是否超限，不把 `filetype=bigfile` 当作测量结果
---@param buf integer? buffer 编号，0 表示当前 buffer
---@param opts? vv-utils.bigfile.Opts 覆盖 `size` 或 `line_length`；缺省沿用 setup 配置
---@return 'size' | 'line_length' | nil reason # 字节数或平均行长超过阈值；两者都命中时返回 `line_length`，未命中返回 nil
---@return integer | nil bytes # 已加载时为 buffer 字节数，未加载时为磁盘文件大小；无法测量时返回 nil
function M.limit_reason(buf, opts)
  if not buf or not api.nvim_buf_is_valid(buf) then return nil, nil end
  return check_limits(buf, opts)
end

---判断 buffer 是否已标为 bigfile，或当前内容是否超限
---@param buf integer? buffer 编号，0 表示当前 buffer
---@param opts? vv-utils.bigfile.Opts 覆盖 `size` 或 `line_length`；缺省沿用 setup 配置
---@return boolean is_big # 已标记或超限为 true；无效 buffer、无标记且未命中为 false
function M.is_big(buf, opts)
  if not buf or not api.nvim_buf_is_valid(buf) then return false end
  -- 已被探测标成 bigfile：直接认定，免得再算一遍
  return vim.bo[buf].filetype == 'bigfile' or check_limits(buf, opts) ~= nil
end

---@param user_opts? vv-utils.bigfile.Opts
function M.setup(user_opts)
  local opts = vim.tbl_deep_extend('force', vim.deepcopy(defaults), user_opts or {})
  resolved = opts

  vim.filetype.add({
    pattern = {
      -- 已是 bigfile 不再重判（避免 FileType=bigfile 回调里 vim.filetype.match 自循环）；
      -- 阈值判定下沉到 M.is_big，detector 与外部 caller 共用同一套逻辑
      ['.*'] = function(_, buf)
        if not buf or vim.bo[buf].filetype == 'bigfile' then return end
        return M.is_big(buf) and 'bigfile' or nil
      end,
    },
  })

  vim.api.nvim_create_autocmd('FileType', {
    group = vim.api.nvim_create_augroup('vv-utils.bigfile', { clear = true }),
    pattern = 'bigfile',
    callback = function(ev)
      local ft = vim.filetype.match({ buf = ev.buf }) or ''
      if opts.notify then
        local path = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(ev.buf), ':p:~:.')
        local msg = ('Big file detected `%s`.\nSome Neovim features have been **disabled**.'):format(path)

        -- 启动期打开的大文件：FileType 先于 VimEnter 触发，此时 noice.nvim 尚未接管
        -- vim.notify，消息会退化成 nvim_echo。挂 VimEnter once 让 notify 走浮窗路径
        local function do_notify()
          vim.notify(msg, vim.log.levels.WARN, { title = 'Big File' })
        end

        if vim.v.vim_did_enter == 1 then
          do_notify()
        else
          vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = do_notify })
        end
      end

      vim.api.nvim_buf_call(ev.buf, function()
        opts.setup({ buf = ev.buf, ft = ft, syntax = opts.syntax })
      end)
    end,
  })
end

return M
