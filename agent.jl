# What a floor plan says to the agent beside it in Ladder, and the functions
# that it gives the agent's code: see Ladder's agent/for_agents.jl.
#
# A plan is ArchLang code, which ArchLang's compiler draws. The window holds
# the code, with the user's changes that aren't saved, so the agent changes
# the plan through these functions, which change the code in the window as
# the Properties panel does. The user sees each change at once, and ⌘Z takes
# it back. In the agent's code `shown` is the plan's view:
#
#     rooms(shown)                              # each room: its id, name, place, size and areas
#     size!(shown, "kitchen", 3600, "2.4m")     # make the kitchen 3600 × 2400 mm
#     property!(shown, "door_1", :swing, "outward")
#     set!(shown, "living_width", "7m")         # give the parameter living_width another value
#     checks(shown)                             # what ArchLang says is wrong
#     reference(shown, "spec")                  # ArchLang's own skill: here, the whole language
#
# The functions run outside Ladder's sandbox, so none of them puts the agent's
# code in the plan. A length is a number of millimetres, or text like "4.5m"
# that ArchLang reads as one. A choice is one of the words that the Properties
# panel offers. Words are plain text, which can't end the quotes around them
# or hold a brace, as ArchLang runs the code between braces in a string. The
# functions are those of agent_calls.jl, whose module the sandbox counts as the
# agent's own, so the agent's code can give them methods of its own. Each
# method and each check is here, in a module that the agent's code can't
# change. Each function does its work on the main thread, which owns the
# window, and waits on the code's thread for ArchLang's compiler.
#
# skill/ is ArchLang's own skill for agents, from the npm package
# @chanmeng666/archlang 1.70.0, under its MIT licence: see skill/README.md.
# `reference` gives its parts.

@use "github.com/jkroso/UI.jl" window_of redraw_in!
@use "./model" PlanResult RoomInfo OpeningInfo FurnitureInfo WallInfo
@use "./engine" finish_sync
@use "./host" LADDER host_editor
@use "./source_edit" parse_dim_mm format_dim WINDOW_KINDS DOOR_KINDS
@use "./lengths" figures size_spans text_at
@use "./params" plan_params set_param
@use "./inspector" apply_property_edit ANCHOR_VALUES
@use "./arch_view" ArchView active_result edited compiled env_status glb_key source_hash_hex apply_canvas_source! select_object! save_file! save_arch! reload_file! set_mode! tick! can_undo can_redo step!
@use "./agent_calls" => Calls

const LIMIT = 120                         # seconds that a function waits for ArchLang's compiler
const SKILL = joinpath(@__DIR__, "skill")
"Where Ladder's copy of ArchLang is, and its command-line program"
const PACKAGE = joinpath(@__DIR__, "worker", "node_modules", "@chanmeng666", "archlang")
const CLI = joinpath(@__DIR__, "worker", "node_modules", ".bin", "archlang")
const VIEWS = Dict("2d" => :plan2d, "plan" => :plan2d, "3d" => :plan3d, "model" => :plan3d)
const VIEW_WORDS = Dict(:plan2d => "2D plan", :plan3d => "3D model")
"The kinds of part of a plan, in the order that a search for an id goes through them"
const KINDS = (:room, :door, :window, :opening, :furniture, :wall)
const KIND_WORDS = Dict(:room => "room", :door => "door", :window => "window", :opening => "opening",
                        :furniture => "piece of furniture", :wall => "wall")
"Words that a label or a parameter takes: none can end the quotes around them, or hold a brace, which holds code in ArchLang's strings"
const PLAIN = r"^[^\"\\{}\p{Cc}]{0,80}$"
"A length as ArchLang writes it, like 4500mm, 450cm or 4.5m"
const LENGTH_TEXT = r"^\d+(\.\d+)?(mm|cm|m)$"

"""
What the Properties panel changes of a part of each kind, by name, and what
each takes: `:length`, a length; `:turn`, a number of degrees; `:flag`, true or
false; `:words`, plain text; or a list of the words that it takes. A wall that
`walls from rooms` makes is a `:shell` wall: its properties are the
thicknesses of all such walls.
"""
const PROPERTIES = Dict(
  :room => (label = :words, width = :length, depth = :length, height = :length),
  :door => (width = :length, head = :length, type = DOOR_KINDS, swing = ("inward", "outward"), hinge = ("left", "right"), slide = ("left", "right")),
  :window => (width = :length, sill = :length, head = :length, type = WINDOW_KINDS, hinge = ("left", "right")),
  :opening => (width = :length, head = :length),
  :furniture => (width = :length, depth = :length, rotate = :turn, anchor = ANCHOR_VALUES, flush = :flag, mirror = :flag),
  :wall => (thickness = :length, height = :length, status = ("existing", "new", "demolish")),
  :shell => (exterior = :length, partition = :length))
const PART_WORDS = Dict(:room => "A room", :door => "A door", :window => "A window", :opening => "An opening",
                        :furniture => "A piece of furniture", :wall => "A wall that a `wall` statement makes",
                        :shell => "A wall that `walls from rooms` makes")

