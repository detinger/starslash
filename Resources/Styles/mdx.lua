--[[
mdx.lua – Pandoc Lua filter za PDF i DOCX, zajednički svim stilovima u styles/.

Radi pri izvozu u LaTeX/PDF i DOCX; za HTML i druge formate ne mijenja ništa.
Upotreba:
  pandoc bilješka.md --pdf-engine=xelatex --lua-filter=mdx.lua -o izlaz.pdf
  pandoc bilješka.md --reference-doc=styles/corporate/reference.docx --lua-filter=mdx.lua -o izlaz.docx

DOCX (izgled daje reference.docx stila, a filter):
- ::: {.callout} dobiva stil odlomka „Callout“, a naslov u njemu „Callout Heading“.
- Klasa .page-break na naslovu ili divu započinje novu stranicu.
- Zadnji stupac tablice je desno poravnat ako su u njemu brojevi, a Markdown ne
  kaže drugačije. Širine zadane u Markdownu (duge tablice) dobivaju, kao u PDF-u,
  barem širinu najdulje riječi u stupcu.

PDF:

- U zaglavlje dodaje LaTeX stil: datoteku iz metapodatka mdx-tex (postavlja
  ga mdx), a bez njega styles/corporate/style.tex. Dodaje i babel opciju
  provide=* za hrvatski u BasicTeX-u.

- Tablice piše kao longtable pune širine: obojeno zaglavlje (mdxHeadBg),
  naizmjenično obojeni retci (mdxStripe) i tanke crte. Boje daje stil.
  Tablice unutar istaknutog bloka ili citata pišu se kao tabular, jer se
  longtable ne može smjestiti u okvir.
- ::: {.callout} i > citat postaju okruženje mdxcallout.
- Blokovi koda postaju okruženje mdxcode.
- Klasa .page-break na naslovu ili divu započinje novu stranicu.
- Vodoravna crta (---) postaje tanka crta pune širine.
]]

-- rsvg-convert pretvara SVG slike. Obsidian pokrenut iz Docka nema Homebrew
-- u PATH-u, pa se traži i na uobičajenim mjestima.
local rsvg_bins = { 'rsvg-convert', '/opt/homebrew/bin/rsvg-convert', '/usr/local/bin/rsvg-convert' }

-- Pokreće rsvg-convert s argumentima; vraća rezultat ili nil.
local function rsvg(args, input)
  for _, bin in ipairs(rsvg_bins) do
    local ok, out = pcall(pandoc.pipe, bin, args, input)
    if ok and out and #out > 0 then return out end
  end
  return nil
end

local function fetch_svg(img)
  if not img.src:lower():match('%.svg$') then return nil end
  local ok, _, svg = pcall(pandoc.mediabag.fetch, img.src)
  if ok and svg then return svg end
  return nil
end

-- Je li tekst ćelije broj (iznos, postotak, mjera): ima znamenku, a nema riječi.
-- Prazna ćelija ili crtica ne odlučuje (nil).
local function is_number_cell(text)
  text = text:gsub('^%s+', ''):gsub('%s+$', '')
  if text == '' or text == '-' or text == '–' or text == '—' then return nil end
  return text:find('%d') ~= nil and not text:find('%a%a%a%a') and (utf8.len(text) or 99) <= 24
end

-- Jesu li u zadnjem stupcu (u tijelu tablice) samo brojevi.
local function last_column_numeric(tbl)
  local n, found = #tbl.colspecs, false
  for _, body in ipairs(tbl.bodies) do
    for _, row in ipairs(body.body) do
      local col = 1
      for _, cell in ipairs(row.cells) do
        if col + cell.col_span - 1 >= n then
          local number = is_number_cell(pandoc.utils.stringify(cell.contents))
          if number == false then return false end
          if number then found = true end
        end
        col = col + cell.col_span
      end
    end
  end
  return found
end

-- Kao u style.css: zadnji stupac tablice desno poravnat, ali samo ako su u njemu
-- brojevi; stupac s tekstom ostaje lijevo. Poravnanje zadano u Markdownu vrijedi uvijek.
-- Vraća poravnanje zadnjeg stupca: AlignRight, ili AlignDefault za tekst.
local function last_column_align(tbl)
  local n = #tbl.colspecs
  if n < 2 or tbl.colspecs[n][1] ~= 'AlignDefault' then return nil end
  return last_column_numeric(tbl) and 'AlignRight' or 'AlignDefault'
