# The parameters of a plan
#
# A plan's parameters are its own `let`s, like `let living_width = 7m`: those
# of the plan itself, and not those in a loop, an `if` or a component. The
# page that holds the plan can give one a value. A sum or a row of a sheet does,
# when Julia knows it by the same name: "Living width" in a sheet is
# living_width. Only the text that the compiler reads gets the page's value.
# The plan's own text keeps its own, so the plan still works by itself, in a
# file of its own, say.
#
# A length goes in as millimetres, with the unit: 6.5m is 6500mm. A number
# goes in as it is, so a number of bedrooms can say how many times a loop goes
# round. Words go in as a string, and true and false as they are. Anything
# else, like an area, doesn't go in: the plan keeps its own value, and the
# Parameters panel says why. So does a value that uses the numbers that the
# plan gives the page, as that would go round in a circle.
#
# The compiler says where each part of the plan is in the text that it read.
# `moved_back` gives those places in the plan's own text, which the panels
# change.
#
# The Parameters panel is a sheet with a row for each parameter. A change to
# a row's code changes the `let`, a new row adds one, a new name renames the
# `let` and each use of it, and a row taken away takes its `let` away, when the
# plan doesn't use it: see `sheet_edit`.

@use "github.com/jkroso/Prospects.jl" @def
@use "github.com/jkroso/Units.jl" => Units
@use "./model" PlanResult
@use "./lengths" figures

"A parameter of a plan: a `let` of the plan itself. Places in the plan's text are byte offsets from 0."
@def struct Param
  name::String = ""
  code::String = ""
  from::Int = 0    # where its code starts
  to::Int = 0      # where its code ends
  start::Int = 0   # where its line starts
  stop::Int = 0    # where its line ends, before the newline
end

"A name that ArchLang takes"
const NAME = r"^[A-Za-z_][A-Za-z0-9_]*$"

"""
The text `src` twice, byte for byte: with what isn't code as spaces, and
with only its comments as spaces. What isn't code is the words of each
string and each comment. A string's quotes aren't code either, but what's in
braces in it is, like `{names[i]}`. A string keeps its words in the second,
so the code of a `let` ends where its string does.
"""
masks(src::AbstractString) = begin
  code = Vector{UInt8}(codeunits(String(src)))
  plain = copy(code)
  n = length(code)
  i, in_str, inner = 1, false, 0
  while i <= n
    b = code[i]
    if in_str && inner == 0
      if b == UInt8('\\') && i < n
        code[i] = code[i+1] = UInt8(' ')
        i += 2
        continue
      end
      b == UInt8('"') && (in_str = false)
      b == UInt8('{') && (inner = 1)
      code[i] = UInt8(' ')
    elseif in_str
      b == UInt8('{') && (inner += 1)
      b == UInt8('}') && (inner -= 1; inner == 0 && (code[i] = UInt8(' ')))
    elseif b == UInt8('"')
      in_str = true
      code[i] = UInt8(' ')
    elseif b == UInt8('#')
      while i <= n && code[i] != UInt8('\n')
        code[i] = plain[i] = UInt8(' ')
        i += 1
      end
      continue
    elseif b >= 0x80
      code[i] = UInt8(' ')
    end
    i += 1
  end
  (String(code), String(plain))
end

"The text `src` with what isn't code as spaces, byte for byte: see `masks`"
code_only(src::AbstractString) = masks(src)[1]

"The first word of the line `line`, or \"\""
first_word(line::AbstractString) = (m = match(r"[A-Za-z_][A-Za-z0-9_]*", line); m === nothing ? "" : String(m.match))

"The parameters of the plan whose text is `src`, in the order they're in"
plan_params(src::AbstractString) = begin
  src = String(src)
  code, plain = masks(src)
  bytes = codeunits(code)
  n = length(bytes)
  out = Param[]
  blocks = String[]   # the first word of each block that the line is in, like "plan" or "for"
  at = 0              # where the line starts
  while at < n
    stop = something(findnext(==(UInt8('\n')), bytes, at + 1), n + 1) - 1
    # The line as it is, but with no comment: a string's words aren't spaces, so the code of a `let` starts where its string does
    line = String(codeunits(plain)[at+1:stop])
    m = (isempty(blocks) || blocks == ["plan"]) ? match(r"^[ \t]*let[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*=(?!=)[ \t]*", line) : nothing
    if m !== nothing
      from = at + ncodeunits(m.match)
      to = code_end(bytes, codeunits(plain), from)
      to > from && push!(out, Param(name=String(m.captures[1]), code=String(codeunits(src)[from+1:to]), from=from, to=to, start=at, stop=stop))
    end
    for k in at+1:stop
      bytes[k] == UInt8('{') && push!(blocks, first_word(code[at+1:k]))
      bytes[k] == UInt8('}') && !isempty(blocks) && pop!(blocks)
    end
    at = stop + 1
  end
  out