"Run `f` on Ladder's main thread, which owns the window, and give what `f` gives"
on_main(f) = (L = LADDER[]; L !== nothing && isdefined(L, :Offer) ? L.Offer.on_main(f) : f())

"How many of something, in words: 1 room, 3 rooms"
count_words(n, one, many) = "$n $(n == 1 ? one : many)"

r1(x) = round(x; digits=1)
r2(x) = round(x; digits=2)

"`x` as the plan's code has it: 4500, not 4500.0"
written(x::Real) = figures(r1(x))

"`x` as a finite number, or an error that names `what`"
finite(x::Real, what) = x isa Bool || !isfinite(x) ? error("The $what must be a finite number.") : Float64(x)
finite(x, what) = error("The $what must be a number, like 90, and not $(repr(x)).")

"How many millimetres the length `x` is: a number of millimetres, or text like \"4.5m\", \"450cm\" or \"4500mm\""
millimetres(x::Real, what) = finite(x, what)
millimetres(x::AbstractString, what) = begin
  p = parse_dim_mm(strip(x))
  p === nothing && error("The $what must be a number of millimetres, like 4500, or a length like \"4.5m\", \"450cm\" or \"4500mm\", and not $(repr(x)).")
  p[1]
end
millimetres(x, what) = error("The $what must be a number of millimetres, like 4500, or a length like \"4.5m\", and not $(repr(x)).")

"`s` as words that the plan takes, or an error that says what words are"
plain(s::AbstractString) = occursin(PLAIN, strip(s)) ? String(strip(s)) :
  error("Words here are plain text: no quotes, backslashes, braces or line breaks, and at most 80 characters.")
plain(x) = error("Words here are text, like \"Kitchen\", and not $(repr(x)).")

"The words of the property `name` that a choice `choices` takes"
choice(choices, value, name) = begin
  word = value isa Union{AbstractString,Symbol} ? lowercase(strip(String(value))) : nothing
  word in choices || error("The $name is one of $(join(choices, ", ")), and not $(repr(value)).")
  word
end

"`value` as the property `name` takes it, when it takes `what`: see `PROPERTIES`"
taken(what, value, name) =
  what === :length ? millimetres(value, name) :
  what === :turn ? finite(value, "turn") :
  what === :flag ? (value isa Bool ? value : error("The $name is true or false, and not $(repr(value)).")) :
  what === :words ? plain(value) :
  choice(what, value, name)

"""
The code of a parameter with the value `x`: a number as it is, which is
millimetres for a length, a length like \"4.5m\" as it's written, true or
false, other words in quotes, or a list of those
"""
param_code(x::Bool) = x ? "true" : "false"
param_code(x::Real) = figures(finite(x, "value"))
param_code(x::AbstractString) = occursin(LENGTH_TEXT, strip(x)) ? String(strip(x)) : "\"$(plain(x))\""
param_code(x::Union{AbstractVector,Tuple}) = "[" * join(map(param_code, collect(x)), ", ") * "]"
param_code(x) = error("A parameter's value is a number, a length like \"4.5m\", true or false, words, or a list of those, and not $(repr(x)).")

# --- the parts of a plan ---

"Each part of the plan `r`, with its kind"
parts_of(r::PlanResult) = Tuple{Symbol,Any}[
  [(:room, p) for p in r.rooms];
  [(Symbol(p.kind), p) for p in r.openings];
  [(:furniture, p) for p in r.furniture];
  [(:wall, p) for p in r.walls]]

"The kinds `kinds` in words: a room or a piece of furniture"
kind_words(kinds) = kinds == KINDS ? "part" : join((KIND_WORDS[k] for k in kinds), ", ", " or ")

"""
The kind of the part with the id `id` in the plan `r`, and the part: one of
the kinds `kinds`, or `kind` when it's given. An error says why there's none,
or that more than one part has the id.
"""
part_of(r::PlanResult, id::AbstractString; kind=nothing, kinds=KINDS) = begin
  want = if kind === nothing
    kinds
  else
    k = kind isa Union{Symbol,AbstractString} ? Symbol(lowercase(strip(String(kind)))) : nothing
    k in kinds || error("The kind is one of $(join((repr(k) for k in kinds), ", ")), and not $(repr(kind)).")
    (k,)
  end
  found = [(k, p) for (k, p) in parts_of(r) if k in want && p.id == id]
  length(found) == 1 && return found[1]
  length(found) > 1 &&
    error("More than one part has the id $id: a $(join((KIND_WORDS[k] for (k, _) in found), " and a ")). Say which with `kind`, like kind=:$(found[end][1]).")
  # The user may call a room by its name, which isn't always its id
  named = :room in want ? [p for p in r.rooms if lowercase(p.label) == lowercase(strip(id))] : RoomInfo[]
  hint = isempty(named) ? "" : " The room called $(named[1].label) has the id $(named[1].id)."
  ids = [p.id for (k, p) in parts_of(r) if k in want]
  list = isempty(ids) ? "" : length(ids) <= 40 ? " Its ids are $(join(ids, ", "))." :
    " rooms(shown), openings(shown), furniture(shown) and walls(shown) list them."
  error("The plan has no $(kind_words(want)) with the id $id.$hint$list")
