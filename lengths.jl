# A length in the panel of a part is Julia code, like `1.2m + 30cm`. Julia
# works out what it comes to, with the units of Units.jl. As in Julia, a
# length has its unit: a plain number isn't one, and the field says so. When
# Ladder shows the plan, the field is Ladder's own field of Julia code, so its
# code has the colours of code and its keys work as they do on a page.
#
# ArchLang has sums of its own: `1m + 20cm`, `2400/2` and `sqrt(2)*1m` are
# lengths there too, so the plan's file keeps the code itself when ArchLang
# gets the same length from it, as near as a millimetre. ArchLang writes an
# inch `in`, a word of Julia's, so `6inch` goes in as `6in`. Some code
# ArchLang reads another way, like `2 + 3cm` (32 mm there, and 5 cm in
# Units.jl), and some it can't read at all, like `π*1m`. Then the file gets
# the number that Julia got, and a comment at the end of the line keeps the
# code:
#
#     window on kitchen.top at center width 50  # Julia: width: 2 + 3cm = 50
#
# The comment keeps the code, too, when ArchLang's text of it isn't what was
# typed, like `6in` for `6inch`. The field shows the code again while the
# length in the file is still the number after " = ". A comment that no
# longer matches is left alone, and the field shows the file's own text.
# Code from a file never runs: only what's typed in a field does.

@use "github.com/jkroso/Units.jl" => Units
@use "github.com/jkroso/Units.jl/Imperial" => Imperial
@use "./source_edit" mask_non_code statement_header_end splice_bytes set_clause_value valid_utf8_span

const made = Ref{Any}(nothing)

"""
A module that has every unit of Units.jl, in which a field's code runs. It's
made when it's first needed: a module made while Julia compiles this file
couldn't have names put in it.
"""
workspace() = begin
  made[] === nothing || return made[]
  units = Module(:ArchUnits)
  seen = Set{Symbol}()
  for src in (Units, Imperial), n in names(src; all=true)
    s = string(n)
    (n === nameof(src) || n in seen || n in (:eval, :include) || startswith(s, "#") || startswith(s, "include") ||
     !isdefined(src, n) || Base.isexported(Base, n)) && continue
    push!(seen, n)
    Core.eval(units, :(const $n = $(QuoteNode(getfield(src, n)))))
  end
  Core.eval(units, Expr(:export, seen...))
  m = Module(:ArchLengths)
  Core.eval(m, :(const ArchUnits = $units))
  Core.eval(m, :(using .ArchUnits))
  made[] = m
end

"What `code` comes to: `(value, false)`, or `(error, true)` when it fails"
evaluate(code::AbstractString) =
  try
    (Base.include_string(workspace(), String(code), "field"), false)
  catch err
    (err isa LoadError ? err.error : err, true)
  end

"The value `x` as Julia shows it, or a line that says what went wrong"
shown(x, failed=false) = begin
  failed || return sprint(show, x, context=:limit => true)
  lines = split(sprint(showerror, x), '\n')
  # A parse error says what's wrong on its last line, under a picture of where it is
  i = findlast(l -> occursin("──", l), lines)
  i === nothing ? String(strip(first(lines))) : "ParseError: " * strip(last(split(lines[i], "──")))
end

"A number as ArchLang takes it: 48 not 48.0"
figures(x::Real) = isinteger(x) && abs(x) < 1e15 ? string(round(Int, x)) : string(Float64(x))

"How many millimetres the value `x` is: a length, or a plain number in millimetres. Nothing for anything else."
millimetres(x) = begin
  x isa Units.ScalingUnit && (x = Float64(x))
  x isa Units.Length && return Float64(convert(Units.mm, x).value)
  x isa Real && !(x isa Bool) && isfinite(x) && return Float64(x)
  nothing
end

# --- Julia's code as ArchLang reads it ----------------------------------------------------

"Each unit that both Julia and ArchLang know, with how many millimetres it is and how ArchLang writes it"
const UNITS = Dict(:mm => (1.0, "mm"), :cm => (10.0, "cm"), :m => (1000.0, "m"), :ft => (304.8, "ft"), :inch => (25.4, "in"))

"The functions that ArchLang knows by the same name as Julia's"
const FUNCTIONS = (:min, :max, :abs, :sqrt, :floor, :ceil, :round)

isnumber(x) = x isa Union{Integer,AbstractFloat} && !(x isa Bool)

