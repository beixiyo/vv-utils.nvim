-- 文件属性的人类可见文本格式化

local highlight = require('vv-utils.fs.file_info_highlight')

local M = {}

---@param size integer
---@return string
function M.format_size(size)
  if size < 1024 then return size .. ' B' end
  if size < 1024 * 1024 then return ('%.1f KiB'):format(size / 1024) end
  if size < 1024 * 1024 * 1024 then return ('%.1f MiB'):format(size / 1024 / 1024) end
  return ('%.1f GiB'):format(size / 1024 / 1024 / 1024)
end

---向属性行追加软链接目标与解析路径（相对链接或跳链与原目标不同时才显示 Resolved）
---@param lines string[]
---@param info { symlink?: boolean, link_target?: string, link_broken?: boolean, link_loop?: boolean, resolved_path?: string }
function M.append_symlink_lines(lines, info)
  if not info.symlink then return end
  local target = info.link_target or '(unreadable)'
  if info.link_loop then
    lines[#lines + 1] = ('Symlink: %s %s'):format(target, highlight.markers.loop)
    return
  end

  local normalized_target
  if info.link_target then
    normalized_target = vim.fs.normalize(info.link_target)
    if normalized_target ~= '/' then normalized_target = normalized_target:gsub('/+$', '') end
  end
  local has_resolved = info.resolved_path ~= nil and normalized_target ~= info.resolved_path

  if info.link_broken then
    if has_resolved then
      lines[#lines + 1] = 'Symlink: ' .. target
      lines[#lines + 1] = ('Resolved: %s %s'):format(info.resolved_path, highlight.markers.broken)
    else
      lines[#lines + 1] = ('Symlink: %s %s'):format(target, highlight.markers.broken)
    end
    return
  end

  lines[#lines + 1] = 'Symlink: ' .. target
  if has_resolved then
    lines[#lines + 1] = 'Resolved: ' .. info.resolved_path
  end
end

---@class VVFsFileInfoLinesOptions
---@field display_path? string
---@field title? string 标题，失效软链接默认 'Broken symlink' @default 'Binary file'

---@param info VVFsFileInfo
---@param opts? VVFsFileInfoLinesOptions
---@return string[]
function M.lines(info, opts)
  opts = opts or {}
  if info.link_broken then
    local lines = {
      opts.title or 'Broken symlink',
      '',
      'Path: ' .. (opts.display_path or info.path),
    }
    M.append_symlink_lines(lines, info)
    if info.modified then
      lines[#lines + 1] = 'Modified: ' .. os.date('%Y-%m-%d %H:%M:%S', info.modified)
    end
    return lines
  end

  local lines = {
    opts.title or 'Binary file',
    '',
    'Path: ' .. (opts.display_path or info.path),
  }
  M.append_symlink_lines(lines, info)
  lines[#lines + 1] = 'Type: ' .. info.kind

  if info.architecture then lines[#lines + 1] = 'Architecture: ' .. info.architecture end
  if info.size then
    lines[#lines + 1] = ('Size: %s (%d bytes)'):format(M.format_size(info.size), info.size)
  end
  lines[#lines + 1] = 'Executable: ' .. (info.executable and 'Yes' or 'No')
  if info.modified then
    lines[#lines + 1] = 'Modified: ' .. os.date('%Y-%m-%d %H:%M:%S', info.modified)
  end

  return lines
end

return M