end

"How many other parts the line of code that makes the part `p` makes, as a `for` loop or `walls from rooms` does"
others_made(r::PlanResult, p) =
  p.span_end > p.span_start ? count(((_, q),) -> q.id != p.id && q.span_start == p.span_start && q.span_end == p.span_end, parts_of(r)) : 0

"What the change of the part `id` did to the parts that the same line of code makes"
shared_words(r::PlanResult, p, id, did="changed with it") = (n = others_made(r, p);
  n == 0 ? "" : " The line of code that makes $id makes $(count_words(n, "other part", "other parts")) too, and they $did.")

"The type of the door or window `p`, as the Properties panel names it: a door with none is hinged, and a window with none is fixed"
type_of(p::OpeningInfo) = !isempty(p.opening_kind) ? p.opening_kind : p.kind == "door" ? "hinged" : p.kind == "window" ? "fixed" : ""

"The line of a part in `rooms`, `openings`, `furniture` or `walls`"
line_of(p::RoomInfo) = (id = p.id, label = p.label, x = r1(p.x), y = r1(p.y), width = r1(p.w), depth = r1(p.h),
  height = p.height > 0 ? r1(p.height) : nothing, area = r2(p.area_m2), net_area = r2(p.net_area_m2),
  doors = p.doors, windows = p.windows, adjacent = p.adjacent, line = p.line)
line_of(p::OpeningInfo) = (id = p.id, kind = Symbol(p.kind), type = type_of(p), x = r1(p.x), y = r1(p.y), width = r1(p.width),
  sill = r1(p.sill), head = r1(p.head), swing = p.swing, hinge = p.hinge, slide = p.slide, exterior = p.exterior,
  rooms = p.room_or_between, placed = p.relation, line = p.line)
line_of(p::FurnitureInfo) = (id = p.id, kind = p.category, room = p.room, x = r1(p.x), y = r1(p.y), width = r1(p.w), depth = r1(p.h),
  rotate = r1(p.rotate), anchor = p.anchor, flush = p.flush, mirror = p.mirror, line = p.line)
line_of(p::WallInfo) = (id = p.id, category = p.category, thickness = r1(p.thickness), height = p.height > 0 ? r1(p.height) : nothing,
  status = p.status, from_rooms = p.from_rooms, exterior = p.from_rooms ? r1(p.exterior_thickness) : nothing,
  partition = p.from_rooms ? r1(p.partition_thickness) : nothing, closed = p.closed,
  points = [(r1(a), r1(b)) for (a, b) in p.points], line = p.line)

"The value of the property `name` of the part `p`, as `property!` names it"
value_of(p::Union{RoomInfo,FurnitureInfo}, name) = name === :width ? p.w : name === :depth ? p.h : getfield(p, name)
value_of(p::OpeningInfo, name) = name === :type ? type_of(p) : getfield(p, name)
value_of(p::WallInfo, name) = name === :exterior ? p.exterior_thickness : name === :partition ? p.partition_thickness : getfield(p, name)

"How the value `x` of a property that takes `what` reads: 3600 mm, 90°, \"Kitchen\" or true"
worded(x, what) = what === :length ? "$(written(x)) mm" : what === :turn ? "$(written(x))°" : x isa AbstractString ? repr(x) : string(x)

"The kind of the properties of the part `p` of the kind `kind`: see `PROPERTIES`"
property_kind(kind::Symbol, p) = kind === :wall && p.from_rooms ? :shell : kind

"The name of the property `name` as the Properties panel's code knows it"
panel_name(name::Symbol) = name === :type ? :opening_kind : name

# --- drawing, and waiting for it ---

"Why ArchLang can't draw the plan, in words, or nothing when it can"
cant_compile(v::ArchView) = begin
  runtime, compiler = env_status(v)
  runtime || return "Ladder can't find Node.js or Bun, which run ArchLang's compiler."
  compiler || return "ArchLang's compiler isn't installed. The user installs it with the command Install ArchLang Compiler."
  nothing
end

"How many errors and warnings ArchLang found in the plan `r`"
counts(r::PlanResult) = (count(d -> d.severity === :error, r.diagnostics), count(d -> d.severity === :warning, r.diagnostics))

"""
Wait, on the code's thread, until ArchLang has drawn the plan's code. With
`model`, wait for the 3D model too. The main thread takes the answers
meanwhile, and draws.
"""
settle(v::ArchView; model::Bool=false) = begin
  here = Threads.threadid() == 1
  from = time()
  while on_main(() -> waiting!(v, here, model))
    time() - from > LIMIT && error("ArchLang didn't finish drawing the plan in $LIMIT seconds.")
    sleep(0.03)
  end
  nothing
end