end

-- Širine stupaca kao udjeli širine retka (zbroj 1, tablica pune širine) i
-- razmak između stupaca. Procjena je u milimetrima: prosječan znak ~1,9 mm,
-- podebljani ~2,1 mm. Svaki stupac dobiva barem širinu najdulje riječi.
-- Ako Markdown zadaje širine (duge tablice), one određuju omjere.
local TEXT_MM, CHAR_MM, BOLD = 174, 1.9, 1.1

local function column_widths(tbl)
  local n = #tbl.colspecs
  local given_w, given = {}, true
  for i, cs in ipairs(tbl.colspecs) do
    local w = cs[2]
    if type(w) ~= 'number' or w <= 0 then given = false end
    given_w[i] = w
  end

  local len, word = {}, {}
  for i = 1, n do len[i], word[i] = 2, 2 end
  local function scan(rows, factor)
    for _, row in ipairs(rows) do
      local col = 1
      for _, cell in ipairs(row.cells) do
        if cell.col_span == 1 and col <= n then
          local text = pandoc.utils.stringify(cell.contents)
          len[col] = math.max(len[col], math.min((utf8.len(text) or 0) * factor, 40))
          for w in text:gmatch('[^ \t\r\n]+') do
            word[col] = math.max(word[col], math.min((utf8.len(w) or 0) * factor, 25))
          end
        end
        col = col + cell.col_span
      end
    end
  end
  scan(tbl.head.rows, BOLD)
  for _, body in ipairs(tbl.bodies) do
    scan(body.head, BOLD)
    scan(body.body, 1)
  end
  scan(tbl.foot.rows, 1)

  -- Razmak između stupaca (tabcolsep): 3 mm, a 1,5 mm ako je tablica pretijesna.
  local sep = 3
  local min_total = 0
  for i = 1, n do min_total = min_total + word[i] * CHAR_MM + 2 * sep end
  if min_total > TEXT_MM then sep = 1.5 end

  local widths, total = {}, 0
  for i = 1, n do
    local min_mm = word[i] * CHAR_MM + 2 * sep
    local base_mm = given and given_w[i] * TEXT_MM or len[i] * CHAR_MM + 2 * sep
    widths[i] = math.max(min_mm, base_mm)
    total = total + widths[i]
  end
  for i = 1, n do widths[i] = widths[i] / total end
  return widths, sep
end


