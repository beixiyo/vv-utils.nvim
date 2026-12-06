-- vv-utils.help_panel — 通用 keymap 帮助浮窗
--
-- 反读指定 buffer 的 normal 模式 keymap（按 desc 前缀过滤），按类别分组
-- 以 icon + key → action 的方式渲染在圆角浮窗中，条目多且终端够宽时按分组自动分列，q / <Esc> 关闭
--
-- 使用方：
--   require('vv-utils.help_panel').open({
--     source_buf  = state.buf,
--     desc_prefix = 'vv-explorer: ',
--     actions     = { open = { cat = 'Navigate', icon = '' }, ... },
--     categories  = { 'Navigate', 'View', ... },
--     title       = 'vv-explorer keymaps',
--     title_icon  = '',
--     filetype    = 'vv-explorer-help',
--   })

local hl = require('vv-utils.hl')
local Keys = require('vv-utils.keys')
local UIWindow = require('vv-utils.ui_window')

local M = {}
local ns = vim.api.nvim_create_namespace('vv-utils.help_panel')

-- 超过舒适高度且终端够宽时自动分列
local SINGLE_COL_COMFORT_HEIGHT = 24
local MULTI_COL_COMFORT_HEIGHT = 32
local DEFAULT_MAX_COLUMNS = 3
local COL_SEPARATOR_PAD = '   '
local COL_SEPARATOR_GLYPH = '│'
local COL_SEPARATOR = COL_SEPARATOR_PAD .. COL_SEPARATOR_GLYPH

hl.register('vv-utils.help_panel.hl', {
  VVHelpTitle     = { link = 'Title' },
  VVHelpCategory  = { link = 'Type' },
  VVHelpKey       = { link = 'Constant' },
  VVHelpAction    = { link = 'Normal' },
  VVHelpIcon      = { link = 'Special' },
  VVHelpArrow     = { link = 'Comment' },
  VVHelpSeparator = { link = 'FloatBorder' },
  VVHelpFooter    = { link = 'Comment' },
})

---@class VVHelpActionMeta
---@field cat string      分类名（用于分组）
---@field icon? string    nerd-font 图标字符
---@field icon_hl? string 图标高亮组；缺省使用 VVHelpIcon

---@class VVHelpExtraRow
---@field cat string             分类（与 categories 对应；未声明的分类会自动追加到 ordered_cats 末尾）
---@field lhs string             键位字面量（如 '<S-Tab>'）
---@field action string          动作名（不走 actions meta，直接渲染）
---@field icon? string           图标字符（默认空）
---@field icon_hl? string        图标高亮组；缺省使用 VVHelpIcon

---@class VVHelpPanelOpts
---@field source_buf integer                              从哪个 buffer 读取 keymap
---@field desc_prefix string                              只抓 desc 匹配 '^<prefix>(.+)$' 的键位
---@field actions? table<string, VVHelpActionMeta>        action 名 → 分类/图标（未命中走 'Other'）
---@field categories? string[]                            分类渲染顺序，未提及的分类归入 'Other'
---@field title? string                                   浮窗顶部标题文本
---@field title_icon? string                              标题前的图标
---@field title_icon_hl? string                           标题图标高亮组；缺省使用 VVHelpTitle
---@field filetype? string                                浮窗 buffer 的 filetype
---@field extra_rows? VVHelpExtraRow[]                    额外注入的行（不来自 buf keymap，如浮窗 prompt 的快捷键）
---@field max_columns? integer                            最多分几列；设为 1 强制单列 @default 3