"""
Take the answers that have come for `v`, or ask the window to draw a frame,
which takes them, and say whether more are still to come. Code on the main
thread, or a plan that no window shows, takes them itself.
"""
waiting!(v::ArchView, here::Bool, model::Bool) = begin
  e = host_editor(v)
  L = LADDER[]
  if here || window_of(something(e, v)) === nothing
    v.block_mode && L !== nothing ? L.block_tick!(v) : tick!(v, e)
  else
    redraw_in!(something(e, v), 0.001)
  end
  v.compiling || v.pending_compile_at > 0.0 ||
    model && cant_compile(v) === nothing &&
      (v.glb_loading || v.result !== nothing && v.result.ok && v.glb_hash != glb_key(v) && isempty(v.glb_error))
end

"The plan that the window shows: the last one that ArchLang drew from the code. An error says why there's none."
drawn(v::ArchView) = begin
  r = active_result(v)
  r !== nothing && r.ok && return r
  why = cant_compile(v)
  why === nothing || error(why)
  isempty(strip(v.source)) && error("The plan has no code yet.")
  error("ArchLang hasn't drawn the plan" * (isempty(v.error_msg) ? "." : ": $(v.error_msg)") * " checks(shown) says more.")
end

"""
The plan that ArchLang drew from the code of `v` as it is now, which has the
places of its parts in the code. An error says why there's none.
"""
fresh(v::ArchView) = begin
  why = cant_compile(v)
  why === nothing || error(why)
  r = v.result
  r !== nothing && r.ok && r.source_hash == source_hash_hex(compiled(v)[1]) && return r
  isempty(strip(v.source)) && error("The plan has no code yet.")
  error("ArchLang can't draw the plan's code as it is now" * (isempty(v.error_msg) ? "." : ": $(v.error_msg)") *
        " So Ladder can't find its parts in the code. checks(shown) says more. Fix the code, or take the last change back with undo!(shown).")
end

"Give `f` the plan that the window shows, when ArchLang has drawn the code"
reading(f, v::ArchView) = (settle(v); on_main(() -> f(drawn(v))))

"What ArchLang says of the plan after a change that `did` says, or that `did` says of the new plan"
outcome(v::ArchView, did) = on_main() do
  r = v.result
  said = did isa AbstractString ? did : r !== nothing && r.ok ? (try did(r) catch; "Changed the plan." end) : "Changed the plan."
  why = cant_compile(v)
  why === nothing || return "$said But ArchLang can't draw it: $why"
  if r === nothing || !r.ok
    return "$said But ArchLang couldn't draw the plan" * (isempty(v.error_msg) ? "" : ": $(v.error_msg)") *
           ". The window shows the last plan that it drew. undo!(shown) takes the change back."
  end
  errs, warns = counts(r)
  "$said ArchLang drew the plan with $(count_words(errs, "error", "errors")) and $(count_words(warns, "warning", "warnings"))." *
    (errs + warns > 0 ? " checks(shown) lists them." : "")
end

"""
Put `new`, the plan's code with a change, in the window. With `commit`, it's a
change that ⌘Z takes back, which a plan in a page writes in the page. Without,
the window shows it and ArchLang draws it, and the next change with `commit`
takes it in. Call it on the main thread.
"""
edit!(v::ArchView, new; commit::Bool=true) = begin
  new === nothing && error("Ladder couldn't find the place to change in the plan's code.")
  apply_canvas_source!(v, new; commit=commit)
end

"Show the code `was` again, after a change that failed before it was taken in"
put_back!(v::ArchView, was) = begin
  v.source == was || apply_canvas_source!(v, was; commit=false)
  v.preview_dirty = false
  v
end

"""
Change the plan's code with each of `steps` in turn, as one change that ⌘Z
takes back, and give what ArchLang says of the plan after it. A step is given
the code and gives the new code. ArchLang draws the code after each step, so
the next step finds each part where it is now. When a step fails, the code
goes back to what it was.
"""
change!(v::ArchView, did, steps...) = begin
  settle(v)
  was = on_main(() -> v.source)
  try
    for (i, step) in enumerate(steps)
      last = i == length(steps)
      on_main(() -> edit!(v, step(v.source); commit=last))
      last || settle(v)
    end
  catch
    on_main(() -> put_back!(v, was))
    rethrow()
  end
  settle(v)
  outcome(v, did)
end

"Change the property `name` of the part `id` of the plan's code `src` to `value`, as the Properties panel does"
edited_part(v::ArchView, src, id, name::Symbol, value; kind=nothing, kinds=KINDS) = begin
  r = fresh(v)
  k, _ = part_of(r, id; kind=kind, kinds=kinds)
  apply_property_edit(src, r, k, id, panel_name(name), value)
end

# --- what an agent calls ---

Calls.plan(v::ArchView) = reading(v) do r
  errs, warns = counts(r)
  (title = r.title, area = r2(r.total_area_m2), net_area = r2(r.net_area_m2), rooms = length(r.rooms),
   doors = r.door_count, windows = r.window_count, openings = count(p -> p.kind == "opening", r.openings),
   furniture = length(r.furniture), walls = length(r.walls), parameters = length(plan_params(v.source)),
   errors = errs, warnings = warns, saved = !edited(v), view = VIEW_WORDS[v.mode], home = v.block_mode ? :page : :file)