end

"Where the code of a `let` that starts at `from` ends: at the end of its line, or of the line that closes its brackets"
code_end(code, plain, from) = begin
  depth, k, last = 0, from + 1, from
  while k <= length(code)
    b = code[k]
    b in (UInt8('('), UInt8('[')) && (depth += 1)
    b in (UInt8(')'), UInt8(']')) && (depth -= 1)
    (depth <= 0 && (b == UInt8('\n') || b == UInt8('}'))) && break
    plain[k] in (UInt8(' '), UInt8('\t'), UInt8('\r'), UInt8('\n')) || (last = k)
    k += 1
  end
  last
end

# --- the page's values --------------------------------------------------------------------

const R_VALUE = Units.m^2 * Units.K / Units.W
const U_VALUE = Units.W / (Units.m^2 * Units.K)
const PER_HOUR = Units.hr^-1

"The SI unit that a named thermal parameter expects, when a page gives it a quantity with units"
const FABRIC_UNITS = Dict{Symbol,Any}(
  :wall_r => R_VALUE,
  :ceiling_r => R_VALUE,
  :under_slab_r => R_VALUE,
  :slab_edge_r => R_VALUE,
  :window_u => U_VALUE,
  :slab => Units.m,
  :roof_space => Units.m,
  :air_changes => PER_HOUR,
  :roof_air_changes => PER_HOUR,
)

"Convert a `Units.jl` quantity `x` to a plain number in `unit`, or nothing when the dimensions don't match"
in_unit(x::Units.Unit, unit) = begin
  unit === nothing && return nothing
  q = try x / unit catch; return nothing end
  q isa Real && !(q isa Units.Unit) && isfinite(q) ? Float64(q) : nothing
end

"""
The page's value `x` as the plan's code: a length as millimetres with the
unit, a number as it is, true or false, words as a string, and a list of
those as a list. Nothing for anything else, like an area, or words with a
quote, a brace or a new line in them.
"""
plan_text(x) = begin
  x isa Bool && return x ? "true" : "false"
  x isa AbstractString && return occursin(r"[\"{}\\\n]", x) ? nothing : "\"" * x * "\""
  x isa Units.ScalingUnit && (x = Float64(x))
  x isa Units.Length && return figures(round(Float64(convert(Units.mm, x).value), digits=1)) * "mm"
  x isa Real && !(x isa Units.Unit) && isfinite(x) && return figures(x)
  if x isa AbstractVector || x isa Tuple
    each = map(plan_text, collect(x))
    any(isnothing, each) && return nothing
    return "[" * join(each, ", ") * "]"
  end
  nothing
end

"""
Like `plan_text(x)`, but also converts a thermal or rate quantity with units
(like `2.5m²*K/W`, `4.0W/m²/K`, or `0.75/hr`) to its SI number when `name`
is a known fabric parameter.
"""
plan_text(x, name::AbstractString) = begin
  unit = get(FABRIC_UNITS, Symbol(julia_name(name)), nothing)
  if unit !== nothing && x isa Units.Unit && !(x isa Units.ScalingUnit)
    unit === Units.m && return plan_text(x)
    v = in_unit(x, unit)
    return v === nothing ? nothing : figures(v)
  end
  plan_text(x)
end

"""
What the page says of a parameter of the plan: its name, the page's value of
it as Julia shows it, and why the plan doesn't take that value, or "" when
it does.
"""
@def struct FromPage
  name::String = ""
  shown::String = ""
  why::String = ""
end

"Julia's own name for the name `n`, as a sheet makes it: \"Living width\" is living_width"
julia_name(n::AbstractString) = begin
  s = strip(replace(lowercase(strip(n)), r"[^a-z0-9]+" => "_"), '_')
  isempty(s) ? "" : isdigit(first(s)) ? "_" * s : String(s)
end

"""
The values that the page gives the parameters `params`, as the plan's code
by each one's name, and what the Parameters panel says of each one that the
page names. `values` are the page's values by Julia's name for each, and
`tied` are the names whose values use the plan's own numbers.
"""
page_given(params, values::AbstractDict, tied=()) = begin
  given = Dict{String,String}()
  notes = FromPage[]
  for p in params
    id = julia_name(p.name)
    if id in tied
      push!(notes, FromPage(name=p.name, why="It uses the numbers of this plan, so the plan keeps its own value"))
      continue
    end
    haskey(values, id) || continue
    x = values[id]
    shown = try sprint(show, x, context=:compact => true) catch; string(x) end
    text = plan_text(x, p.name)
    if text === nothing
      push!(notes, FromPage(name=p.name, shown=shown, why="It isn't a length, a number or words, so the plan keeps its own value"))
    else
      given[p.name] = text
      push!(notes, FromPage(name=p.name, shown=shown))
    end
  end
  given, notes