"""
The code `ex`, parsed, as ArchLang writes it, with what ArchLang gets from
it and how tightly it binds (1 for + and -, 2 for * and /, 3 for a sign and
4 for anything that needs no brackets). Nothing when ArchLang can't read it.
ArchLang reads a plain number as millimetres, and rounds a number with a unit
to a whole millimetre.
"""
archlang(ex) = begin
  isnumber(ex) && return (text=figures(ex), value=Float64(ex), binds=ex < 0 ? 3 : 4)
  ex isa Expr && ex.head === :call || return nothing
  f, args = ex.args[1], ex.args[2:end]
  # A number with a unit, like 1.2m
  if f === :* && length(args) == 2 && isnumber(args[1]) && args[1] >= 0 && get(UNITS, args[2], nothing) !== nothing
    mm, unit = UNITS[args[2]]
    return (text=figures(args[1]) * unit, value=round(args[1] * mm, RoundNearestTiesAway), binds=4)
  end
  parts = map(archlang, args)
  any(isnothing, parts) && return nothing
  inside(p, least) = p.binds < least ? "(" * p.text * ")" : p.text
  if f === :+ && length(parts) >= 2
    (text=join((inside(p, 1) for p in parts), " + "), value=sum(p.value for p in parts), binds=1)
  elseif f === :- && length(parts) == 2
    (text=inside(parts[1], 1) * " - " * inside(parts[2], 2), value=parts[1].value - parts[2].value, binds=1)
  elseif f === :- && length(parts) == 1
    (text="-" * inside(parts[1], 4), value=-parts[1].value, binds=3)
  elseif f === :* && length(parts) >= 2
    (text=join((inside(p, 2) for p in parts), "*"), value=prod(p.value for p in parts), binds=2)
  elseif f === :/ && length(parts) == 2
    (text=inside(parts[1], 2) * "/" * inside(parts[2], 3), value=parts[1].value / parts[2].value, binds=2)
  elseif f in FUNCTIONS
    value = try Float64(getfield(Base, f)((p.value for p in parts)...)) catch; return nothing end
    (text=string(f) * "(" * join((p.text for p in parts), ", ") * ")", value=value, binds=4)
  else
    nothing
  end
end

"ArchLang's text of a length as Julia code: an inch is `inch`, as `in` is a word of Julia's"
julia_code(text::AbstractString) = begin
  s = replace(String(text), r"(\d+(?:\.\d+)?)ft(\d+(?:\.\d+)?)in\b" => s"(\1ft + \2inch)")
  replace(s, r"(?<=[\d.])in\b" => "inch")
end

squashed(s) = replace(String(s), r"\s+" => "")

"""
The plan's own text of a length as Julia code, with its unit: a plain number,
which ArchLang takes as millimetres, gets `mm`, and `in` becomes `inch`.
"""
plan_code(text::AbstractString) = occursin(r"^\d*\.?\d+$", text) ? text * "mm" : julia_code(text)

"Is `code` one length and its unit, like `1400mm` or `1.2m`, and nothing more?"
one_length(code::AbstractString) = occursin(r"^\d*\.?\d+(mm|cm|m|ft|inch)$", strip(code))

"""
A length that was typed in a field: the `text` that the plan's file gets,
the `code` that a comment keeps (or nothing when the file's text is the
code), and how many millimetres it is.
"""
struct Typed
  text::String
  code::Union{Nothing,String}
  mm::Float64
end

"""
What the code `code` that was typed in a field puts in the plan's file: a
`Typed`, or words that say what's wrong with it.
"""
read_length(code::AbstractString) = begin
  code = String(strip(code))
  isempty(code) && return "Type a length, like 1.2m or 900mm"
  x, failed = evaluate(code)
  failed && return shown(x, true)
  mm = millimetres(x)
  mm === nothing && return "Needs a length, and this comes to $(shown(x))"
  # As in Julia, a number is no length until it has a unit
  x isa Units.Length || return "Needs a unit, like $(shown(x))mm"
  ex = try Meta.parse(code) catch; nothing end
  a = ex === nothing ? nothing : archlang(ex)
  text = a !== nothing && abs(a.value - mm) < 1 ? a.text : figures(round(mm, digits=1))
  Typed(text, squashed(julia_code(text)) == squashed(code) ? nothing : code, mm)
end

# --- Where a length is in the plan's text --------------------------------------------------

skip_space(s, i) = (n = ncodeunits(s); while i <= n && s[i] in (' ', '\t'); i += 1 end; i)

"The index just after the bracket that closes the one at `i`, or nothing"
after_bracket(s, i) = begin
  depth = 0
  for j in i:ncodeunits(s)
    s[j] == '(' && (depth += 1)
    s[j] == ')' && (depth -= 1; depth == 0 && return j + 1)
  end
  nothing
end