---@param opts VVHelpPanelOpts
---@return table<string, {lhs:string, action:string, icon:string, icon_hl?:string, display_lhs?:string}[]>
local function collect(opts)
  local by_cat = {}
  local maps = vim.api.nvim_buf_get_keymap(opts.source_buf, 'n')
  local pattern = '^' .. vim.pesc(opts.desc_prefix) .. '(.+)$'
  for _, m in ipairs(maps) do
    local desc = m.desc or ''
    local action = desc:match(pattern)
    if action then
      local meta = (opts.actions and opts.actions[action]) or { cat = 'Other', icon = '' }
      -- 兑现文档契约「未提及的分类归入 'Other'」：actions meta 可声明任意 cat，但渲染只遍历
      -- ordered_cats（categories + extra_rows cats + 'Other'）。某 cat 仅出现在 actions meta、
      -- 未列入 categories 时会被整段静默丢弃。这里在插入前把这类孤儿 cat 重映射到 'Other'
      local cat = meta.cat or 'Other'

      if opts.categories and cat ~= 'Other' then
        local known = false
        for _, c in ipairs(opts.categories) do
          if c == cat then known = true break end
        end
        if not known then cat = 'Other' end
      end

      by_cat[cat] = by_cat[cat] or {}
      table.insert(by_cat[cat], {
        lhs = m.lhs,
        action = action,
        icon = meta.icon or '',
        icon_hl = meta.icon_hl,
      })
    end
  end
  for _, rows in pairs(by_cat) do
    table.sort(rows, function(a, b)
      if a.action == b.action then return a.lhs < b.lhs end
      return a.action < b.action
    end)
  end
  return by_cat
end

