-- Table columns as wide as what is in them, for docx.lua and odt.lua. LibreOffice makes all columns of a table without widths
-- the same, and cuts off a formula that is wider.

local PAGE, MARGIN = 68, 3 -- in letters: a line of text, and what is empty beside the text of a cell
local LONGEST = 60 -- more than that does not make a column wider

-- The length of a cell's text, and of its longest word: that has to fit, and a formula is one.
local function lengths(cell)
  local text = pandoc.utils.stringify(pandoc.Div(cell.contents):walk {
    Math = function(math) return pandoc.Str((math.text:gsub('\\%a+', 'm'):gsub('[{}^_\\%s]', ''))) end,
  })
  local longest = 0
  for word in text:gmatch '%S+' do longest = math.max(longest, utf8.len(word) or #word) end
  return math.min(utf8.len(text) or #text, LONGEST) + MARGIN, math.min(longest, LONGEST) + MARGIN
end

return function(tbl)
  local wanted, needed = {}, {}
  for column, spec in ipairs(tbl.colspecs) do
    if spec[2] then return nil end
    wanted[column], needed[column] = MARGIN + 1, MARGIN + 1
  end
  local function measure(rows)
    local covered = {} -- by a cell of a row above, for so many rows
    for _, row in ipairs(rows) do
      local column, cells = 1, row.cells
      local next_cell = 1
      while column <= #wanted do
        local cell = cells[next_cell]
        if (covered[column] or 0) > 0 then
          covered[column] = covered[column] - 1
          column = column + 1
        elseif cell then
          if cell.col_span == 1 then
            local text, word = lengths(cell)
            wanted[column], needed[column] = math.max(wanted[column], text), math.max(needed[column], word)
          end
          for below = column, column + cell.col_span - 1 do covered[below] = cell.row_span - 1 end
          column, next_cell = column + cell.col_span, next_cell + 1
        else
          break
        end
      end
    end
  end
  measure(tbl.head.rows)
  for _, body in ipairs(tbl.bodies) do
    measure(body.head)
    measure(body.body)
  end
  local function sum(widths)
    local all = 0
    for _, width in ipairs(widths) do all = all + width end
    return all
  end
  -- Where not all texts fit into a line, each column has what its longest word needs, and the rest goes to the longer texts.
  local want, need = sum(wanted), sum(needed)
  local share = want <= PAGE and 1 or want > need and math.max(0, PAGE - need) / (want - need) or 0
  local widths = {}
  for column in ipairs(wanted) do widths[column] = needed[column] + (wanted[column] - needed[column]) * share end
  local all = sum(widths)
  tbl.colspecs = tbl.colspecs:map(function(spec, column) return {spec[1], widths[column] / all} end)
  return tbl
end