-- === Mermaid ===================================================================
-- Blokovi ```mermaid postaju dijagrami:
--   HTML: <pre class="mermaid">, koji iscrtava mermaid.js (mdx ga ugrađuje u datoteku);
--   PDF:  vektorski PDF iz mermaid-cli (mmdc);
--   DOCX: PNG iz mermaid-cli.
-- Boje daje mermaid.json stila (mapa iz metapodatka mdx-style-dir, inače mdx-style,
-- inače styles/corporate). Bez mmdc-a blok u PDF-u i DOCX-u ostaje kod, uz upozorenje.

local MERMAID_JS = 'https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.min.js'
local CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
local filter_dir = pandoc.path.directory(PANDOC_SCRIPT_FILE)

local function read_file(path, mode)
  local f = io.open(path, mode or 'r')
  if not f then return nil end
  local data = f:read('a')
  f:close()
  return data
end

local function write_file(path, data)
  local f = assert(io.open(path, 'wb'))
  f:write(data)
  f:close()
end

-- Mapa stila za ovaj dokument.
local function style_dir(meta)
  if meta['mdx-style-dir'] then return pandoc.utils.stringify(meta['mdx-style-dir']) end
  local name = meta['mdx-style'] and pandoc.utils.stringify(meta['mdx-style']) or 'corporate'
  return pandoc.path.join({ filter_dir, 'styles', name })
end

-- Naredba za mermaid-cli. Obsidian pokrenut iz Docka nema Homebrew u PATH-u, pa
-- se mmdc traži i na Homebrewovim mjestima. Homebrewov mmdc ima punu putanju do
-- Nodea i radi izravno; npm-ov (#!/usr/bin/env node) se pokreće Nodeom.
local mmdc_cmd
local mmdc_warned = false
local function find_mmdc()
  if mmdc_cmd ~= nil then return mmdc_cmd or nil end
  local candidates = {
    { 'mmdc' },
    { '/opt/homebrew/opt/mermaid-cli/bin/mmdc' },
    { '/usr/local/opt/mermaid-cli/bin/mmdc' },
    { '/opt/homebrew/bin/node', '/opt/homebrew/bin/mmdc' },
    { '/usr/local/bin/node', '/usr/local/bin/mmdc' },
  }
  for _, c in ipairs(candidates) do
    local script = io.open(c[#c], 'r')
    if script then script:close() end
    if #c > 1 or c[1]:sub(1, 1) == '/' then
      if not script then goto continue end
    end
    local args = { table.unpack(c, 2) }
    args[#args + 1] = '--version'
    if pcall(pandoc.pipe, c[1], args, '') then
      mmdc_cmd = c
      return c
    end
    ::continue::
  end
  mmdc_cmd = false
  return nil
end

-- Iscrtava dijagram u PDF ili PNG; vraća sadržaj datoteke ili nil.
local function render_mermaid(code, fmt, config)
  local cmd = find_mmdc()
  if not cmd then
    if not mmdc_warned then
      io.stderr:write('mdx.lua: za Mermaid dijagrame u PDF-u i DOCX-u treba mermaid-cli '
        .. '(brew install mermaid-cli); dijagram ostaje prikazan kao kod.\n')
      mmdc_warned = true
    end
    return nil
  end
  return pandoc.system.with_temporary_directory('mdx-mermaid', function(dir)
    local input = pandoc.path.join({ dir, 'diagram.mmd' })
    local output = pandoc.path.join({ dir, 'diagram.' .. fmt })
    write_file(input, code)
    local args = { table.unpack(cmd, 2) }
    for _, a in ipairs({ '-i', input, '-o', output, '-b', 'transparent', '-q' }) do
      args[#args + 1] = a
    end
    -- PDF mermaid-cli (od verzije 12) sam prilagođava veličini dijagrama.
    if fmt == 'png' then
      args[#args + 1] = '-s'; args[#args + 1] = '2'
    end
    if config then
      args[#args + 1] = '-c'; args[#args + 1] = config
    end
    -- Već instalirani Chrome, da mermaid-cli ne treba vlastiti preglednik.
    if io.open(CHROME, 'r') then
      local puppeteer = pandoc.path.join({ dir, 'puppeteer.json' })
      write_file(puppeteer, '{"executablePath": "' .. CHROME .. '", "headless": "new"}')
      args[#args + 1] = '-p'; args[#args + 1] = puppeteer
    end
    local ok, err = pcall(pandoc.pipe, cmd[1], args, '')
    if not ok then
      io.stderr:write('mdx.lua: Mermaid dijagram nije iscrtan: ' .. tostring(err) .. '\n')
      return nil
    end
    return read_file(output, 'rb')
  end)
end

local function html_escape(s)
  return (s:gsub('&', '&amp;'):gsub('<', '&lt;'):gsub('>', '&gt;'))
end

local function add_header(meta, block)
  local includes = meta['header-includes']
  if includes == nil then
    includes = pandoc.List({})
  elseif pandoc.utils.type(includes) ~= 'List' then
    includes = pandoc.List({ includes })
  end
  includes:insert(pandoc.Blocks({ block }))
  meta['header-includes'] = includes
end

local mermaid_filter = {
  Pandoc = function(doc)
    local dir = style_dir(doc.meta)
    local config = pandoc.path.join({ dir, 'mermaid.json' })
    local config_json = read_file(config)
    if not config_json then config = nil end
    local found = false

    doc.blocks = doc.blocks:walk({
      CodeBlock = function(cb)
        if not cb.classes:includes('mermaid') then return nil end
        found = true
        if FORMAT:match('html') then
          return pandoc.RawBlock('html', '<pre class="mermaid">' .. html_escape(cb.text) .. '</pre>')
        end
        local fmt = FORMAT == 'docx' and 'png' or 'pdf'
        local data = render_mermaid(cb.text, fmt, config)
        if not data then return nil end
        local name = 'mermaid-' .. pandoc.utils.sha1(cb.text .. (config_json or '')) .. '.' .. fmt
        pandoc.mediabag.insert(name, fmt == 'png' and 'image/png' or 'application/pdf', data)
        local img = pandoc.Image({}, name)
        if fmt == 'png' then
          -- PNG je u dvostrukoj rezoluciji; najviše širina teksta.
          local w = string.unpack('>I4', data, 17)
          img.attributes.width = (w / 2 > 640) and '100%' or string.format('%dpx', math.floor(w / 2))
        end
        return pandoc.Para({ img })
      end,
    })

    if found and FORMAT:match('html') then
      add_header(doc.meta, pandoc.RawBlock('html',
        '<style>pre.mermaid { background: none; border: 0; padding: 0; text-align: center; }</style>\n'
        .. '<script src="' .. MERMAID_JS .. '"></script>\n'
        .. '<script>mermaid.initialize(Object.assign({startOnLoad: true}, '
        .. (config_json or '{}') .. '));</script>'))
    end
    return doc
  end,
}

if FORMAT == 'docx' then
  local page_break = pandoc.RawBlock('openxml', '<w:p><w:r><w:br w:type="page"/></w:r></w:p>')

  local callout_headings = {
    Header = function(h)
      return pandoc.Div({ pandoc.Para(h.content) }, { ['custom-style'] = 'Callout Heading' })
    end,
  }

  -- Pandoc uz SVG u DOCX dodaje i PNG zamjenu za starije programe, ali samo
  -- ako rsvg-convert nađe u PATH-u. Inače filter SVG sam pretvara u PNG.
  local pandoc_has_rsvg = pcall(pandoc.pipe, 'rsvg-convert', { '--version' }, '')

  local function png_size(png)
    local function be32(i)
      local a, b, c, d = png:byte(i, i + 3)
      return ((a * 256 + b) * 256 + c) * 256 + d
    end
    return be32(17), be32(21)
  end

  local function svg_to_png(img)
    if pandoc_has_rsvg then return nil end
    local svg = fetch_svg(img)
    if not svg then return nil end
    local png = rsvg({ '-f', 'png', '-z', '2' }, svg)
    if not png then return nil end
    local w = png_size(png)
    local name = pandoc.utils.sha1(svg) .. '.png'
    pandoc.mediabag.insert(name, 'image/png', png)
    img.src = name
    -- PNG je u dvostrukoj rezoluciji; prikazuje se u izvornoj veličini.
    if not img.attributes.width and not img.attributes.height then
      img.attributes.width = string.format('%dpx', math.floor(w / 2))
    end
    return img
  end

  return {
    mermaid_filter,
    {
      Image = svg_to_png,

      Div = function(div)
        local out = pandoc.Blocks({})
        if div.classes:includes('page-break') then out:insert(page_break) end
        if div.classes:includes('callout') then
          div.content = div.content:walk(callout_headings)
          div.attributes['custom-style'] = 'Callout'
        end
        if #out > 0 or div.classes:includes('callout') then
          out:insert(div)
          return out
        end
      end,

      Header = function(h)
        if h.classes:includes('page-break') then return { page_break, h } end
      end,

      Table = function(tbl)
        local n = #tbl.colspecs
        if last_column_align(tbl) == 'AlignRight' then
          tbl.colspecs[n] = { 'AlignRight', tbl.colspecs[n][2] }
        end
        -- Širine iz Markdowna (crtice ispod zaglavlja duge tablice) kao u PDF-u:
        -- omjeri ostaju, a svaki stupac je barem širok kao njegova najdulja riječ.
        -- Bez zadanih širina Word sam prilagođava stupce sadržaju.
        local given = n > 0
        for _, cs in ipairs(tbl.colspecs) do
          if type(cs[2]) ~= 'number' or cs[2] <= 0 then given = false end
        end
        if given then
          local widths = column_widths(tbl)
          for i, cs in ipairs(tbl.colspecs) do tbl.colspecs[i] = { cs[1], widths[i] } end
        end
        return tbl
      end,
    },
  }
end

if FORMAT:match('html') then
  return {
    mermaid_filter,
    {
      -- style.css desno poravnava svaki zadnji stupac; stupac s tekstom dobiva lijevo.
      Table = function(tbl)
        local n = #tbl.colspecs
        if last_column_align(tbl) == 'AlignDefault' then
          tbl.colspecs[n] = { 'AlignLeft', tbl.colspecs[n][2] }
        end
        return tbl
      end,
    },
  }
end

if not FORMAT:match('latex') then
  return {}
end

local script_dir = pandoc.path.directory(PANDOC_SCRIPT_FILE)

-- Znakovi kojih nema u fontu teksta (strelice, kvačice, zvjezdice, ⚠, ☐, a u
-- Latin Modernu i ≤ ≥ ≠ ≈). xelatex ih inače izostavlja uz upozorenje „Missing
-- character“. Na početku dokumenta za svaki znak od U+2000 do U+2BFF provjerava
-- ima li ga font teksta; one kojih nema piše fontom Menlo (uspravno). Znakovi koje
-- font stila ima ostaju u njemu.
local SYMBOL_FALLBACK = [==[
\makeatletter
\ifdefined\XeTeXinterchartoks
  \ifdefined\newfontfamily
    \IfFontExistsTF{Menlo}{%
      \newfontfamily\mdxSymbolFont{Menlo}[Scale=MatchUppercase]%
      \newXeTeXintercharclass\mdxSymbolClass
      \let\mdx@symoff\relax
      % U kodu se znak samo uspravlja (Menlo Italic nema npr. ✓), osim ako font
      % za kod uopće nema simbole (npr. Latin Mono); tada se i u kodu uzima Menlo.
      \let\mdx@ttsymbols\@firstoftwo
      \def\mdx@symon{\edef\mdx@symfamily{\f@family}\edef\mdx@symshape{\f@shape}%
        \ifx\f@family\ttdefault\mdx@ttsymbols{\upshape}{\mdxSymbolFont\upshape}%
        \else\mdxSymbolFont\upshape\fi
        \def\mdx@symoff{\fontfamily{\mdx@symfamily}\fontshape{\mdx@symshape}\selectfont
          \let\mdx@symoff\relax}}%
      \XeTeXinterchartoks 0 \mdxSymbolClass = {\mdx@symon}%
      \XeTeXinterchartoks 4095 \mdxSymbolClass = {\mdx@symon}%
      \XeTeXinterchartoks \mdxSymbolClass 0 = {\mdx@symoff}%
      \XeTeXinterchartoks \mdxSymbolClass 4095 = {\mdx@symoff}%
      \AtBeginDocument{{\ttfamily\iffontchar\font"2713 \else\global\let\mdx@ttsymbols\@secondoftwo\fi}%
        {\normalfont
        \count@="2000\relax
        \loop
          \iffontchar\font\count@\else\global\XeTeXcharclass\count@=\mdxSymbolClass\fi
        \ifnum\count@<"2BFF\relax\advance\count@\@ne\repeat}%
        \XeTeXinterchartokenstate=1\relax}%
    }{}%
  \fi
\fi
\makeatother
]==]

-- U zaglavlje LaTeX-a dodaje stil i babel opciju provide=*, s kojom hrvatski radi
-- i u BasicTeX-u bez klasičnih babel datoteka jezika. Stil je, redom:
--   metapodatak mdx-tex (putanja; postavlja ga mdx),
--   metapodatak mdx-style (ime stila iz YAML zaglavlja, npr. za Obsidian),
--   inače styles/corporate/style.tex uz filter.
local function add_style(meta)
  local style
  if meta['mdx-tex'] then
    style = pandoc.utils.stringify(meta['mdx-tex'])
  elseif meta['mdx-style'] then
    local name = pandoc.utils.stringify(meta['mdx-style'])
    style = pandoc.path.join({ script_dir, 'styles', name, 'style.tex' })
  else
    style = pandoc.path.join({ script_dir, 'styles', 'corporate', 'style.tex' })
  end
  local f = io.open(style, 'r')
  if not f then
    error('mdx.lua: ne mogu pročitati LaTeX stil: ' .. style)
  end
  local content = f:read('a') .. '\n' .. SYMBOL_FALLBACK
  f:close()

  local includes = meta['header-includes']
  if includes == nil then
    includes = pandoc.List({})
  elseif pandoc.utils.type(includes) ~= 'List' then
    includes = pandoc.List({ includes })
  end
  includes:insert(pandoc.Blocks({ pandoc.RawBlock('latex', content) }))
  meta['header-includes'] = includes

  if meta.babeloptions == nil then meta.babeloptions = 'provide=*' end
  return meta
end

local function raw(s)
  return pandoc.RawBlock('latex', s)
end

-- Popis u ćeliji tablice postaje niz redaka s oznakom i visećom uvlakom,
-- jer LaTeX popis u ćeliji dodaje prazan redak iznad sebe.
local function list_items(items, mark)
  local out = {}
  for i, item in ipairs(items) do
    local inl = pandoc.Inlines({ pandoc.RawInline('latex', '\\mdxCellItem{' .. mark(i) .. '}') })
    for j, b in ipairs(item) do
      if b.t == 'Plain' or b.t == 'Para' then
        if j > 1 then inl:insert(pandoc.Space()) end
        inl:extend(b.content)
      end
    end
    out[#out + 1] = pandoc.Para(inl)
  end
  return out
end

local cell_lists = {
  BulletList = function(l)
    return list_items(l.content, function() return '\\textcolor{mdxAccent}{\\textbullet}' end)
  end,
  OrderedList = function(l)
    local start = l.start or 1
    return list_items(l.content, function(i) return tostring(start + i - 1) .. '.' end)
  end,
}

-- Blokove pretvara u LaTeX tekst prikladan za ćeliju tablice.
local function to_latex(blocks)
  blocks = pandoc.Blocks(blocks):walk(cell_lists)
  local s = pandoc.write(pandoc.Pandoc(blocks), 'latex')
  s = s:gsub('[ \t\r\n]+$', ''):gsub('\n[ \t\r]*\n+', '\\par ')
  return s
end

local align_cmd = {
  AlignLeft = '\\raggedright',
  AlignRight = '\\raggedleft',
  AlignCenter = '\\centering',
  AlignDefault = '\\raggedright',
}

local function col_spec(align, width)
  return string.format(
    '>{%s\\arraybackslash}p{\\dimexpr %.4f\\linewidth-2\\tabcolsep\\relax}',
    align_cmd[align] or '\\raggedright', width)
end


local function render_table(tbl, env)
  local n = #tbl.colspecs
  local widths, sep = column_widths(tbl)
  local aligns, specs = {}, {}
  local last_align = last_column_align(tbl)
  for i, cs in ipairs(tbl.colspecs) do
    local align = cs[1]
    -- Kao u style.css: zadnji stupac s brojevima je desno poravnat (last_column_align).
    if i == n and last_align then align = last_align end
    aligns[i] = align
    specs[i] = col_spec(align, widths[i])
  end

  local covered = {} -- stupci koje zauzima ćelija iz retka iznad (rowspan)

  local function render_row(row, is_head)
    local parts, cells, col, ci = {}, row.cells, 1, 1
    while col <= n do
      if (covered[col] or 0) > 0 then
        covered[col] = covered[col] - 1
        parts[#parts + 1] = is_head and '\\mdxHeadCell' or ''
        col = col + 1
      elseif ci <= #cells then
        local cell = cells[ci]
        ci = ci + 1
        local span = math.min(cell.col_span, n - col + 1)
        local content = to_latex(cell.contents)
        if is_head then content = '\\mdxHeadCell ' .. content end
        if span > 1 then
          local w = 0
          for k = col, col + span - 1 do w = w + widths[k] end
          local align = cell.alignment ~= 'AlignDefault' and cell.alignment or aligns[col]
          content = string.format('\\multicolumn{%d}{%s}{%s}', span, col_spec(align, w), content)
        end
        if cell.row_span > 1 then
          for k = col, col + span - 1 do covered[k] = cell.row_span - 1 end
        end
        parts[#parts + 1] = content
        col = col + span
      else
        parts[#parts + 1] = is_head and '\\mdxHeadCell' or ''
        col = col + 1
      end
    end
    return table.concat(parts, ' & ') .. ' \\\\'
  end

  local head = {}
  for _, row in ipairs(tbl.head.rows) do
    head[#head + 1] = '\\rowcolor{mdxHeadBg}' .. render_row(row, true)
  end

  local body, k = {}, 0
  for _, tb in ipairs(tbl.bodies) do
    for _, row in ipairs(tb.head) do
      body[#body + 1] = '\\rowcolor{mdxHeadBg}' .. render_row(row, true)
    end
    for _, row in ipairs(tb.body) do
      k = k + 1
      local stripe = (k % 2 == 0) and '\\rowcolor{mdxStripe}' or ''
      body[#body + 1] = stripe .. render_row(row, false) .. '\\hline'
    end
  end
  for _, row in ipairs(tbl.foot.rows) do
    body[#body + 1] = render_row(row, false) .. '\\hline'
  end

  local caption = ''
  if tbl.caption and tbl.caption.long and #tbl.caption.long > 0 then
    caption = to_latex(tbl.caption.long)
  end

  local spec = table.concat(specs)
  local out = { string.format('{\\mdxTableFont\\renewcommand\\arraystretch{\\mdxTableStretch}\\setlength\\tabcolsep{%.1fmm}%%', sep) }

  if env == 'longtable' then
    out[#out + 1] = '\\begin{longtable}{' .. spec .. '}'
    if caption ~= '' then out[#out + 1] = '\\caption*{' .. caption .. '}\\\\' end
    if #head > 0 then
      out[#out + 1] = table.concat(head, '\n')
      out[#out + 1] = '\\endfirsthead'
      out[#out + 1] = table.concat(head, '\n')
      out[#out + 1] = '\\endhead'
    end
    out[#out + 1] = table.concat(body, '\n')
    out[#out + 1] = '\\end{longtable}}'
  else
    out[#out + 1] = '\\par\\noindent\\begin{tabular}{' .. spec .. '}'
    if #head > 0 then out[#out + 1] = table.concat(head, '\n') end
    out[#out + 1] = table.concat(body, '\n')
    out[#out + 1] = '\\end{tabular}\\par}'
    if caption ~= '' then
      out[#out + 1] = '{\\centering\\small\\color{mdxMuted}' .. caption .. '\\par}'
    end
  end

  return raw(table.concat(out, '\n'))
end

-- Odlomak koji sadrži samo izdvojenu formulu ($$...$$).
local function is_display_math(block)
  if block.t ~= 'Para' then return false end
  local found = false
  for _, el in ipairs(block.content) do
    if el.t == 'Math' and el.mathtype == 'DisplayMath' then
      found = true
    elseif el.t ~= 'Space' and el.t ~= 'SoftBreak' then
      return false
    end
  end
  return found
end

local inner_tables = {
  Table = function(tbl) return render_table(tbl, 'tabular') end,
}

local function boxed(blocks)
  local out = pandoc.Blocks({ raw('\\begin{mdxcallout}') })
  out:extend(pandoc.Blocks(blocks):walk(inner_tables))
  out:insert(raw('\\end{mdxcallout}'))
  return out
end

-- SVG slike pretvara u PDF (rsvg-convert), jer ih LaTeX ne može učitati,
-- a Pandoc to sam radi samo kad je --pdf-engine zadan kratkim imenom.
local function svg_to_pdf(img)
  local svg = fetch_svg(img)
  if not svg then return nil end
  local pdf = rsvg({ '-f', 'pdf' }, svg)
  if not pdf then
    io.stderr:write('mdx.lua: za SVG sliku ' .. img.src .. ' treba rsvg-convert (brew install librsvg)\n')
    return nil
  end
  local name = pandoc.utils.sha1(svg) .. '.pdf'
  pandoc.mediabag.insert(name, 'application/pdf', pdf)
  img.src = name
  return img
end

local blocks_filter = {
  Meta = add_style,
  Image = svg_to_pdf,

  Div = function(div)
    local out = pandoc.Blocks({})
    if div.classes:includes('page-break') then out:insert(raw('\\clearpage')) end
    if div.classes:includes('callout') then
      out:extend(boxed(div.content))
      return out
    end
    if #out > 0 then
      out:insert(div)
      return out
    end
  end,

  BlockQuote = function(bq)
    return boxed(bq.content)
  end,

  Header = function(h)
    if h.classes:includes('page-break') then
      return { raw('\\clearpage'), h }
    end
  end,

  CodeBlock = function(cb)
    return { raw('\\begin{mdxcode}'), cb, raw('\\end{mdxcode}') }
  end,

  HorizontalRule = function()
    return raw('\\mdxRuleLine')
  end,

  Blocks = function(blocks)
    local out = pandoc.Blocks({})
    for i, block in ipairs(blocks) do
      local prev = out[#out]
      if is_display_math(block) and prev and prev.t == 'Para' then
        -- Izdvojena formula ostaje u odlomku iznad, inače LaTeX dodaje prazan redak.
        prev.content:insert(pandoc.SoftBreak())
        prev.content:extend(block.content)
      else
        local next_block = blocks[i + 1]
        if block.t == 'Header' and next_block
            and (next_block.t == 'Table' or next_block.t == 'Figure') then
          -- Naslov ne ostaje sam na dnu stranice, odvojen od tablice ili slike.
          out:insert(raw('\\mdxNeedSpace{12\\baselineskip}'))
        end
        out:insert(block)
      end
    end
    return out
  end,
}

local tables_filter = {
  Table = function(tbl) return render_table(tbl, 'longtable') end,
}

return { mermaid_filter, blocks_filter, tables_filter }
