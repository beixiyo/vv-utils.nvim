-- 场景独立运行，收集阶段只注册 mini.test 具名用例与生命周期 hook。
local H = dofile('tests/helpers.lua')
local T, child = H.new_set(function()
  source = (vim.env.VV_TEST_REPO .. '/tests/test_help_panel.lua')
  root = vim.fn.fnamemodify(source, ':p:h:h')
  vim.opt.runtimepath:prepend(root)
end)

T["帮助面板分类顺序、图标高亮、窗口约束与关闭"] = function()
  child.lua_func(function()
    local source_buf = vim.api.nvim_create_buf(false, true)
    require('vv-utils.help_panel').open({
      source_buf = source_buf,
      desc_prefix = 'fixture: ',
      title = 'Fixture',
      title_icon = 'T',
      title_icon_hl = 'DiagnosticInfo',
      extra_rows = {
        { cat = 'Second', lhs = 'b', action = 'second action', icon = '!', icon_hl = 'DiagnosticWarn' },
        { cat = 'First', lhs = 'a', action = 'first action' },
        { cat = 'Second', lhs = 'c', action = 'another second action' },
      },
    })

    local help_window = vim.api.nvim_get_current_win()
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    local positions = {}

    for index, line in ipairs(lines) do
      local category = line:match('^  (%S+)$')
      if category then positions[category] = index end
    end

    assert(positions.Second and positions.First and positions.Second < positions.First,
      '未声明的 extra_rows 分类应保持首次出现顺序')
    assert(vim.api.nvim_win_get_cursor(help_window)[1] == 4,
      '打开帮助面板后应聚焦首个动作行')

    local help_buf = vim.api.nvim_win_get_buf(help_window)
    local highlights = vim.api.nvim_buf_get_extmarks(
      help_buf,
      vim.api.nvim_get_namespaces()['vv-utils.help_panel'],
      0,
      -1,
      { details = true }
    )
    local found_title_icon, found_action_icon = false, false

    for _, mark in ipairs(highlights) do
      local details = mark[4]
      if mark[2] == 0 and details.hl_group == 'DiagnosticInfo' then found_title_icon = true end
      if details.hl_group == 'DiagnosticWarn' then found_action_icon = true end
    end

    assert(found_title_icon, 'title_icon_hl 应用于标题图标')
    assert(found_action_icon, 'extra_rows.icon_hl 应用于动作图标')

    local config = vim.api.nvim_win_get_config(help_window)
    local title_width = vim.fn.strdisplaywidth(vim.trim(lines[1]))
    local left_padding = vim.fn.strdisplaywidth(lines[1]:match('^(%s*)'))
    local right_padding = config.width - left_padding - title_width
    assert(math.abs(left_padding - right_padding) <= 1, '帮助面板标题应相对窗口内容宽度水平居中')
    assert(config.width <= math.max(1, vim.o.columns - 4)
        and config.height <= math.max(1, vim.o.lines - 4),
      '帮助浮窗尺寸应受编辑器边界约束')

    vim.api.nvim_feedkeys('q', 'xt', false)
    assert(not vim.api.nvim_win_is_valid(help_window), 'q 应关闭帮助面板')
  end)
end

