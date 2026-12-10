-- StarSlash's own Pandoc filter, run after mdx.lua for every export (not part of the mdx
-- library; Scripts/import-styles.sh leaves it alone). It gives the document's `footer:` (front
-- matter) to the styles that show one:
--   PDF   \mdxfooter, which a style's style.tex shows (the built-in styles: bottom left);
--   HTML  the CSS variable --mdx-footer, which a style's style.css can show on printed pages:
--         @page { @bottom-left { content: var(--mdx-footer, "") } }
--   Word  StarSlash puts the text in place of {{footer}} in the reference document's footers
--         after Pandoc (Pandoc keeps `footer:` in the document's custom properties).
-- Without `footer:` it changes nothing.

local function add_to_header(meta, block)
  local includes = meta['header-includes']
  if includes == nil then
    includes = pandoc.List({})
  elseif pandoc.utils.type(includes) ~= 'List' then
    includes = pandoc.List({ includes })
  end
  includes:insert(pandoc.Blocks({ block }))
  meta['header-includes'] = includes
end

local function footer_inlines(value)
  local kind = pandoc.utils.type(value)
  if kind == 'Inlines' then return value end
  if kind == 'Blocks' then return pandoc.utils.blocks_to_inlines(value) end
  return pandoc.Inlines(pandoc.utils.stringify(value))
end

-- A CSS string: quotes, backslashes, angle brackets (no </style>) and line breaks escaped.
local function css_string(text)
  local escaped = text:gsub('[\\"<>\r\n]', function(c)
    return string.format('\\%X ', string.byte(c))
  end)
  return '"' .. escaped .. '"'
end

function Meta(meta)
  if meta.footer == nil then return nil end
  local inlines = footer_inlines(meta.footer)
  if FORMAT:match('latex') then
    local tex = pandoc.write(pandoc.Pandoc({ pandoc.Plain(inlines) }), 'latex'):gsub('%s+$', '')
    -- After the style (mdx.lua added it to the header), which provides \mdxfooter empty.
    add_to_header(meta, pandoc.RawBlock('latex', '\\def\\mdxfooter{' .. tex .. '}'))
    return meta
  elseif FORMAT:match('html') then
    local text = pandoc.utils.stringify(inlines)
    add_to_header(meta, pandoc.RawBlock('html',
      '<style>:root { --mdx-footer: ' .. css_string(text) .. '; }</style>'))
    return meta
  end
  return nil
end