end

Calls.rooms(v::ArchView) = reading(r -> [line_of(p) for p in r.rooms], v)
Calls.openings(v::ArchView) = reading(r -> [line_of(p) for p in r.openings], v)
Calls.furniture(v::ArchView) = reading(r -> [line_of(p) for p in r.furniture], v)
Calls.walls(v::ArchView) = reading(r -> [line_of(p) for p in r.walls], v)

Calls.checks(v::ArchView) = (settle(v); on_main() do
  problem(words) = (severity = :error, code = "", message = words, line = 0, column = 0, hint = "", fix = "")
  why = cant_compile(v)
  why === nothing || return [problem(why)]
  r = v.result
  r === nothing && return NamedTuple[]
  out = NamedTuple[(severity = d.severity, code = d.code, message = d.message, line = d.line, column = d.col, hint = d.hint, fix = d.fix)
                   for d in r.diagnostics]
  !r.ok && !isempty(v.error_msg) && !any(d -> d.message == v.error_msg, r.diagnostics) && push!(out, problem(v.error_msg))
  out
end)

Calls.parameters(v::ArchView) = on_main() do
  notes = Dict(n.name => n for n in v.from_page)
  [(name = p.name, code = p.code, from_page = haskey(notes, p.name) ? notes[p.name].shown : nothing,
    why = haskey(notes, p.name) ? notes[p.name].why : "") for p in plan_params(v.source)]
end

Calls.selected(v::ArchView) = on_main() do
  k, id = v.canvas.selected_kind, v.canvas.selected_id
  k === nothing || k === :none || isempty(id) ? nothing : (kind = k, id = id)
end

Calls.source(v::ArchView) = on_main(() -> v.source)

"The parameter whose name is all of the code of the side `side` of the size of the part `p` in the code `src`, like `living_width`, or nothing"
side_param(src::String, p, side::Symbol) = begin
  spans = size_spans(src, p.span_start, p.span_end)
  spans === nothing && return nothing
  code = strip(text_at(src, spans[side === :width ? 1 : 2]))
  i = findfirst(q -> q.name == code, plan_params(src))
  i === nothing ? nothing : plan_params(src)[i]
end

"""
The code `src` with the side `side` of the part `id` made `mm`. A side that's
a parameter, like `size living_width x 4m`, changes as the parameter, in the
unit that it had, and `through` gets its name. Any other side changes as the
Properties panel changes it. A side that's `mm` long already stays as it is.
"""
sized!(through, v::ArchView, src, id, side::Symbol, mm) = begin
  r = fresh(v)
  k, p = part_of(r, id; kinds=(:room, :furniture))
  # A side that stays as long keeps its code
  abs((side === :width ? p.w : p.h) - mm) < 0.5 && return src
  q = side_param(src, p, side)
  q === nothing && return apply_property_edit(src, r, k, id, side, mm)
  haskey(v.given, q.name) &&
    error("The $side of $id is the parameter $(q.name), and the page gives it its value, from a sum or a row of a sheet with the same name. " *
          "Change that value in the page's file, and the plan follows it.")
  was = parse_dim_mm(q.code)
  push!(through, q.name)
  set_param(src, q, format_dim(mm, was === nothing ? "mm" : was[2]))
end

Calls.size!(v::ArchView, id::AbstractString, width, depth) = begin
  w, d = millimetres(width, "width"), millimetres(depth, "depth")
  (w > 0 && d > 0) || error("A width and a depth are more than 0 mm.")
  through = String[]
  did(r) = begin
    _, p = part_of(r, id; kinds=(:room, :furniture))
    names = unique(through)
    params = isempty(names) ? "" : " $(length(names) == 1 ? "Its parameter" : "Its parameters") $(join(names, " and ")) changed with it."
    "$id is now $(written(p.w)) × $(written(p.h)) mm." * params * shared_words(r, p, id)
  end
  change!(v, did, src -> sized!(through, v, src, id, :width, w), src -> sized!(through, v, src, id, :depth, d))
end

Calls.property!(v::ArchView, id::AbstractString, name, value; kind=nothing) = begin
  name isa Union{Symbol,AbstractString} || error("A property's name is a word, like :width or \"swing\", and not $(repr(name)).")
  prop = Symbol(lowercase(strip(String(name))))
  settle(v)
  what = on_main() do
    k, p = part_of(fresh(v), id; kind=kind)
    ps = PROPERTIES[property_kind(k, p)]
    haskey(ps, prop) && return ps[prop]
    k === :wall && p.from_rooms &&
      error("$id is a wall that `walls from rooms` makes. Its properties are exterior and partition: the thickness of all such outer walls, and of all such inner walls.")
    error("$(PART_WORDS[k]) has no property called $prop here. Its properties are $(join(keys(ps), ", ")).")
  end
  x = taken(what, value, String(prop))
  did(r) = ((_, p) = part_of(r, id; kind=kind); "$id's $prop is now $(worded(value_of(p, prop), what))." * shared_words(r, p, id))
  change!(v, did, src -> edited_part(v, src, id, prop, x; kind=kind))
