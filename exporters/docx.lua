-- Word files whose formulas and tables LibreOffice shows right as well: pandoc --lua-filter=/usr/share/pandoc/docx.lua.
--
-- What pandoc 3.15 writes is right for Word. LibreOffice has trouble with three things in it:
--   {}^{RL}D   25\,^\circ   \int_a^b\, f   nothing, or only a space, in the place of a term: it shows an empty box
--   \lim_{..}                              in a line of text: an error, an upside-down question mark; before \frac: in the numerator
--   tables                                 columns.lua

local columns = dofile(pandoc.path.join {pandoc.path.directory(PANDOC_SCRIPT_FILE), 'columns.lua'})

local function space(width) return '\\text{' .. width .. '}' end

-- LaTeX's spaces, as a text of the same width. A text is a term.
local THIN, MEDIUM, THICK, QUAD = utf8.char(0x2009), utf8.char(0x205F), utf8.char(0x2004), utf8.char(0x2003)
local SPACES = {['\\,'] = space(THIN), ['\\:'] = space(MEDIUM), ['\\;'] = space(THICK), ['\\ '] = space ' ', ['\\!'] = ' '}
local HARDLY_ANY = '{' .. space(utf8.char(0x200A)) .. '}'

local function limits(tex)
  for _, name in ipairs {'lim', 'limsup', 'liminf'} do
    local sign = '(\\' .. name .. ')%f[%A]%s*'
    tex = tex:gsub(sign .. '\\limits%s*', '%1 ')
    for _, below in ipairs {'%b{}', '\\%a+', '[^%s{\\\128-\191][\128-\191]*'} do
      tex = tex:gsub(sign .. '_%s*(' .. below .. ')%s*([\'^]?)', function(lim, under, over)
        return lim .. '\\limits_{' .. under .. '}' .. (over == '' and HARDLY_ANY or over)
      end)
    end
    tex = tex:gsub(sign .. '(\\[dt]?frac)', '%1' .. HARDLY_ANY .. '%2')
  end
  return tex
end

local function readable(tex)
  return limits(tex:gsub('\\%A', SPACES) -- by twos, since the \\ of "\\," ends a line
    :gsub('\\qquad%f[%A]', space(QUAD .. QUAD)):gsub('\\quad%f[%A]', space(QUAD))
    :gsub('{%s*}%s*([_^])', HARDLY_ANY .. '%1'):gsub('^%s*([_^])', HARDLY_ANY .. '%1'):gsub("(')%s*(^)", '%1' .. HARDLY_ANY .. '%2'))
end

-- A formula that pandoc cannot read stands in the text, and there as its author wrote it.
local function is_read(math)
  local messages = pandoc.log.silence(pandoc.write, pandoc.Pandoc {pandoc.Plain {math}}, 'html', {html_math_method = 'mathml'})
  return #messages == 0
end

local function formula(math)
  local changed = pandoc.Math(math.mathtype, readable(math.text))
  if changed.text ~= math.text and is_read(changed) then return changed end
end

return {{Math = formula, Table = columns}}
