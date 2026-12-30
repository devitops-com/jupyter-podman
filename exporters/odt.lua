-- OpenDocument with formulas that LibreOffice can read: pandoc --to=/usr/share/pandoc/odt.lua, for --to=odt.
--
-- An .odt has each formula twice, as MathML and in StarMath, LibreOffice's own language, and LibreOffice reads the StarMath.
-- That of pandoc 3.15 has faults. This has pandoc write the file, and corrects in it:
--   [a, b)                   brackets that are no pair                was an error, shown as an upside-down question mark
--   i n   g t   C \int       letters beside each other or a sign      were read as one word: "in" is a sign, "gt" is ">"
--   \sum_{..}^{..}           limits of several terms, in a display    fell apart
--   \frac   s^2.             fractions in a line; a full stop         were made small twice; went into the exponent
-- It also puts display formulas into lines of their own, where pandoc lets them float, makes wide pictures fit the page, and
-- table columns as wide as what is in them, with lines around the cells.
--
-- It stops at a formula or picture that would be missing, since --fail-if-warnings does not see what is found here.
-- --variable=notebook is for what others wrote: it goes on, with the LaTeX in the place of such a formula, and takes only
-- pictures that are in the document itself. --sandbox does not hold for what a Lua writer has pandoc write.

local columns = dofile(pandoc.path.join {pandoc.path.directory(PANDOC_SCRIPT_FILE), 'columns.lua'})
local PAGE_WIDTH, PAGE_HEIGHT = 451, 698 -- in points, between the margins of a4.odt
local POINTS = {pt = 1, ['in'] = 72, cm = 72 / 2.54, mm = 72 / 25.4, px = 0.75}

local function set(words)
  local found = {}
  for word in words:gmatch '%S+' do found[word] = true end
  return found
end

-- The author's letters go through pandoc as those of Linear A, a script that nobody writes formulas in. So they are not taken
-- for the words of StarMath, which pandoc puts right beside them.
local LETTER = '\240\144\152[\128-\179]'
local function hidden(letter)
  local number = letter:byte()
  return utf8.char(0x10600 + (number > 96 and number - 71 or number - 65))
end
local function shown(letter)
  local number = letter:byte(4) - 128
  return string.char(number < 26 and number + 65 or number + 71)
end

-- LaTeX commands with an argument that is no formula, or whose letters pandoc has to know; and those that hold to the end of
-- the group.
local NO_FORMULA = set 'begin end operatorname mbox hbox hspace label tag ref color bm boldsymbol pmb'
local WITH_COLUMNS = set '{array} {darray} {tabular} {alignat} {alignat*} {alignedat} {subarray}'
local TO_THE_END = set 'rm bf it sf tt cal frak scr'
-- Of these, an index stands under the name.
local NAMES = {'max', 'min', 'sup', 'inf', 'det', 'gcd', 'Pr'}

-- Words of StarMath that pandoc does not part from the next one.
local GREEK = set [[alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi pi rho sigma tau upsilon phi chi psi
  omega varepsilon vartheta varpi varrho varsigma varphi]]
local OTHERS = set 'partial nabla infinity emptyset neg forall exists'
-- What StarMath reads as a sign or a command, also in capitals. Functions are not here: "sin" is best as what it says.
local SIGNS = {'sum', 'lim', 'liminf', 'limsup', '∏', '∐', '⋃', '⋂', '⨁', '⨂', '⋁', '⋀', '⨆', '⨄', '⨀'}
local WORDS = set [[abs acute aleph and approx bar binom black blue bold breve cdot check circ color cyan def div dot ddot
  downarrow emptyset equiv exists fact font forall from func ge geslant gg grave green gt hat hbar hex iiint iint im in infinity
  infty int inter ital italic lambdabar langle laplace lceil ldots le left leslant lfloor lint ll lt magenta matrix mline
  nabla neg neq newline ni nitalic none notin odot ominus oper oplus or ortho oslash otimes over overline owns parallel partial
  phantom prec prod prop rangle rceil re red rfloor right sans serif setc setn setq setr setz sim simeq size slash sqrt stack
  subset succ sum supset tilde times to toward transl transr union uoper uparrow vec white widehat wp yellow]]