end

Calls.remove!(v::ArchView, id::AbstractString; kind=nothing) = begin
  settle(v)
  did = on_main() do
    r = fresh(v)
    _, p = part_of(r, id; kind=kind)
    "Took $id out of the plan." * shared_words(r, p, id, "went with it")
  end
  change!(v, did, src -> edited_part(v, src, id, :delete, nothing; kind=kind))
end

Calls.set!(v::ArchView, name::AbstractString, value) = begin
  code = param_code(value)
  change!(v, "Set the parameter $name to $code.", src -> begin
    ps = plan_params(src)
    i = findfirst(p -> p.name == name, ps)
    i === nothing && error("The plan has no parameter called $name." *
                           (isempty(ps) ? " A parameter is a `let` of the plan, like `let living_width = 7m`." :
                                          " Its parameters are $(join((p.name for p in ps), ", ")).") *
                           " Add one by changing the plan's code.")
    haskey(v.given, name) && error("The page gives $name its value, from a sum or a row of a sheet with the same name. " *
                                   "Change that value in the page's file, and the plan follows it.")
    set_param(src, ps[i], code)
  end)
end

Calls.select!(v::ArchView, id::AbstractString=""; kind=nothing) = begin
  settle(v)
  on_main() do
    if isempty(id)
      select_object!(v, nothing, "")
    else
      k, _ = part_of(drawn(v), id; kind=kind)
      select_object!(v, k, id)
    end
    e = host_editor(v)
    window_of(something(e, v)) === nothing || redraw_in!(something(e, v), 0.001)
    isempty(id) ? "Nothing is selected now." : "Selected $id. The Properties panel shows it."
  end
end

Calls.finish!(v::ArchView) = begin
  settle(v)
  src = on_main() do
    why = cant_compile(v)
    why === nothing || error(why)
    isempty(strip(v.source)) && error("The plan has no code yet.")
    v.source
  end
  # ArchLang's compiler works on the code's thread, and the window draws meanwhile
  res = finish_sync(src)
  new = v.block_mode ? String(rstrip(res.source, '\n')) : res.source
  (res.changed && new != src) || return "ArchLang found nothing to add: each room it knows has its furniture, and the plan has its sheet."
  on_main() do
    v.source == src || error("The plan changed while ArchLang finished it. Call finish!(shown) again.")
    edit!(v, new)
  end
  settle(v)
  outcome(v, "ArchLang made $(count_words(res.changes_count, "change", "changes")): furniture for each room that had none, and the sheet's statements that the plan lacked, like its paper, scale and title.")
end

Calls.see!(v::ArchView, view::AbstractString) = begin
  mode = get(VIEWS, lowercase(strip(view)), nothing)
  mode === nothing && error("A view is \"2d\" or \"3d\".")
  on_main() do
    set_mode!(v, mode)
    e = host_editor(v)
    window_of(something(e, v)) === nothing || redraw_in!(something(e, v), 0.001)
  end
  settle(v; model=mode === :plan3d)
  on_main() do
    mode === :plan3d && !isempty(v.glb_error) && return "The window shows the 3D view, but ArchLang couldn't make the 3D model: $(v.glb_error)"
    "The window shows the $(VIEW_WORDS[mode]) now."
  end
end

"Take back the last change, or do it again: `which` is :undo or :redo"
back!(v::ArchView, which::Symbol, did::AbstractString) = begin
  on_main() do
    (which === :undo ? can_undo(v) : can_redo(v)) || error(which === :undo ? "There's no change to take back." : "There's no change to do again.")
    w = window_of(v)
    v.block_mode && w === nothing && error("Ladder takes back a change to a page only while a window shows the page.")
    step!(v, w, which)
  end
  settle(v)
  outcome(v, did)
end

Calls.undo!(v::ArchView) = back!(v, :undo, "Took the last change back.")
Calls.redo!(v::ArchView) = back!(v, :redo, "Did the change again.")

Calls.save!(v::ArchView) = on_main() do
  v.block_mode && (save_arch!(v); return "Saved the page.")
  save_file!(v)
  "Saved $(basename(v.path))."
end

Calls.reload!(v::ArchView) = begin
  on_main() do
    v.block_mode && error("This plan is a block in a page, and it changes when the page's file changes. There's no file of its own to read again.")
    edited(v) && error("The window has changes to the plan that aren't saved, which reading the file would lose. Ask the user to save them first.")
    reload_file!(v)
  end
  settle(v)
  outcome(v, "Read $(basename(v.path)) again.")
end

"The parts of ArchLang's skill, by their names in skill/, like SKILL.md and spec.md"
topics() = sort!([f for f in readdir(SKILL) if endswith(f, ".md") && f != "README.md"])