"The index just after the number, name, call or bracket of ArchLang's that starts at `i`, or nothing"
operand_end(s, i) = begin
  i = skip_space(s, i)
  i > ncodeunits(s) && return nothing
  c = s[i]
  c in ('-', '+') && return operand_end(s, i + 1)
  c == '(' && return after_bracket(s, i)
  m = match(r"^(?:\d*\.?\d+(?:mm|cm|m|ft|in)?)+", SubString(s, i))
  m !== nothing && return i + ncodeunits(m.match)
  m = match(r"^[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*", SubString(s, i))
  m === nothing && return nothing
  j = i + ncodeunits(m.match)
  j <= ncodeunits(s) && s[j] == '(' ? after_bracket(s, j) : j
end

"""
Where the sum of ArchLang's that starts at `i` of `s` is: its first index and
the index just after it, or nothing. It ends where a clause's word follows a
number, as `sill` does in `width 1m + 20cm sill 900`.
"""
sum_span(s, i) = begin
  i = skip_space(s, i)
  j = operand_end(s, i)
  j === nothing && return nothing
  while true
    k = skip_space(s, j)
    (k <= ncodeunits(s) && s[k] in ('+', '-', '*', '/')) || break
    next = operand_end(s, k + 1)
    next === nothing && break
    j = next
  end
  (i, j)
end

"The text of the statement from `start0` up to its `{` or its comment, with strings and comments as spaces"
header(src::String, start0::Int, end0::Int) = begin
  bytes = codeunits(src)
  stop = statement_header_end(bytes, start0, end0)
  mask_non_code(@view bytes[start0+1:stop])
end

"""
Where the length of the clause `key` (like "width") of the statement from
`start0` to `end0` is in `src`: from and to, counted from 0. Nothing when the
statement doesn't say it.
"""
clause_span(src::String, start0::Int, end0::Int, key::AbstractString) = begin
  valid_utf8_span(src, start0, end0) || return nothing
  s = header(src, start0, end0)
  m = match(Regex("(?<![A-Za-z0-9_=.-])" * key * "(?=\\s)"), s)
  m === nothing && return nothing
  span = sum_span(s, m.offset + ncodeunits(m.match))
  span === nothing ? nothing : (start0 + span[1] - 1, start0 + span[2] - 1)
end

"""
Where the two lengths of the `size` of the statement from `start0` to `end0`
are, as `clause_span` gives one: `(w, h)`, or nothing.
"""
size_spans(src::String, start0::Int, end0::Int) = begin
  valid_utf8_span(src, start0, end0) || return nothing
  s = header(src, start0, end0)
  m = match(r"(?<![A-Za-z0-9_=.-])size(?=\s)", s)
  m === nothing && return nothing
  w = sum_span(s, m.offset + ncodeunits(m.match))
  w === nothing && return nothing
  k = skip_space(s, w[2])
  (k <= ncodeunits(s) && s[k] in ('x', 'X')) || return nothing
  h = sum_span(s, k + 1)
  h === nothing && return nothing
  ((start0 + w[1] - 1, start0 + w[2] - 1), (start0 + h[1] - 1, start0 + h[2] - 1))
end

text_at(src::String, span) = String(codeunits(src)[span[1]+1:span[2]])

# --- The comment that keeps the code -------------------------------------------------------

const MARK = "Julia: "

"The line of `src` that the byte `at0` is in: from and to, counted from 0, without its end"
line_around(src::String, at0::Int) = begin
  bytes = codeunits(src)
  from = at0
  while from > 0 && bytes[from] != UInt8('\n'); from -= 1 end
  to = at0
  while to < length(bytes) && bytes[to+1] != UInt8('\n'); to += 1 end
  (from, to)
end

"Where the comment of the line from `from0` to `to0` starts, counted from 0, or nothing"
comment_start(src::String, from0::Int, to0::Int) = begin
  bytes = codeunits(src)
  in_str = false
  i = from0 + 1
  while i <= to0
    b = bytes[i]
    if in_str
      b == UInt8('\\') && (i += 2; continue)
      b == UInt8('"') && (in_str = false)
    elseif b == UInt8('"')
      in_str = true
    elseif b == UInt8('#')
      return i - 1
    end
    i += 1
  end
  nothing
end

"""
What the comment `text` keeps: the words before its code, and a code and
the length that it came to for each name of a length, in order.
"""
kept_codes(text::AbstractString) = begin
  at = findfirst(MARK, text)
  at === nothing && return (String(rstrip(text)), Pair{String,Tuple{String,String}}[])
  before = String(rstrip(rstrip(text[1:prevind(text, first(at))]), ';'))
  out = Pair{String,Tuple{String,String}}[]
  for entry in split(text[nextind(text, last(at)):end], r";\s*(?=[A-Za-z_][A-Za-z0-9_]*: )")
    m = match(r"^\s*([A-Za-z_][A-Za-z0-9_]*): (.*)$", entry)
    m === nothing && continue
    rest = String(m.captures[2])
    eq = findlast(" = ", rest)
    eq === nothing && continue
    push!(out, String(m.captures[1]) => (String(strip(rest[1:prevind(rest, first(eq))])), String(strip(rest[nextind(rest, last(eq)):end]))))
  end
  (before, out)