end

# --- the text that the compiler reads ------------------------------------------------------

"""
A part of the text that the compiler reads, `from` to `to`, that's `was_from`
to `was_to` in the plan's own text: the code of a parameter that has the
page's value
"""
const Move = NTuple{4,Int}

"""
The plan's text `src` with the code of each parameter named in `given` as
its value there, and where each of those is in both: see `Move`. A value
gets the new lines that the code it replaces had, so each line keeps its number.
"""
given_source(src::AbstractString, given::AbstractDict) = begin
  src = String(src)
  isempty(given) && return (src, Move[])
  params = filter(p -> haskey(given, p.name), plan_params(src))
  isempty(params) && return (src, Move[])
  bytes = codeunits(src)
  io = IOBuffer()
  moves = Move[]
  at = 0
  for p in params
    write(io, @view bytes[at+1:p.from])
    from = position(io)
    write(io, given[p.name], "\n"^count(==(UInt8('\n')), @view bytes[p.from+1:p.to]))
    push!(moves, (from, position(io), p.from, p.to))
    at = p.to
  end
  write(io, @view bytes[at+1:end])
  (String(take!(io)), moves)
end

"Where the place `k` of the text that the compiler read is in the plan's own text: see `given_source`"
moved_back(moves::Vector{Move}, k::Integer) = begin
  shift = 0
  for (from, to, was_from, was_to) in moves
    k < from && break
    k < to && return was_from + min(k - from, was_to - was_from)
    shift = was_to - to
  end
  k + shift
end

const PLACES = (:span_start, :span_end, :size_span_start, :size_span_end)

"The part `x` of a plan, with each place in it moved by `f`"
moved(x::T, f) where T = T((n in PLACES ? f(getfield(x, n)) : getfield(x, n) for n in fieldnames(T))...)

"The plan `res` that the compiler made of a text with the page's values, with the places of its parts in the plan's own text"
moved_back(res::PlanResult, moves::Vector{Move}) = begin
  isempty(moves) && return res
  f = k -> moved_back(moves, k)
  PlanResult((n in (:rooms, :walls, :openings, :furniture, :diagnostics) ? map(x -> moved(x, f), getfield(res, n)) : getfield(res, n)
              for n in fieldnames(PlanResult))...)
end

# --- changes from the Parameters panel ----------------------------------------------------

"The rows of the Parameters panel for the plan `src`: each parameter's name and code"
param_rows(src::AbstractString) = Tuple{String,String}[(p.name, p.code) for p in plan_params(src)]

"Where each use of the name `name` is in the code of `src`, as byte offsets from 0, with the `let` that names it"
uses_of(src::AbstractString, name::AbstractString) = begin
  code = code_only(src)
  pattern = Regex("(?<![A-Za-z0-9_.])" * name * "(?![A-Za-z0-9_])")
  Int[m.offset - 1 for m in eachmatch(pattern, code)]
end

"The plan `src` with its parameter `p` taken out, the whole line of its `let`"
remove_param(src::AbstractString, p::Param) = begin
  bytes = codeunits(String(src))
  stop = p.stop < length(bytes) ? p.stop + 1 : p.stop
  String(vcat(bytes[1:p.start], bytes[stop+1:end]))
end

"The plan `src` with its parameter `p` given the code `code`"
set_param(src::AbstractString, p::Param, code::AbstractString) = begin
  bytes = codeunits(String(src))
  String(vcat(bytes[1:p.from], codeunits(String(code)), bytes[p.to+1:end]))
end

"The plan `src` with the name `old` as `new`, in its `let` and in each use of it"
rename_param(src::AbstractString, old::AbstractString, new::AbstractString) = begin
  src = String(src)
  bytes = codeunits(src)
  io = IOBuffer()
  at = 0
  for k in uses_of(src, old)
    write(io, @view bytes[at+1:k])
    write(io, new)
    at = k + ncodeunits(old)
  end
  write(io, @view bytes[at+1:end])
  String(take!(io))
end