T["条目较多时宽屏按完整分组自动分列，窄屏或 max_columns=1 回退单列"] = function()
  child.lua_func(function()
    local source_buf = vim.api.nvim_create_buf(false, true)
    local categories = { 'Navigate', 'View', 'Open', 'Modify', 'Clipboard', 'Filter' }
    local extra_rows = {}
    for ci, cat in ipairs(categories) do
      for ri = 1, 5 do
        extra_rows[#extra_rows + 1] = {
          cat = cat,
          lhs = ('<C-%s>'):format(string.char(96 + ((ci * 5 + ri) % 26) + 1)),
          action = ('%s action %d'):format(cat:lower(), ri),
          icon = '▸',
        }
      end
    end

    -- 宽屏：应自动分为 2 列，保持分类顺序且右列高亮偏移正确，关闭 cursorline
    vim.o.columns = 140
    vim.o.lines = 40
    require('vv-utils.help_panel').open({
      source_buf = source_buf,
      desc_prefix = 'wide: ',
      title = 'Wide Help',
      categories = categories,
      extra_rows = extra_rows,
    })

    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_win_get_buf(win)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local cfg = vim.api.nvim_win_get_config(win)
    assert(not vim.wo[win].cursorline, '多列布局应关闭 cursorline')
    assert(cfg.height <= vim.o.lines - 4, '多列布局应能在一屏内完整展示')

    local sep_count = 0
    local left_cats, right_cats = {}, {}
    for _, line in ipairs(lines) do
      local left, right = line:match('^(.-)│(.*)$')
      if left then
        sep_count = sep_count + 1
        local lc = left:match('^  (%u%a+)%s*$')
        local rc = right:match('^  (%u%a+)%s*$')
        if lc then left_cats[#left_cats + 1] = lc end
        if rc then right_cats[#right_cats + 1] = rc end
      end
    end
    assert(sep_count > 0, '宽屏多条目应启用多列分隔符')
    assert(#left_cats > 0 and #right_cats > 0, '左右两列都应分配到完整分组')
    local combined = vim.list_extend(vim.deepcopy(left_cats), right_cats)
    assert(vim.deep_equal(combined, categories), '多列分区应保持声明的分类顺序且不拆散分组')

    -- 校验右列高亮的字节偏移未因多字节字符（▸ / → / │）漂移
    local ns = vim.api.nvim_get_namespaces()['vv-utils.help_panel']
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
    local saw_right_action, saw_sep = false, false
    for _, m in ipairs(marks) do
      local row, col, details = m[2], m[3], m[4]
      local text = lines[row + 1]:sub(col + 1, details.end_col)
      if details.hl_group == 'VVHelpSeparator' then
        assert(text == '│', '分隔符高亮应只覆盖 │ 本身，实际为: ' .. vim.inspect(text))
        saw_sep = true
      elseif details.hl_group == 'VVHelpAction' and text:match('^' .. right_cats[1]:lower() .. ' action ') then
        saw_right_action = true
      end
    end
    assert(saw_sep and saw_right_action, '多列分隔符与右列动作高亮字节区间应精确对齐')

    -- 终端变窄触发 VimResized：应原地重排回单列并恢复 cursorline
    vim.o.columns = 55
    vim.api.nvim_exec_autocmds('VimResized', { modeline = false })
    assert(vim.wo[win].cursorline, 'VimResized 变窄后应切回单列并开启 cursorline')
    for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      assert(not line:find('│', 1, true), 'VimResized 变窄后应移除列分隔符')
    end

    -- 终端再拉宽触发 VimResized：应重新切回多列并关闭 cursorline
    vim.o.columns = 140
    vim.api.nvim_exec_autocmds('VimResized', { modeline = false })
    assert(not vim.wo[win].cursorline, 'VimResized 拉宽后应切回多列并关闭 cursorline')
    local has_sep_after_widen = false
    for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      if line:find('│', 1, true) then has_sep_after_widen = true break end
    end
    assert(has_sep_after_widen, 'VimResized 拉宽后应恢复多列分隔符')

    vim.api.nvim_feedkeys('q', 'xt', false)
    vim.api.nvim_exec_autocmds('VimResized', { modeline = false })

    -- max_columns = 1 强制单列
    require('vv-utils.help_panel').open({
      source_buf = source_buf,
      desc_prefix = 'wide: ',
      title = 'Single Help',
      categories = categories,
      extra_rows = extra_rows,
      max_columns = 1,
    })
    local single_win = vim.api.nvim_get_current_win()
    assert(vim.wo[single_win].cursorline, '单列布局应保留 cursorline')
    for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      assert(not line:find('│', 1, true), 'max_columns=1 不应出现列分隔符')
    end
    vim.api.nvim_feedkeys('q', 'xt', false)

    -- 窄屏自动回退单列
    vim.o.columns = 55
    vim.o.lines = 40
    require('vv-utils.help_panel').open({
      source_buf = source_buf,
      desc_prefix = 'wide: ',
      title = 'Narrow Help',
      categories = categories,
      extra_rows = extra_rows,
    })
    local narrow_win = vim.api.nvim_get_current_win()
    assert(vim.wo[narrow_win].cursorline, '窄屏回退单列后应保留 cursorline')
    for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      assert(not line:find('│', 1, true), '窄屏放不下两列时应回退单列')
    end
    vim.api.nvim_feedkeys('q', 'xt', false)
  end)
end

return T