-- Before pandoc writes ------------------------------------------------------------------------------------------------------

local written = {} -- the LaTeX as its author wrote it, by that which pandoc gets here
local read = {} -- of these, what pandoc could read
local problems = pandoc.List {}

local function marked(tex)
  local parts, at = {}, 1
  local function take(pattern)
    local part = tex:match('^' .. pattern, at)
    if not part then return false end
    parts[#parts + 1], at = part, at + #part
    return part
  end
  while at <= #tex do
    local command = tex:match('^\\(%a+)', at)
    if command then
      take '\\%a+%*?'
      if NO_FORMULA[command] or command:find '^math' or command:find '^text' then
        local argument = take '%s*%b{}' or take '%s*%a'
        if command == 'begin' and WITH_COLUMNS[argument] then
          take '%s*%[%a%]'
          take '%s*%b{}'
        end
      elseif TO_THE_END[command] then
        take '[^}]*'
      end
    elseif not (take '\\\\%s*%[[%d.]+%s*%a%a%]' or take '\\.' or take '[^%a\\]+') then
      parts[#parts + 1], at = tex:sub(at, at):gsub('%a', hidden), at + 1
    end
  end
  return table.concat(parts)
end

local function prepared(formula)
  local own = formula.text:match '^%s*(.*%S)' or ''
  local tex = own:sub(1, 9999):gsub('(\\%a+)%s*\\limits%f[%A]', '%1')
    :gsub('(\\[bB]igg?)l?%s*|(%s*[^_^%s].-)%1r?%s*|', function(_, inner)
      return not (inner:find '&' or inner:find '\\[\\{}]') and '\\left|' .. inner .. '\\right|' or nil
    end):gsub('\\[bB]igg?[lmr]?%s*|(%s*[_^]?)', function(script) return not script:find '[_^]' and '|' .. script or nil end)
    .. own:sub(10000)
  if formula.mathtype == 'DisplayMath' or tex:find '^\\displaystyle%f[%A]' then
    -- As an inline formula, since only there pandoc writes where a limit ends. \dfrac: a fraction of full size.
    tex = tex:gsub('^({?)%s*\\%a+style%f[%A]%s*', '%1'):gsub('\\frac%f[%A]', '\\dfrac')
    for _, name in ipairs(NAMES) do
      tex = tex:gsub('([_^])%s*\\' .. name .. '%f[%A]', '%1{\\' .. name .. '}'):gsub('(\\' .. name .. ')(%s*[_^])', '%1\\limits%2')
    end
    tex = '\\displaystyle ' .. tex:gsub('(\\operatorname%*%s*%b{})(%s*[_^])', '%1\\limits%2')
  end
  tex = marked(tex)
  written[tex] = own
  return pandoc.Math('InlineMath', tex)
end

-- The block with its display formulas in paragraphs of their own.
local function apart(block)
  local blocks, line = pandoc.Blocks {}, pandoc.Inlines {}
  local function blank(inline) return inline and (inline.t:find 'Space$' or inline.t:find 'Break$') end
  local function finish()
    while blank(line[#line]) do line:remove() end
    while blank(line[1]) do line:remove(1) end
    if #line > 0 then blocks:insert(pandoc[block.t](line)) end
    line = pandoc.Inlines {}
  end
  for _, inline in ipairs(block.content) do
    if inline.t == 'Math' and inline.mathtype == 'DisplayMath' then
      finish()
      blocks:insert(pandoc.Div(pandoc.Para {inline}, {['custom-style'] = 'Formula line'}))
    else
      line:insert(inline)
    end
  end
  if #blocks == 0 then return nil end
  finish()
  return blocks
end

local function within(image)
  if not image.src:find '^data:' then return pandoc.Emph(image.caption) end
end

-- After it ------------------------------------------------------------------------------------------------------------------

local function argument(code, at)
  for _, form in ipairs {'^%b{}', '^\1%d+\2', '^\5%a+\6', '^%%?%w+', '^' .. utf8.charpattern} do
    local first, last = code:find(form, at)
    if first then return '{' .. code:sub(first, last) .. '}', last + 1 end
  end
end

-- The limits of SIGN, which stand beside it, put under and over it.
local function with_limits(code, sign)
  local plain, at = sign:find '^%a', 1
  while true do
    local first, last = code:find((plain and '%f[%a]' or '') .. sign .. '%f[_^]', at)
    if not first then return code end
    local limits, rest = '', last + 1
    for _, script in ipairs {{'_', ' from '}, {'^', ' to '}} do
      local limit, after = argument(code, rest + 1)
      if limit and code:sub(rest, rest) == script[1] then limits, rest = limits .. script[2] .. limit, after end
    end
    code = code:sub(1, first - 1) .. (plain and '' or 'oper ') .. sign .. limits .. ' ' .. code:sub(rest)
    at = last + 1
  end
end

local function parted(percent, word)
  local small = word:lower()
  for name in pairs(percent == '' and OTHERS or GREEK) do
    local start, last = small:find((percent == '' and '^' or '^i?') .. name)
    if start and last < #word then return percent .. word:sub(1, last) .. ' ' .. word:sub(last + 1):gsub('^%a+', function(next) return parted('', next) end) end
  end
end

local function starmath(code, tex, display)
  local texts = {}
  code = code:gsub('func "(lim%a*)"', display and '%1' or 'func "%1"'):gsub('\\"', '\3'):gsub('"[^"]*"', function(text)
    texts[#texts + 1] = text
    return '\1' .. #texts .. '\2'
  end)
  if code:find '\\%a' or code:find 't \\' then -- pandoc has no StarMath for it, or for its left or right bracket: its LaTeX, as a text
    problems:insert('No formula for LibreOffice can be made of ' .. tex)
    return '"' .. tex:gsub('"', ''):gsub('%s+', ' ') .. '"'
  end
  -- All letters are StarMath's own now, and from here on the author's stand between \5 and \6.
  code = code:gsub('(%%?)(%a+)', parted):gsub('([_^]' .. LETTER .. ')(\240)', '%1 %2'):gsub(LETTER, function(letter) return '\5' .. shown(letter) .. '\6' end)
    :gsub('\6\5', ''):gsub('\6(%a)', '\6 %1'):gsub('(%a)\5', '%1 \5'):gsub('(%d)(%a)', '%1 %2')
  if display then
    for _, sign in ipairs(SIGNS) do code = with_limits(code, sign) end
  else
    code = code:gsub('size%*0%.7 ', '')
  end
  return (code:gsub('\\', '∖'):gsub('%f[%a](left )([()%[%]])', '%1\4%2'):gsub('%f[%a](right )([()%[%]])', '%1\4%2')
    :gsub('(\4?)([()%[%]])', function(paired, bracket) return paired == '' and ' \\' .. bracket .. ' ' or bracket end)
    :gsub('(%d)([.,])(%D)', '%1 %2%3'):gsub('(%d)([.,])$', '%1 %2')
    :gsub('|', '∣'):gsub('leftrightarrow', '↔'):gsub('mapsto', '↦'):gsub('(left %S+ )cdot( right)', '%1⋅%2')
    :gsub('\5(%a+)\6', function(name) return WORDS[name:lower()] and name:gsub('%a', '%0 ') or name end)
    :gsub('\1(%d+)\2', function(number) return texts[tonumber(number)] end):gsub('\3', '\\"'))
end

local function escaped(text) return (text:gsub('&', '&amp;'):gsub('<', '&lt;'):gsub('>', '&gt;')) end

local function unescaped(text)
  return (text:gsub('&lt;', '<'):gsub('&gt;', '>'):gsub('&quot;', '"'):gsub('&#(%d+);', utf8.char):gsub('&amp;', '&'))
end

local function formula(xml, display)
  xml = xml:gsub('(<annotation encoding="StarMath 5.0">)(.-)(</annotation>)', function(start, both, stop)
    local code, tex = unescaped(both):match '^(.-)\n%%%% TeX: ?(.*)$'
    if not code then return end
    tex = tex:gsub('\n%%%% ', '\n')
    read[tex] = true
    tex = written[tex] or tex
    return start .. escaped(starmath(code, tex, display) .. '\n%% TeX: ' .. tex:gsub('\n', '\n%%%% ')) .. stop
  end)
  return (xml:gsub(LETTER, shown):gsub('display="inline"', display and 'display="block"' or '%0'))
end

-- A formula that pandoc cannot read at all is in the text, as LaTeX.
local function as_written(text)
  local function in_text(tex)
    return (escaped('$' .. tex .. '$'):gsub('"', '&quot;'):gsub('  +', function(spaces)
      return (' <text:s text:c="%d" />'):format(#spaces - 1)
    end))
  end
  for tex, own in pairs(written) do
    if not read[tex] then text = text:gsub(in_text(tex):gsub('%p', '%%%0'), (in_text(own):gsub('%%', '%%%%'))) end
  end
  return text
end

-- pandoc's tables have no lines.
local function ruled(text)
  return (text:gsub('(style:name="Table%a*RowCell".-)fo:border="none"', '%1fo:border="0.5pt solid #000000" fo:padding="0.05in"')
    :gsub('<style:table%-properties ', '%0table:border-model="collapsing" '))
end

local function fitting(width, unit, height, unit_of_height)
  if not (POINTS[unit] and POINTS[unit_of_height]) then return end
  local wide, high = width * POINTS[unit], height * POINTS[unit_of_height]
  local scale = math.min(1, PAGE_WIDTH / wide, PAGE_HEIGHT / high)
  if scale < 1 then return ('svg:width="%.1fpt" svg:height="%.1fpt"'):format(wide * scale, high * scale) end
end

function ByteStringWriter(doc, options)
  local notebook = options.variables.notebook
  if notebook then doc = doc:walk {Image = within} end
  doc.blocks = doc.blocks:walk({Table = columns}):walk({Para = apart, Plain = apart}):walk({Math = prepared})
  local messages, odt = pandoc.log.silence(pandoc.write, doc, 'odt', options)
  for _, message in ipairs(messages) do
    message = pandoc.json.decode(pandoc.json.encode(message), false)
    local tex = message.type == 'CouldNotConvertTeXMath' and message.contents
    if message.verbosity == 'WARNING' then problems:insert(tex and 'pandoc cannot read the formula ' .. (written[tex] or tex) or message.pretty) end
  end
  local archive = pandoc.zip.Archive(odt)
  local display = {}
  for _, entry in ipairs(archive.entries) do
    local folder = entry.path:match '^(Formula%-%d+)/content.xml$'
    if folder then display[folder] = entry:contents():find('\\displaystyle', 1, true) ~= nil end
  end
  local function change(which)
    archive.entries = pandoc.List(archive.entries):map(function(entry)
      local text = which(entry, entry.path:match '^(Formula%-%d+)/(.*)$')
      return text and pandoc.zip.Entry(entry.path, text, entry.modtime) or entry
    end)
  end
  change(function(entry, folder, file)
    if file == 'content.xml' then return formula(entry:contents(), display[folder]) end
    if file == 'settings.xml' and display[folder] then return (entry:contents():gsub('("IsTextMode"[^>]*>)true', '%1false')) end
  end)
  change(function(entry)
    if entry.path ~= 'content.xml' then return end
    return (ruled(as_written(entry:contents())):gsub('svg:width="([%d.]+)(%a+)" svg:height="([%d.]+)(%a+)"', fitting))
  end)
  if #problems > 0 then
    if not notebook then error(table.concat(problems, '\n'), 0) end
    io.stderr:write(table.concat(problems, '\n'), '\n')
  end
  return archive:bytestring()
end