"""
The name in skill/ of the part that `topic` names: \"\" or \"archlang\" for
SKILL.md, \"spec\" for the whole language, or a task skill by its name, like
\"edit-plan\" or \"archlang-edit-plan\"
"""
topic_file(topic::AbstractString) = begin
  t = foldl((s, p) -> replace(s, p), (r"^\./" => "", r"^skills/" => "", r"/skill\.md$" => "", r"\.md$" => "", r"\.llm$" => "", r"^archlang-" => "");
            init=lowercase(strip(topic)))
  t in ("", "skill", "archlang") && return "SKILL.md"
  for f in topics()
    lowercase(first(splitext(f))) == t && return f
  end
  tasks = ["archlang-" * first(splitext(f)) for f in topics() if !(f in ("SKILL.md", "spec.md"))]
  error("ArchLang's skill has no part called $topic. Its parts are \"spec\", the whole language, and its task skills, $(join(tasks, ", ")).")
end

"What a part of the skill says first, of how the skill works in Ladder"
ladder_note() = begin
  cli = isfile(CLI) ?
    "Ladder's copy of the CLI is `$CLI`, and the skill's examples, like examples/bungalow.arch, are in `$(joinpath(PACKAGE, "examples"))`." :
    "Ladder's copy of ArchLang isn't installed yet. The user installs it with the command Install ArchLang Compiler."
  """
  [In Ladder: Ladder draws the plan itself, with its own copy of ArchLang, so this skill's `npx` and `npm` \
  aren't needed for that. `checks(shown)` gives the compiler's errors and what `archlang lint` finds, \
  `finish!(shown)` does what `archlang finish` does, and `look()` shows the plan. Change the plan as \
  `guide(shown)` says. `reference(shown, "spec")` gives the whole language, which `archlang spec` prints, \
  and a task skill, like archlang-edit-plan, is a name that `reference(shown, name)` takes. For the CLI's \
  other commands, like `validate --strict`, `describe`, `impact` and `score`, run Ladder's copy of the CLI on the plan's file with \
  your own shell, after the user saves the window's changes. A plan in a page has no file of its own, so \
  write `source(shown)` to a .arch file first. $cli]

  """
end

Calls.reference(v::ArchView, topic::AbstractString="") = begin
  file = topic_file(topic)
  text = read(joinpath(SKILL, file), String)
  file == "spec.md" ? text : ladder_note() * replace(text, r"\A---\n.*?\n---\n"s => "")
end

# --- what the plan says of itself ---

"What a property takes, in words, for `about`"
takes_words(name, what) = what isa Tuple ? "$name ($(join(what, ", ")))" :
  what === :length ? "$name (a length)" : what === :turn ? "$name (degrees)" : what === :flag ? "$name (true or false)" : "$name (words)"

"The properties of each kind of part, in words, for `about`"
properties_words() = join(("- $(PART_WORDS[k]): " * join((takes_words(n, w) for (n, w) in pairs(PROPERTIES[k])), ", ")
                           for k in (:room, :door, :window, :opening, :furniture, :wall, :shell)), "\n")

"What the plan is and how an agent works with it: with `TOOLS` it's what `guide(shown)` says"
about(v::ArchView) = """
  The window shows a floor plan: ArchLang code, which ArchLang's compiler draws as a dimensioned plan in 2D, or as a 3D model. \
  Ladder draws the code itself. The window holds the code, with the user's changes that aren't saved.

  Read and change the plan with the functions below, through the julia tool. \
  Each function whose name ends in ! changes the code in the window, as the Properties panel does, waits for ArchLang to draw it, and says whether it drew. \
  The user sees the change at once and takes it back with ⌘Z. \
  A length is a number of millimetres, like 4500, or text like "4.5m", "450cm" or "4500mm". A place is in millimetres too, with x to the right and y down. \
  A part is named by its id, like kitchen or door_1: rooms(shown), openings(shown), furniture(shown) and walls(shown) list them. \
  When one line of the code makes more than one part, as a `for` loop or `walls from rooms` does, a change to one of them changes the line, and so each of them. \
  After a change, call `look()` and read the picture to check what the user sees.

  `property!(shown, id, name, value)` changes these properties:
  $(properties_words())

  To add parts, or to make any other change, change the ArchLang code itself. `source(shown)` gives it. \
  For a plan in a file of its own, change the file with your own tools, and then call `reload!(shown)`. \
  For a plan in a page, change its archlang block in the page's file. \
  When `status(shown)` says that the plan has changes that aren't saved, ask the user to save them before you change the file.

  `reference(shown)` gives ArchLang's own skill for agents: how a plan is written and checked. \
  `reference(shown, "spec")` gives the whole language on one page. Read it before you write code for the plan, and don't make up statements or clauses that it doesn't have."""