"""
The plan `src` with a new parameter `name` that has the code `code`, on a
line after the `let` of `after`, or before the first `let` when that's
nothing, or after the line that opens the plan when it has none.
"""
add_param(src::AbstractString, name::AbstractString, code::AbstractString; after=nothing) = begin
  src = String(src)
  params = plan_params(src)
  bytes = codeunits(src)
  line_of(k) = begin
    s = k
    while s > 0 && bytes[s] != UInt8('\n'); s -= 1 end
    e = something(findnext(==(UInt8('\n')), bytes, k + 1), length(bytes) + 1) - 1
    (s, e)
  end
  indent(s, e) = (m = match(r"^[ \t]*", String(bytes[s+1:e])); m.match)
  if after !== nothing
    s, e = after.start, after.stop
    return String(vcat(bytes[1:e], codeunits("\n" * indent(s, e) * "let $name = $code"), bytes[e+1:end]))
  elseif !isempty(params)
    s = params[1].start
    return String(vcat(bytes[1:s], codeunits(indent(s, params[1].stop) * "let $name = $code\n"), bytes[s+1:end]))
  end
  m = match(r"(?m)^[ \t]*plan\b[^\n{]*\{[ \t]*$", code_only(src))
  m === nothing && return nothing
  e = m.offset - 1 + ncodeunits(m.match)
  # The new line is as far in as the line under it, or two spaces further in than the plan's
  next_s, next_e = e + 1, something(findnext(==(UInt8('\n')), bytes, e + 2), length(bytes) + 1) - 1
  inside = next_s < length(bytes) ? indent(next_s, next_e) : ""
  isempty(inside) && (inside = indent(line_of(m.offset - 1)...) * "  ")
  String(vcat(bytes[1:e], codeunits("\n" * inside * "let $name = $code"), bytes[e+1:end]))
end

"""
The rows of `now` that `base` doesn't have, paired with the rows of `base`
that `now` doesn't have, as old and new names: a row whose name was changed.
A row that came takes the name of one that went in the same gap between the
rows that both have. In a gap, the first that went goes with the first that came.
"""
renames(base, now) = begin
  both = Set(n for (n, _) in base) ∩ Set(n for (n, _) in now)
  gaps(rows) = begin
    k, out = 0, Dict{String,Int}()
    for (n, _) in rows
      isempty(n) && continue
      n in both ? (k += 1) : (out[n] = k)
    end
    out
  end
  went, came = gaps(base), gaps(now)
  pairs = Tuple{String,String}[]
  for g in unique(values(went))
    gone = [n for (n, _) in base if get(went, n, -1) == g]
    added = [n for (n, _) in now if get(came, n, -1) == g]
    append!(pairs, zip(gone, added))
  end
  pairs
end

"""
The plan `src` with the changes that the Parameters panel made: from `base`,
the rows that it showed, to `now`, the rows that it has. Each row is a name
and its code. A name that ArchLang can't take, like "Living width", becomes
Julia's name for it, living_width. A row with no name or no code isn't done
yet, and changes nothing. It gives the new text, and what it couldn't do,
in words for a toast.
"""
sheet_edit(src::AbstractString, base, now) = begin
  src = String(src)
  said = String[]
  named(n) = (n = String(strip(n)); occursin(NAME, n) ? n : julia_name(n))
  done(rows) = Tuple{String,String}[(named(n), String(strip(c))) for (n, c) in rows if !isempty(named(n)) && !isempty(strip(c))]
  base, now = done(base), done(now)
  base == now && return (src, said)
  find(name) = (ps = plan_params(src); i = findfirst(p -> p.name == name, ps); i === nothing ? nothing : ps[i])
  # Two rows with one name change nothing: the panel shows the plan's parameters again
  twice = [n for (k, (n, _)) in enumerate(now) if any(r -> r[1] == n, now[1:k-1])]
  isempty(twice) || return (src, ["There's a parameter called $(first(twice)) already"])
  refused = Set{String}()
  for (old, new) in renames(base, now)
    if find(new) !== nothing
      push!(said, "There's a parameter called $new already")
      push!(refused, old)
    elseif find(old) !== nothing
      src = rename_param(src, old, new)
    end
  end
  for (n, c) in now
    p = find(n)
    p === nothing && continue
    c != p.code && (src = set_param(src, p, c))
  end
  names = Set(n for (n, _) in now)
  for (n, _) in base
    (n in names || n in refused) && continue
    p = find(n)
    p === nothing && continue
    # The `let` itself is one use
    if length(uses_of(src, n)) > 1
      push!(said, "The plan uses $n, so it stays")
    else
      src = remove_param(src, p)
    end
  end
  for (i, (n, c)) in enumerate(now)
    find(n) === nothing || continue
    k = findlast(j -> find(now[j][1]) !== nothing, 1:i-1)
    out = add_param(src, n, c; after=k === nothing ? nothing : find(now[k][1]))
    out === nothing ? push!(said, "The plan has no `plan { }` to add $n to") : (src = out)
  end
  (src, said)
end

export Param, FromPage, plan_params, code_only, plan_text, julia_name, page_given, given_source, moved_back, Move,
       param_rows, uses_of, remove_param, set_param, rename_param, add_param, renames, sheet_edit,
       FABRIC_UNITS, in_unit