end

"The comment of the line that the byte `at0` of `src` is in, or \"\""
comment_of(src::String, at0::Int) = begin
  from, to = line_around(src, at0)
  c = comment_start(src, from, to)
  c === nothing ? "" : String(codeunits(src)[c+1:to])
end

"""
The code that the comment of the statement that ends its words at `at0`
keeps for the length `name`, while that length's text in the file is still
`text`. Else nothing.
"""
kept_code(src::String, at0::Int, name, text) = begin
  _, codes = kept_codes(comment_of(src, at0))
  for (n, (code, value)) in codes
    n == string(name) && squashed(value) == squashed(text) && return code
  end
  nothing
end

"""
`src` with the comment of the line that the byte `at0` is in keeping `code`
for the length `name`, which came to `text`. With no `code`, the comment
keeps nothing for `name`. Its other words stay.
"""
keep_code(src::String, at0::Int, name, code, text) = begin
  from, to = line_around(src, at0)
  c = comment_start(src, from, to)
  before, codes = c === nothing ? ("", Pair{String,Tuple{String,String}}[]) : kept_codes(String(codeunits(src)[c+1:to]))
  i = findfirst(p -> p.first == string(name), codes)
  had = i !== nothing
  if code === nothing
    had || return src
    deleteat!(codes, i)
  elseif had
    codes[i] = string(name) => (String(code), String(text))
  else
    push!(codes, string(name) => (String(code), String(text)))
  end
  words = isempty(codes) ? "" : MARK * join(("$n: $code = $value" for (n, (code, value)) in codes), "; ")
  own = strip(before) in ("", "#") ? "" : before
  comment = isempty(own) ? (isempty(words) ? "" : "# " * words) : isempty(words) ? own : own * "; " * words
  # The statement's words, without the spaces before its comment
  stop = c === nothing ? to : c
  bytes = codeunits(src)
  while stop > from && bytes[stop] in (UInt8(' '), UInt8('\t')); stop -= 1 end
  splice_bytes(src, stop, to, isempty(comment) ? "" : "  " * comment)
end

# --- Lengths of a statement ------------------------------------------------------------------

"""
`src` with the length `name` of the statement from `start0` to `end0` made
the `Typed` length `t`: its clause `key`, like "width", or one side of its
`size` when `key` is `:w` or `:h`. Nothing when the statement has no such
length to change.
"""
set_length(source::AbstractString, start0::Int, end0::Int, key, name, t::Typed) = begin
  src = String(source)
  out = if key === :w || key === :h
    spans = size_spans(src, start0, end0)
    spans === nothing && return nothing
    (w0, w1), (h0, h1) = spans
    w, h = key === :w ? (t.text, text_at(src, (h0, h1))) : (text_at(src, (w0, w1)), t.text)
    plain(s) = occursin(r"^\d*\.?\d+(?:mm|cm|m|ft|in)?$", s)
    # `900x2000` stays as tight as it was, and a sum gets spaces round its x
    tight = !occursin(' ', text_at(src, (w0, h1))) && plain(w) && plain(h)
    splice_bytes(src, w0, h1, tight ? w * "x" * h : w * " x " * h)
  else
    span = clause_span(src, start0, end0, key)
    span === nothing ? set_clause_value(src, start0, end0, key, t.text) : splice_bytes(src, span[1], span[2], t.text)
  end
  out === nothing && return nothing
  stop = statement_header_end(codeunits(out), start0, end0 + ncodeunits(out) - ncodeunits(src))
  keep_code(out, stop, name, t.code, t.text)
end

"""
What a field shows for the length `name` of the statement from `start0` to
`end0`: the code that its comment keeps, or the file's own text as Julia
code. Nothing when the statement doesn't say it.
"""
length_code(source::AbstractString, start0::Int, end0::Int, key, name) = begin
  src = String(source)
  valid_utf8_span(src, start0, end0) || return nothing
  span = if key === :w || key === :h
    spans = size_spans(src, start0, end0)
    spans === nothing ? nothing : spans[key === :w ? 1 : 2]
  else
    clause_span(src, start0, end0, key)
  end
  span === nothing && return nothing
  text = text_at(src, span)
  code = kept_code(src, statement_header_end(codeunits(src), start0, end0), name, text)
  code === nothing ? plan_code(text) : code
end

export Typed, read_length, set_length, length_code, size_spans, text_at, clause_span, julia_code, plan_code, one_length, archlang, millimetres, figures,
       kept_codes, keep_code, workspace
