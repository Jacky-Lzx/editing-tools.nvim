local M = {}
local api = vim.api
local native = api.nvim_create_namespace("nvim.multicursor")

function M.is_active()
  return #api.nvim_buf_get_extmarks(0, native, 0, -1, { limit = 1 }) > 0
end

function M.clear()
  api.nvim_buf_clear_namespace(0, native, 0, -1)
end

local function byte_at_cell(line, target, append)
  local col, cell = 0, 0
  while col < #line do
    local finish = vim.fn.byteidx(line, vim.fn.charidx(line, col) + 1)
    if finish < 0 then
      finish = #line
    end
    local char = line:sub(col + 1, finish)
    local width = vim.fn.strdisplaywidth(char, cell)
    if target <= cell then
      return line, col
    end
    if target < cell + width then
      if char == "\t" then
        return line:sub(1, col) .. string.rep(" ", width) .. line:sub(finish + 1),
          col + target - cell
      end
      return line, append and finish or col
    end
    col, cell = finish, cell + width
  end
  local padding = math.max(0, target - cell)
  return line .. string.rep(" ", padding), #line + padding
end

local function start_native(first, row, columns, prepared)
  local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
  local col = columns[row - first + 1]
  api.nvim_win_set_cursor(win, { row + 1, col })
  if api.nvim_win_get_cursor(win)[2] ~= col then
    -- Normal mode clamps a primary cursor just past EOL unless 'onemore' is set.
    -- Secondary cursors can already be placed at EOL through the extmark API.
    local virtualedit = api.nvim_get_option_value("virtualedit", { win = win, scope = "local" })
    vim.wo[win].virtualedit = "onemore"
    api.nvim_win_set_cursor(win, { row + 1, col })
    api.nvim_create_autocmd("InsertEnter", {
      buffer = buf,
      once = true,
      callback = function()
        vim.schedule(function()
          if api.nvim_win_is_valid(win) and vim.wo[win].virtualedit == "onemore" then
            vim.wo[win].virtualedit = virtualedit
          end
        end)
      end,
    })
  end
  api.nvim_buf_clear_namespace(buf, native, 0, -1)
  for i, byte in ipairs(columns) do
    api.nvim_buf_set_extmark(buf, native, first + i - 1, byte, {})
  end
  if prepared then
    local tick = api.nvim_buf_get_changedtick(buf)
    api.nvim_create_autocmd("ModeChanged", {
      buffer = buf,
      callback = function()
        local modes = vim.v.event
        if modes.old_mode:sub(1, 1) == "i" and modes.new_mode:sub(1, 1) ~= "i" then
          -- Keep Tab expansion and short-line padding in the insertion's undo block.
          if api.nvim_buf_get_changedtick(buf) == tick then
            vim.cmd("silent undo")
          end
          return true
        end
      end,
    })
    vim.cmd("undojoin")
  end
  api.nvim_feedkeys("1q=i", "in", false)
end

function M.start(action)
  assert(action == "insert" or action == "append", "expected insert or append")
  local mode = vim.fn.mode()
  assert(mode:match("^[vV\22]"), "multi-insert requires a Visual selection")
  assert(vim.bo.modifiable and vim.bo.buftype == "", "expected a modifiable file buffer")
  local selection = assert(require("editing_tools.range").visual())
  local first, last = selection.start[1], selection.finish[1]
  assert(last - first < 1000, "multi-insert supports at most 1000 lines")
  local selected_row = api.nvim_win_get_cursor(0)[1] - 1
  selected_row = math.max(first, math.min(last, selected_row))
  local original = api.nvim_buf_get_lines(0, first, last + 1, true)
  local lines, columns = vim.deepcopy(original), {}
  local total = 0
  local goal
  if mode == "\22" and not (action == "append" and vim.fn.getcurpos()[5] >= 2147483647) then
    local a, b = vim.fn.virtcol("v", true), vim.fn.virtcol(".", true)
    local left = math.min(a[1], b[1]) - 1
    local width = 0
    for _, value in ipairs(selection.text or {}) do
      width = math.max(width, vim.fn.strdisplaywidth(value, left))
    end
    goal = action == "insert" and left or left + width
    assert(goal <= 1024 * 1024, "block column exceeds 1 MiB")
  end
  for i, line in ipairs(lines) do
    if goal then
      lines[i], columns[i] = byte_at_cell(line, goal, action == "append")
    else
      columns[i] = action == "append" and #line or (line:find("%S") or 1) - 1
    end
    total = total + #lines[i]
    assert(total <= 1024 * 1024, "multi-insert selection exceeds 1 MiB")
  end
  vim.cmd.normal({ "\27", bang = true })
  local prepared = not vim.deep_equal(lines, original)
  if prepared then
    api.nvim_buf_set_lines(0, first, last + 1, true, lines)
  end
  return start_native(first, selected_row, columns, prepared)
end

return M