---@param opts VVHelpPanelOpts
---@param by_cat table<string, {lhs:string, action:string, icon:string, icon_hl?:string}[]>
---@return string[]
local function build_categories(opts, by_cat)
  -- extra_rows：注入到 by_cat（其分类若未在 categories 里也会兜底到 Other 之前追加）
  local extra_cats, extra_cats_seen = {}, {}
  if opts.extra_rows then
    for _, r in ipairs(opts.extra_rows) do
      local cat = r.cat or 'Other'
      by_cat[cat] = by_cat[cat] or {}
      table.insert(by_cat[cat], {
        lhs = r.lhs,
        action = r.action,
        icon = r.icon or '',
        icon_hl = r.icon_hl,
      })
      if not extra_cats_seen[cat] then
        extra_cats_seen[cat] = true
        extra_cats[#extra_cats + 1] = cat
      end
    end
  end

  local ordered_cats = {}
  for _, c in ipairs(opts.categories or {}) do
    ordered_cats[#ordered_cats + 1] = c
    extra_cats_seen[c] = nil
  end
  -- 追加 extra_rows 中未在 categories 里声明的分类，保持首次出现顺序
  for _, cat in ipairs(extra_cats) do
    if extra_cats_seen[cat] then ordered_cats[#ordered_cats + 1] = cat end
  end
  -- 追加 Other（若未显式声明）
  local has_other = false
  for _, c in ipairs(ordered_cats) do if c == 'Other' then has_other = true break end end
  if not has_other then ordered_cats[#ordered_cats + 1] = 'Other' end

  local cats = {}
  for _, c in ipairs(ordered_cats) do
    if by_cat[c] and #by_cat[c] > 0 then cats[#cats + 1] = c end
  end
  return cats
end

---保持分类声明顺序，将完整分组划分为 k 列，最小化最高列高度
---@param cats string[]
---@param heights integer[]
---@param k integer
---@return string[][]
local function partition_categories(cats, heights, k)
  local n = #cats
  if k <= 1 or n <= 1 then return { cats } end

  local prefix = { [0] = 0 }
  for i = 1, n do prefix[i] = prefix[i - 1] + heights[i] end

  local function span_height(i, j)
    return (prefix[j] - prefix[i - 1]) + (j - i)
  end

  local dp, split = {}, {}
  dp[1] = {}
  for i = 1, n do dp[1][i] = span_height(1, i) end

  for c = 2, k do
    dp[c], split[c] = {}, {}
    for i = c, n do
      local best_h, best_diff, best_p = math.huge, math.huge, c - 1
      for p = c - 1, i - 1 do
        local prev_h = dp[c - 1][p]
        local last_h = span_height(p + 1, i)
        local cand_h = math.max(prev_h, last_h)
        local diff = math.abs(prev_h - last_h)
        if cand_h < best_h or (cand_h == best_h and diff < best_diff) then
          best_h, best_diff, best_p = cand_h, diff, p
        end
      end
      dp[c][i] = best_h
      split[c][i] = best_p
    end
  end

  local groups = {}
  local right = n
  for c = k, 1, -1 do
    local left = c == 1 and 1 or (split[c][right] + 1)
    local col_cats = {}
    for i = left, right do col_cats[#col_cats + 1] = cats[i] end
    groups[c] = col_cats
    right = left - 1
  end
  return groups
end

---独立渲染一列中的全部分组，每列自行对齐 key 宽度
---@param col_cats string[]
---@param by_cat table<string, {lhs:string, action:string, icon:string, icon_hl?:string, display_lhs:string}[]>
---@return { lines:string[], line_hls:table[][], widths:integer[], max_w:integer }
local function render_column(col_cats, by_cat)
  local key_w = 4
  for _, cat in ipairs(col_cats) do
    for _, r in ipairs(by_cat[cat]) do
      key_w = math.max(key_w, vim.fn.strdisplaywidth(r.display_lhs))
    end
  end

  local lines, line_hls, widths = {}, {}, {}
  local max_w = 0
  local function push(text, spans)
    local w = vim.fn.strdisplaywidth(text)
    lines[#lines + 1] = text
    line_hls[#line_hls + 1] = spans
    widths[#widths + 1] = w
    if w > max_w then max_w = w end
  end

  for ci, cat in ipairs(col_cats) do
    local header = '  ' .. cat
    push(header, { { col = 0, end_col = #header, hl = 'VVHelpCategory' } })

    for _, r in ipairs(by_cat[cat]) do
      local icon = r.icon or ''
      local icon_pad = math.max(0, 2 - vim.fn.strdisplaywidth(icon))
      local line = '   '
      local icon_start = #line
      line = line .. icon .. string.rep(' ', icon_pad) .. ' '
      local icon_end = icon_start + #icon

      local display_lhs = r.display_lhs
      local key_start = #line
      local key_pad = key_w - vim.fn.strdisplaywidth(display_lhs)
      line = line .. display_lhs .. string.rep(' ', key_pad)
      local key_end = key_start + #display_lhs

      local arrow_start = #line
      line = line .. '  → '
      local arrow_end = #line

      local display_action = r.action:gsub('_', ' ')
      local action_start = #line
      line = line .. display_action
      local action_end = #line

      local spans = {}
      if #icon > 0 then
        spans[#spans + 1] = { col = icon_start, end_col = icon_end, hl = r.icon_hl or 'VVHelpIcon' }
      end
      spans[#spans + 1] = { col = key_start, end_col = key_end, hl = 'VVHelpKey' }
      spans[#spans + 1] = { col = arrow_start, end_col = arrow_end, hl = 'VVHelpArrow' }
      spans[#spans + 1] = { col = action_start, end_col = action_end, hl = 'VVHelpAction' }
      push(line, spans)
    end

    if ci < #col_cats then push('', {}) end
  end

  return { lines = lines, line_hls = line_hls, widths = widths, max_w = max_w }
end

---把多列拼成完整 buffer 行、高亮与几何尺寸
---@param opts VVHelpPanelOpts
---@param by_cat table<string, {lhs:string, action:string, icon:string, icon_hl?:string, display_lhs:string}[]>
---@param col_groups string[][]
---@return { lines:string[], highlights:table[], width:integer, height:integer, columns:integer, first_action_line:integer }
local function assemble_layout(opts, by_cat, col_groups)
  local columns = {}
  local body_height = 0
  for i, col_cats in ipairs(col_groups) do
    columns[i] = render_column(col_cats, by_cat)
    body_height = math.max(body_height, #columns[i].lines)
  end

  local num_cols = #columns
  local sep_w = vim.fn.strdisplaywidth(COL_SEPARATOR)
  local body_w = 0
  for i, col in ipairs(columns) do
    body_w = body_w + col.max_w
    if i < num_cols then body_w = body_w + sep_w end
  end

  local title_icon = opts.title_icon or ''
  local title_text = opts.title or 'keymaps'
  local title_body = title_icon .. (title_icon ~= '' and '  ' or '') .. title_text
  local footer_raw = num_cols > 1 and 'Close q / Esc' or '  Close q / Esc'

  local max_w = math.max(body_w, vim.fn.strdisplaywidth(title_body), vim.fn.strdisplaywidth(footer_raw))
  -- 窗口比最长内容多留 4 列呼吸空间；标题按最终窗口内容宽度居中
  local width = max_w + 4

  local lines, hls = {}, {}
  local function add_hl(row, col, end_col, hl_name)
    hls[#hls + 1] = { row = row, col = col, end_col = end_col, hl = hl_name }
  end

  local title_pad = math.max(0, math.floor((width - vim.fn.strdisplaywidth(title_body)) / 2))
  local title_prefix = string.rep(' ', title_pad) .. title_icon .. (title_icon ~= '' and '  ' or '')
  lines[#lines + 1] = title_prefix .. title_text
  if title_icon ~= '' then
    add_hl(0, title_pad, title_pad + #title_icon, opts.title_icon_hl or 'VVHelpTitle')
  end
  add_hl(0, #title_prefix, #lines[1], 'VVHelpTitle')
  lines[#lines + 1] = ''

  for row_idx = 1, body_height do
    local lnum = #lines
    local parts = {}
    local byte_offset = 0

    for ci, col in ipairs(columns) do
      local text = col.lines[row_idx] or ''
      local text_w = col.widths[row_idx] or 0
      local spans = col.line_hls[row_idx]
      if spans then
        for _, s in ipairs(spans) do
          add_hl(lnum, byte_offset + s.col, byte_offset + s.end_col, s.hl)
        end
      end

      parts[#parts + 1] = text
      byte_offset = byte_offset + #text

      if ci < num_cols then
        local pad = string.rep(' ', math.max(0, col.max_w - text_w))
        parts[#parts + 1] = pad
        byte_offset = byte_offset + #pad

        local sep_start = byte_offset + #COL_SEPARATOR_PAD
        parts[#parts + 1] = COL_SEPARATOR
        byte_offset = byte_offset + #COL_SEPARATOR
        add_hl(lnum, sep_start, byte_offset, 'VVHelpSeparator')
      end
    end

    lines[#lines + 1] = table.concat(parts)
  end

  lines[#lines + 1] = ''
  if num_cols > 1 then
    local footer_pad = math.max(0, math.floor((width - vim.fn.strdisplaywidth(footer_raw)) / 2))
    local footer_line = string.rep(' ', footer_pad) .. footer_raw
    lines[#lines + 1] = footer_line
    add_hl(#lines - 1, footer_pad, #footer_line, 'VVHelpFooter')
  else
    lines[#lines + 1] = footer_raw
    add_hl(#lines - 1, 0, #footer_raw, 'VVHelpFooter')
  end

  return {
    lines = lines,
    highlights = hls,
    width = width,
    height = #lines,
    columns = num_cols,
    first_action_line = 4,
  }
end

---@param opts VVHelpPanelOpts
---@param by_cat table<string, {lhs:string, action:string, icon:string, icon_hl?:string, display_lhs?:string}[]>
---@param cats string[]
---@return { lines:string[], highlights:table[], width:integer, height:integer, columns:integer, first_action_line:integer }
local function render_content(opts, by_cat, cats)
  local block_heights = {}
  for i, cat in ipairs(cats) do
    local rows = by_cat[cat]
    for _, r in ipairs(rows) do r.display_lhs = Keys.display(r.lhs) end
    block_heights[i] = 1 + #rows
  end

  -- UIWindow 预留 margin=4，再加上圆角边框 2 列/行
  local avail_w = math.max(1, vim.o.columns - 6)
  local avail_h = math.max(1, vim.o.lines - 6)
  local max_cols = math.max(1, math.min(opts.max_columns or DEFAULT_MAX_COLUMNS, #cats))

  local best = assemble_layout(opts, by_cat, partition_categories(cats, block_heights, 1))
  if max_cols == 1 or best.height <= math.min(avail_h, SINGLE_COL_COMFORT_HEIGHT) then
    return best
  end

  for k = 2, max_cols do
    local cand = assemble_layout(opts, by_cat, partition_categories(cats, block_heights, k))
    if cand.width <= avail_w and cand.height < best.height then
      best = cand
      -- 2 列已经能在一屏内舒适展示时不再强行压扁成 3 列
      if best.height <= math.min(avail_h, MULTI_COL_COMFORT_HEIGHT) then break end
    end
  end

  return best
end

---@param buf integer
---@param content { lines:string[], highlights:table[] }
local function apply_content(buf, content)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, content.lines)
  for _, h in ipairs(content.highlights) do
    pcall(vim.api.nvim_buf_set_extmark, buf, ns, h.row, h.col, {
      end_col = h.end_col, hl_group = h.hl,
    })
  end
  vim.bo[buf].modifiable = false
end

---@param opts VVHelpPanelOpts
---@param content { lines:string[], highlights:table[] }
---@return integer
local function create_buffer(opts, content)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].filetype = opts.filetype or 'vv-help'
  apply_content(buf, content)
  return buf
end

---@param buf integer
---@param close fun()
local function setup_keymaps(buf, close)
  local opts = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set('n', 'q', close, opts)
  vim.keymap.set('n', '<Esc>', close, opts)
end

---@param opts VVHelpPanelOpts
function M.open(opts)
  assert(opts and opts.source_buf and opts.desc_prefix,
    'help-panel: source_buf & desc_prefix required')

  local by_cat = collect(opts)
  local cats = build_categories(opts, by_cat)
  if #cats == 0 then return end

  local current = render_content(opts, by_cat, cats)
  local buf = create_buffer(opts, current)
  local view = UIWindow.open_float(buf, {
    width = current.width,
    height = current.height,
    title = ' help ',
    backdrop = true,
    relayout = false,
    chrome = { cursorline = current.columns == 1 },
  })

  -- 终端宽高变化时重新分列并居中，窗口关闭后释放监听
  local group = vim.api.nvim_create_augroup('vv-utils.help_panel.resize.' .. view.win, { clear = true })
  vim.api.nvim_create_autocmd('VimResized', {
    group = group,
    callback = function()
      if not vim.api.nvim_win_is_valid(view.win) or not vim.api.nvim_buf_is_valid(buf) then return end
      local next_content = render_content(opts, by_cat, cats)
      if next_content.columns ~= current.columns
          or next_content.width ~= current.width
          or next_content.height ~= current.height then
        apply_content(buf, next_content)
        vim.wo[view.win][0].cursorline = next_content.columns == 1
        local row = vim.api.nvim_win_get_cursor(view.win)[1]
        pcall(vim.api.nvim_win_set_cursor, view.win, { math.min(row, #next_content.lines), 0 })
        current = next_content
      end
      view.update({ width = current.width, height = current.height })
    end,
  })
  vim.api.nvim_create_autocmd('WinClosed', {
    group = group,
    pattern = tostring(view.win),
    callback = function() pcall(vim.api.nvim_del_augroup_by_id, group) end,
  })

  pcall(vim.api.nvim_win_set_cursor, view.win, { current.first_action_line, 0 })
  setup_keymaps(buf, view.close)
end

return M