"What the plan shows now, in words, for the agent with each message"
status(v::ArchView) = on_main() do
  home = v.block_mode ? "an archlang block of the page" : "its file, $(basename(v.path))"
  r = active_result(v)
  title = r === nothing || isempty(r.title) ? "" : " \"$(r.title)\""
  lines = String["The window shows the floor plan$title in $home, as its $(VIEW_WORDS[v.mode])."]
  why = cant_compile(v)
  if why !== nothing
    push!(lines, why)
  elseif isempty(strip(v.source))
    push!(lines, "The plan has no code yet.")
  elseif v.compiling || v.pending_compile_at > 0.0
    push!(lines, "ArchLang is drawing it.")
  elseif v.result !== nothing && !v.result.ok
    push!(lines, "ArchLang can't draw its code" * (isempty(v.error_msg) ? "." : ": $(v.error_msg)") *
                 (v.last_good === nothing ? "" : " The window shows the last plan that it drew."))
  end
  if r !== nothing && r.ok
    errs, warns = counts(r)
    push!(lines, "It has $(count_words(length(r.rooms), "room", "rooms")) with $(r2(r.total_area_m2)) m² in all, " *
                 "$(count_words(r.door_count, "door", "doors")), $(count_words(r.window_count, "window", "windows")), " *
                 "$(count_words(errs, "error", "errors")) and $(count_words(warns, "warning", "warnings")).")
  end
  k, id = v.canvas.selected_kind, v.canvas.selected_id
  k === nothing || k === :none || isempty(id) || push!(lines, "The $(get(KIND_WORDS, k, string(k))) $id is selected.")
  edited(v) && push!(lines, "It has changes that aren't saved.")
  join(lines, " ")
end

"Each function that the plan offers an agent, as Ladder's `Tool` takes it: the function, how it's called, and what it does"
const TOOLS = (
  (Calls.plan, "plan(shown)", "The plan's title, its area and net area in m², counts of its rooms, doors, windows, openings, furniture, walls, parameters, errors and warnings, whether it's saved, and its view."),
  (Calls.rooms, "rooms(shown)", "Each room: id, label, x, y, width and depth in mm, height or nothing, area and net_area in m², how many doors and windows it has, the rooms next to it, and its line in the code."),
  (Calls.openings, "openings(shown)", "Each door, window and opening: id, kind, type, x, y, width, sill and head in mm, swing, hinge and slide, whether it's on an outer wall, the rooms it joins, where it's placed, and its line."),
  (Calls.furniture, "furniture(shown)", "Each piece of furniture: id, kind, room, x, y, width and depth in mm, rotate in degrees, anchor, flush, mirror, and its line."),
  (Calls.walls, "walls(shown)", "Each wall: id, category, thickness, height, status, whether `walls from rooms` makes it and that statement's exterior and partition thicknesses, its points in mm, and its line."),
  (Calls.checks, "checks(shown)", "What ArchLang says is wrong: each problem's severity, code, words, line and column in the code, hint, and fix."),
  (Calls.parameters, "parameters(shown)", "The plan's parameters, its `let`s: each has its name and code, `from_page`, the page's value of it or nothing, and `why`, why the plan doesn't take that value, or \"\" when it does."),
  (Calls.selected, "selected(shown)", "What the user has selected in the window: its kind and id, or nothing."),
  (Calls.source, "source(shown)", "The plan's ArchLang code, as the window has it now."),
  (Calls.size!, "size!(shown, id, width, depth)", "Make a room or a piece of furniture width × depth. Each side goes to the nearest 10 mm, and is at least 600 mm for a room and 100 mm for furniture."),
  (Calls.property!, "property!(shown, id, name, value; kind=nothing)", "Change a property of a part, as the Properties panel does: see the list above. The panel keeps a length within its limits, like 500 mm to 4 m for a door's width, so read what it says the property is now. `kind`, like :wall, says which part has the id when more than one does."),
  (Calls.remove!, "remove!(shown, id; kind=nothing)", "Take the line of code that makes a part out of the plan."),
  (Calls.set!, "set!(shown, name, value)", "Give a parameter a number, a length like \"4.5m\", true or false, or words. When the page gives the parameter its value, change that value in the page's file instead."),
  (Calls.select!, "select!(shown, id=\"\"; kind=nothing)", "Select a part in the window, so the user sees which it is and its Properties panel opens. \"\" selects nothing."),
  (Calls.finish!, "finish!(shown)", "Let ArchLang furnish each room that has no furniture, and add the sheet's statements that the plan lacks, like its paper, scale and title."),
  (Calls.see!, "see!(shown, view)", "Show the \"2d\" plan or the \"3d\" model, for the next look()."),
  (Calls.undo!, "undo!(shown)", "Take back the last change, as ⌘Z does. In a page, that's the page's last change."),
  (Calls.redo!, "redo!(shown)", "Do again the change that was taken back."),
  (Calls.save!, "save!(shown)", "Write the plan to its file, or save its page. Only when the user asks."),
  (Calls.reload!, "reload!(shown)", "Read the plan's file again, after you changed it with your own tools. It won't while the window has changes that aren't saved."),
  (Calls.reference, "reference(shown, topic=\"\")", "ArchLang's own skill for agents, \"spec\" for the whole language, or a task skill, like \"edit-plan\". It's long, so give it a name and read parts of it."))
