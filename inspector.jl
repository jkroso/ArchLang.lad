@use "github.com/jkroso/Prospects.jl" @def
@use "github.com/jkroso/MiniFB.jl" KeyPress KeyRelease Keys onkey
@use "github.com/jkroso/UI.jl" Box Column Row Scroll Text TextInput SemanticUI GrowType Alignment WrapMode width height padding background border radius px describe handled focus onblur window_of ishovered cursor reuse! click_starts! click_ends!
@use Colors: @colorant_str, RGBA
@use "./model" RoomInfo WallInfo OpeningInfo FurnitureInfo PlanResult
@use "./source_edit" parse_dim_mm can_resize_room rewrite_room_dimension can_resize_furniture rewrite_furniture_dimension set_clause_value remove_clause set_statement_flag set_door_kind set_window_kind set_room_label delete_statement
@use "./canvas" format_dim_human
@use "./host" palette dark_theme sans_font ui_label

const GROW = GrowType.Grow
const CLEAR = RGBA(0.0, 0.0, 0.0, 0.0)
const INSPECTOR_W = 268px

const WINDOW_KIND_OPTIONS = (
  ("", "Fixed"),
  ("casement", "Casement"),
  ("tilt", "Tilt"),
  ("tilt_turn", "Tilt-Turn"),
  ("sliding", "Sliding"),
)

const DOOR_KIND_OPTIONS = (
  ("hinged", "Hinged"),
  ("sliding", "Sliding"),
  ("barn", "Barn"),
  ("bifold", "Bifold"),
  ("pocket", "Pocket"),
  ("double", "Double"),
  ("glazed_sliding", "Glazed"),
)

const SWING_OPTIONS = (("inward", "Inward"), ("outward", "Outward"))
const SIDE_OPTIONS = (("left", "Left"), ("right", "Right"))
const ROTATE_OPTIONS = ((0, "0°"), (90, "90°"), (180, "180°"), (270, "270°"))
const STATUS_OPTIONS = (("existing", "Existing"), ("new", "New"), ("demolish", "Demolish"))

const ANCHOR_VALUES = (
  "top-left", "top", "top-right",
  "left", "center", "right",
  "bottom-left", "bottom", "bottom-right",
)

const ANCHOR_GRID = (
  (("top-left", "↖"), ("top", "↑"), ("top-right", "↗")),
  (("left", "←"), ("center", "·"), ("right", "→")),
  (("bottom-left", "↙"), ("bottom", "↓"), ("bottom-right", "↘")),
)

fixed_w(w) = width(preferred=w, grow=GrowType.None)

humanize_label(s::AbstractString) = begin
  t = strip(replace(String(s), '_' => ' ', '-' => ' '))
  isempty(t) ? "" : uppercasefirst(t)
end

to_mm(v::Real) = (v isa Bool || !isfinite(Float64(v))) ? nothing : Float64(v)
to_mm(v::AbstractString) = begin
  parsed = parse_dim_mm(v)
  parsed === nothing ? nothing : parsed[1]
end
to_mm(::Any) = nothing

# --- Pure selection lookup & source editing ----------------------------------------------

"Find the selected `RoomInfo`, `OpeningInfo`, `FurnitureInfo`, or `WallInfo` in `res`, or `nothing`."
find_selected_object(res::Union{Nothing,PlanResult}, kind::Union{Nothing,Symbol}, id::AbstractString) = begin
  (res === nothing || kind === nothing || kind === :none || isempty(id)) && return nothing
  if kind === :room
    for r in res.rooms
      r.id == id && return r
    end
  elseif kind in (:window, :door, :opening)
    for o in res.openings
      o.id == id && return o
    end
  elseif kind === :furniture
    for f in res.furniture
      f.id == id && return f
    end
  elseif kind === :wall
    for w in res.walls
      w.id == id && return w
    end
  end
  nothing
end

"Apply a single property edit `(prop, value)` to the selected object in `source`, returning updated source or `nothing`."
apply_property_edit(source::AbstractString, res::PlanResult, kind::Symbol, id::AbstractString, prop::Symbol, value) = begin
  obj = find_selected_object(res, kind, id)
  obj === nothing && return nothing

  if prop === :delete
    return delete_statement(source, obj.span_start, obj.span_end)
  end

  if kind === :window && obj isa OpeningInfo
    if prop === :width
      mm = to_mm(value); mm === nothing && return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "width", string(round(Int, clamp(mm, 300.0, 6000.0))))
    elseif prop === :sill
      mm = to_mm(value); mm === nothing && return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "sill", string(round(Int, clamp(mm, 0.0, 2400.0))))
    elseif prop === :head
      mm = to_mm(value); mm === nothing && return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "head", string(round(Int, clamp(mm, 600.0, 3500.0))))
    elseif prop === :opening_kind
      return set_window_kind(source, obj.span_start, obj.span_end, String(value))
    elseif prop === :hinge
      val = lowercase(strip(String(value)))
      (val == "left" || val == "right") || return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "hinge", val)
    end
  elseif kind === :door && obj isa OpeningInfo
    if prop === :width
      mm = to_mm(value); mm === nothing && return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "width", string(round(Int, clamp(mm, 500.0, 4000.0))))
    elseif prop === :head
      mm = to_mm(value); mm === nothing && return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "head", string(round(Int, clamp(mm, 1500.0, 3500.0))))
    elseif prop === :opening_kind
      return set_door_kind(source, obj.span_start, obj.span_end, String(value))
    elseif prop === :swing
      val = lowercase(strip(String(value)))
      val in ("inward", "outward", "in", "out") || return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "swing", val)
    elseif prop === :hinge
      val = lowercase(strip(String(value)))
      (val == "left" || val == "right") || return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "hinge", val)
    elseif prop === :slide
      val = lowercase(strip(String(value)))
      (val == "left" || val == "right") || return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "slide", val)
    end
  elseif kind === :opening && obj isa OpeningInfo
    if prop === :width
      mm = to_mm(value); mm === nothing && return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "width", string(round(Int, clamp(mm, 400.0, 6000.0))))
    elseif prop === :head
      mm = to_mm(value); mm === nothing && return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "head", string(round(Int, clamp(mm, 1500.0, 3500.0))))
    end
  elseif kind === :room && obj isa RoomInfo
    if prop === :label
      return set_room_label(source, obj, String(value))
    elseif prop === :width
      mm = to_mm(value); mm === nothing && return nothing
      return rewrite_room_dimension(source, obj, :w, mm; fine=true)
    elseif prop === :depth
      mm = to_mm(value); mm === nothing && return nothing
      return rewrite_room_dimension(source, obj, :h, mm; fine=true)
    elseif prop === :height
      mm = to_mm(value); mm === nothing && return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "height", string(round(Int, clamp(mm, 1800.0, 8000.0))))
    end
  elseif kind === :furniture && obj isa FurnitureInfo
    if prop === :width
      mm = to_mm(value); mm === nothing && return nothing
      return rewrite_furniture_dimension(source, obj, :w, mm; fine=true)
    elseif prop === :depth
      mm = to_mm(value); mm === nothing && return nothing
      return rewrite_furniture_dimension(source, obj, :h, mm; fine=true)
    elseif prop === :rotate
      deg = value isa Real && !(value isa Bool) ? round(Int, Float64(value)) : tryparse(Int, strip(String(value)))
      deg === nothing && return nothing
      deg = mod(deg, 360)
      return deg == 0 ?
        remove_clause(source, obj.span_start, obj.span_end, "rotate"; has_value=true) :
        set_clause_value(source, obj.span_start, obj.span_end, "rotate", string(deg))
    elseif prop === :anchor
      val = lowercase(strip(String(value)))
      val in ANCHOR_VALUES || return nothing
      return set_clause_value(source, obj.span_start, obj.span_end, "anchor", val)
    elseif prop === :flush
      return set_statement_flag(source, obj.span_start, obj.span_end, "flush", Bool(value))
    elseif prop === :mirror
      return set_statement_flag(source, obj.span_start, obj.span_end, "mirror", Bool(value))
    end
  elseif kind === :wall && obj isa WallInfo
    if obj.from_rooms
      if prop === :exterior
        mm = to_mm(value); mm === nothing && return nothing
        return set_clause_value(source, obj.span_start, obj.span_end, "exterior", string(round(Int, clamp(mm, 80.0, 600.0))))
      elseif prop === :partition
        mm = to_mm(value); mm === nothing && return nothing
        return set_clause_value(source, obj.span_start, obj.span_end, "partition", string(round(Int, clamp(mm, 50.0, 400.0))))
      end
    else
      if prop === :thickness
        mm = to_mm(value); mm === nothing && return nothing
        return set_clause_value(source, obj.span_start, obj.span_end, "thickness", string(round(Int, clamp(mm, 50.0, 800.0))))
      elseif prop === :height
        mm = to_mm(value); mm === nothing && return nothing
        return set_clause_value(source, obj.span_start, obj.span_end, "height", string(round(Int, clamp(mm, 500.0, 8000.0))))
      elseif prop === :status
        val = lowercase(strip(String(value)))
        val in ("existing", "new", "demolish") || return nothing
        return set_clause_value(source, obj.span_start, obj.span_end, "status", val)
      end
    end
  end

  nothing
end

# --- Interactive inspector controls ------------------------------------------------------

@def mutable struct PropButton <: SemanticUI
  host::Any = nothing
  on_act::Any = nothing
  action::Any = :none
  words::String = ""
  on::Bool = false
  off::Bool = false
  danger::Bool = false
  compact::Bool = false
  grow_w::Bool = false
end

describe(b::PropButton) = begin
  pal = palette()
  fg = b.off ? pal.faint :
       b.danger ? (ishovered(b) ? pal.bg : pal.removed) :
       b.on ? pal.bg :
       pal.ink
  bg = b.off ? CLEAR :
       b.danger ? (ishovered(b) ? pal.removed : RGBA(pal.removed, dark_theme() ? 0.16 : 0.10)) :
       b.on ? pal.accent :
       ishovered(b) ? pal.hover :
       pal.chip
  bd = b.off ? pal.line :
       b.danger ? RGBA(pal.removed, 0.35) :
       b.on ? pal.accent :
       pal.chip_line
  w_attr = b.grow_w ? width(grow=GROW) : b.compact ? fixed_w(24px) : width()
  pad_x = b.compact ? 0px : 7px
  Box(w_attr, height(24px), padding(pad_x, 0px), radius(5px), Alignment.Center, justify=Alignment.Center,
      background(bg), border(1px, :solid, bd),
      ui_label(b.words, b.compact ? 12px : 11px; color=fg, weight=(b.on || b.danger) ? "Semibold" : ""))
end

prop_button_cancels_field(action) =
  action === :close_properties || (action isa Tuple && length(action) >= 2 && action[1] === :prop)

cursor(b::PropButton) = b.off ? :arrow : :hand
onkey(b::PropButton, ev::KeyPress{Keys.mouse_left}) = begin
  if !b.off && ev.window !== nothing && b.host !== nothing
    foc = ev.window.focus
    if foc !== nothing && foc !== b.host
      p = foc.parent
      if p isa PropField && prop_button_cancels_field(b.action)
        p.cancelled = true
        p.input.text = p.value_text
        p.input.anchor = 0
        p.input.cursor = 0
      end
      focus(b.host)
    end
  end
  click_starts!(b, ev)
  handled
end
onkey(b::PropButton, ev::KeyRelease{Keys.mouse_left}) = click_ends!(b, ev) do
  (!b.off && b.on_act !== nothing) && b.on_act(b.action)
  handled
end

@def mutable struct PropField <: SemanticUI
  host::Any = nothing
  on_commit::Any = nothing
  prop::Symbol = :none
  value_text::String = ""
  numeric::Bool = true
  suffix::String = ""
  placeholder::String = ""
  cancelled::Bool = false
  committed::Bool = false
  committed_text::Union{Nothing,String} = nothing
  input::TextInput = TextInput(
    placeholder = "",
    font_size = 12px,
    look = (_, txt) -> Row(width(grow=GROW), height(grow=GROW), Alignment.Center, clip=true, txt),
  )
end

commit_prop_field!(f::PropField) = begin
  txt = strip(f.input.text)
  if f.numeric
    mm = to_mm(txt)
    prev_mm = to_mm(f.value_text)
    if mm === nothing || txt == strip(f.value_text) || (prev_mm !== nothing && round(Int, mm) == round(Int, prev_mm))
      f.input.text = f.value_text
      f.input.anchor = 0
      f.input.cursor = 0
      return nothing
    end
    f.on_commit !== nothing && f.on_commit((:prop, f.prop, mm))
  else
    if txt == strip(f.value_text)
      f.input.text = f.value_text
      f.input.anchor = 0
      f.input.cursor = 0
      return nothing
    end
    f.on_commit !== nothing && f.on_commit((:prop, f.prop, String(txt)))
  end
  nothing
end

describe(f::PropField) = begin
  pal = palette()
  f.input.parent === nothing && setfield!(f.input, :parent, f)
  f.input.font_family = sans_font()
  f.input.color = pal.ink
  f.input.placeholder = f.placeholder
  w = window_of(f.input)
  is_foc = (w !== nothing && w.focus === f.input)
  if !is_foc && f.input.text != f.value_text
    f.input.text = f.value_text
    f.input.anchor = 0
    f.input.cursor = 0
  end
  bd = is_foc ? pal.accent : ishovered(f.input) ? pal.marker : pal.chip_line
  Row(width(grow=GROW), height(24px), padding(6px, 0px), child_gap=4px, Alignment.Center,
      radius(5px), background(pal.bg), border(1px, :solid, bd),
      Box(width(grow=GROW), height(grow=GROW), f.input),
      (isempty(f.suffix) ? () : (ui_label(f.suffix, 10px; color=pal.dim),))...)
end

onblur(f::PropField, from) = begin
  from === f.input || return nothing
  already = f.cancelled || f.committed || (f.committed_text !== nothing && strip(f.input.text) == f.committed_text)
  already || commit_prop_field!(f)
  f.cancelled = false
  f.committed = false
  f.committed_text = nothing
  handled
end

onkey(f::PropField, ::KeyPress{Keys.enter}) = begin
  f.committed = true
  commit_prop_field!(f)
  w = window_of(f)
  (w !== nothing && f.host !== nothing) && focus(f.host)
  f.committed = false
  f.cancelled = false
  f.committed_text = nothing
  handled
end

onkey(f::PropField, ::KeyPress{Keys.escape}) = begin
  f.cancelled = true
  f.input.text = f.value_text
  f.input.anchor = 0
  f.input.cursor = 0
  w = window_of(f)
  (w !== nothing && f.host !== nothing) && focus(f.host)
  f.cancelled = false
  f.committed = false
  f.committed_text = nothing
  handled
end

onkey(f::PropField, ev::KeyPress{K}) where K = begin
  K == Keys.tab && return nothing
  (K == Keys.mouse_left || K == Keys.mouse_right || K == Keys.mouse_middle) && return nothing
  w = ev.window
  mod_held = w !== nothing && ((Keys.cmd in w.keys) || (Keys.ctrl in w.keys))
  if mod_held
    if K == Keys.s
      commit_prop_field!(f)
      f.committed_text = String(strip(f.input.text))
    end
    return nothing
  end
  handled
end

# --- Builder helpers ---------------------------------------------------------------------

prop_btn!(part_fn, host, on_act, key, action; words="", on=false, off=false, danger=false, compact=false, grow_w=false) = begin
  b = part_fn(() -> PropButton(), (:pbtn, key))
  b.host = host
  b.on_act = on_act
  b.action = action
  b.words = words
  b.on = on
  b.off = off
  b.danger = danger
  b.compact = compact
  b.grow_w = grow_w
  b
end

prop_field!(part_fn, host, on_act, key, prop::Symbol, val_text::AbstractString;
            numeric::Bool=true, suffix::AbstractString="", placeholder::AbstractString="") = begin
  f = part_fn(() -> PropField(), (:pfield, key))
  f.input.parent === nothing && setfield!(f.input, :parent, f)
  f.host = host
  f.on_commit = on_act
  f.prop = prop
  f.value_text = String(val_text)
  f.numeric = numeric
  f.suffix = String(suffix)
  f.placeholder = String(placeholder)
  f
end

section_label(text::AbstractString) =
  ui_label(uppercase(String(text)), 10px; color=palette().dim, weight="Semibold")

stepper_row(part_fn, host, on_act, obj_key, label_text::AbstractString, prop::Symbol,
            val_mm::Real, step_mm::Real, min_mm::Real, max_mm::Real; editable::Bool=true) = begin
  pal = palette()
  cur = round(Int, Float64(val_mm))
  if !editable
    return Row(width(grow=GROW), child_gap=6px, Alignment.Center,
      Box(fixed_w(72px), ui_label(label_text, 11px; color=pal.dim)),
      ui_label(format_dim_human(cur), 12px; color=pal.ink, weight="Semibold"))
  end
  dec_v = max(Float64(min_mm), Float64(cur) - Float64(step_mm))
  inc_v = min(Float64(max_mm), Float64(cur) + Float64(step_mm))
  Row(width(grow=GROW), child_gap=4px, Alignment.Center,
    Box(fixed_w(64px), ui_label(label_text, 11px; color=pal.dim)),
    prop_btn!(part_fn, host, on_act, (obj_key, prop, :dec), (:prop, prop, dec_v);
              words="−", compact=true, off=(cur <= min_mm)),
    prop_field!(part_fn, host, on_act, (obj_key, prop), prop, string(cur); numeric=true, suffix="mm"),
    prop_btn!(part_fn, host, on_act, (obj_key, prop, :inc), (:prop, prop, inc_v);
              words="+", compact=true, off=(cur >= max_mm)))
end

pill_group(part_fn, host, on_act, obj_key, label_text::AbstractString, prop::Symbol,
           current, options; per_row::Int=3) = begin
  rows = Any[section_label(label_text)]
  n = length(options)
  i = 1
  while i <= n
    stop = min(n, i + per_row - 1)
    btns = Any[]
    for j in i:stop
      val, lbl = options[j]
      active = (val == current)
      push!(btns, prop_btn!(part_fn, host, on_act, (obj_key, prop, val), (:prop, prop, val);
                            words=lbl, on=active, grow_w=true))
    end
    push!(rows, Row(width(grow=GROW), child_gap=4px, Alignment.Center, btns...))
    i = stop + 1
  end
  Column(width(grow=GROW), child_gap=4px, Alignment.Start, rows...)
end

info_line(label_text::AbstractString, val_text::AbstractString) = begin
  pal = palette()
  Row(width(grow=GROW), child_gap=6px, Alignment.Center,
    Box(fixed_w(64px), ui_label(label_text, 11px; color=pal.dim)),
    Box(width(grow=GROW), clip=true, ui_label(val_text, 11px; color=pal.ink)))
end

object_header_info(kind::Symbol, obj) = begin
  if kind === :window
    ("Window", obj.id)
  elseif kind === :door
    ("Door", obj.id)
  elseif kind === :opening
    ("Opening", obj.id)
  elseif kind === :room
    name = isempty(obj.label) ? obj.id : obj.label
    ("Room · $(name)", obj.id)
  elseif kind === :furniture
    name = humanize_label(isempty(obj.category) ? obj.id : obj.category)
    (name, obj.id)
  elseif kind === :wall
    cat = uppercasefirst(isempty(obj.category) ? "wall" : obj.category)
    ("$(cat) wall", obj.id)
  else
    ("Properties", "")
  end
end

# --- Main Properties drawer builder ------------------------------------------------------

"Build the live Properties inspector drawer for `(kind, id)` inside `ArchView`."
build_properties_drawer(host, source::AbstractString, res::Union{Nothing,PlanResult},
                        kind::Union{Nothing,Symbol}, id::AbstractString, on_act, part_fn;
                        errored::Bool=(host !== nothing && hasproperty(host, :result) && host.result !== nothing && !host.result.ok)) = begin
  pal = palette()
  obj = find_selected_object(res, kind, id)
  scroll = part_fn(() -> Scroll(width(grow=GROW), height(grow=GROW)), (:drawer_scroll, :properties))

  title, sub_id = obj === nothing ? ("Properties", "") : object_header_info(kind, obj)
  header = Row(width(grow=GROW), height(32px), padding(10px, 0px), child_gap=6px, Alignment.Center,
               border(1px, :solid, pal.line)[:bottom],
               Box(width(grow=GROW), clip=true, ui_label(title, 12px; color=pal.ink, weight="Semibold")),
               prop_btn!(part_fn, host, on_act, :close_props, :close_properties; words="×", compact=true))

  notice = errored ? (
    Row(width(grow=GROW), padding(10px, 5px), Alignment.Center,
        background(dark_theme() ? RGBA(0.32, 0.24, 0.08, 0.9) : colorant"rgb(254,249,231)"),
        border(1px, :solid, pal.line)[:bottom],
        Text("Fix syntax errors to edit properties", size=11px, family=sans_font(),
             color=dark_theme() ? colorant"rgb(251,191,36)" : colorant"rgb(146,64,14)",
             wrap=WrapMode.words)),
  ) : ()

  if obj === nothing
    empty_body = Column(width(grow=GROW), padding(12px, 12px), child_gap=6px, Alignment.Start,
      Text("Select a room, wall, door, window, or furniture item to edit its properties.",
           size=11px, family=sans_font(), color=pal.dim, wrap=WrapMode.words))
    return Column(fixed_w(INSPECTOR_W), height(grow=GROW), Alignment.Start, background(pal.panel),
                  border(1px, :solid, pal.line)[:left],
                  header,
                  notice...,
                  reuse!(scroll, empty_body))
  end

  obj_key = (kind, id)
  sections = Any[]

  if !isempty(sub_id)
    push!(sections, info_line("ID", sub_id))
  end

  if kind === :window && obj isa OpeningInfo
    cur_kind = isempty(obj.opening_kind) || obj.opening_kind == "fixed" ? "" : obj.opening_kind
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Width", :width, obj.width, 100, 300, 6000))
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Sill", :sill, obj.sill, 100, 0, 2400))
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Head", :head, obj.head > 0 ? obj.head : 2100, 100, 600, 3500))
    push!(sections, pill_group(part_fn, host, on_act, obj_key, "Style", :opening_kind, cur_kind, WINDOW_KIND_OPTIONS; per_row=3))
    if cur_kind in ("casement", "tilt_turn")
      cur_hinge = isempty(obj.hinge) ? "left" : lowercase(obj.hinge)
      push!(sections, pill_group(part_fn, host, on_act, obj_key, "Hinge", :hinge, cur_hinge, SIDE_OPTIONS; per_row=2))
    end
    isempty(obj.relation) || push!(sections, info_line("Wall", obj.relation))

  elseif kind === :door && obj isa OpeningInfo
    cur_kind = isempty(obj.opening_kind) ? "hinged" : obj.opening_kind
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Width", :width, obj.width, 50, 500, 4000))
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Head", :head, obj.head > 0 ? obj.head : 2100, 100, 1500, 3500))
    push!(sections, pill_group(part_fn, host, on_act, obj_key, "Type", :opening_kind, cur_kind, DOOR_KIND_OPTIONS; per_row=3))
    if cur_kind in ("hinged", "double")
      cur_swing = obj.swing == "out" ? "outward" : obj.swing == "in" ? "inward" : isempty(obj.swing) ? "inward" : obj.swing
      push!(sections, pill_group(part_fn, host, on_act, obj_key, "Swing", :swing, cur_swing, SWING_OPTIONS; per_row=2))
    end
    if cur_kind == "hinged"
      cur_hinge = isempty(obj.hinge) ? "left" : lowercase(obj.hinge)
      push!(sections, pill_group(part_fn, host, on_act, obj_key, "Hinge", :hinge, cur_hinge, SIDE_OPTIONS; per_row=2))
    elseif cur_kind in ("sliding", "pocket", "glazed_sliding", "barn", "bifold")
      cur_slide = isempty(obj.slide) ? "right" : lowercase(obj.slide)
      push!(sections, pill_group(part_fn, host, on_act, obj_key, "Slide", :slide, cur_slide, SIDE_OPTIONS; per_row=2))
    end
    isempty(obj.relation) || push!(sections, info_line("Placement", obj.relation))

  elseif kind === :opening && obj isa OpeningInfo
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Width", :width, obj.width, 100, 400, 6000))
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Head", :head, obj.head > 0 ? obj.head : 2100, 100, 1500, 3500))
    isempty(obj.relation) || push!(sections, info_line("Placement", obj.relation))

  elseif kind === :room && obj isa RoomInfo
    can_sz = can_resize_room(source, obj)
    push!(sections, Row(width(grow=GROW), child_gap=4px, Alignment.Center,
      Box(fixed_w(64px), ui_label("Label", 11px; color=pal.dim)),
      prop_field!(part_fn, host, on_act, (obj_key, :label), :label, obj.label; numeric=false, placeholder="Room name")))
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Width", :width, obj.w, 100, 600, 50_000; editable=can_sz))
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Depth", :depth, obj.h, 100, 600, 50_000; editable=can_sz))
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Height", :height, obj.height > 0 ? obj.height : 2800, 100, 1800, 8000))
    push!(sections, info_line("Area", "$(round(obj.area_m2; digits=1)) m² · $(obj.doors)d · $(obj.windows)w"))

  elseif kind === :furniture && obj isa FurnitureInfo
    can_sz = can_resize_furniture(source, obj)
    isempty(obj.room) || push!(sections, info_line("Room", obj.room))
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Width", :width, obj.w, 50, 100, 10_000; editable=can_sz))
    push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Depth", :depth, obj.h, 50, 100, 10_000; editable=can_sz))
    cur_rot = mod(round(Int, obj.rotate), 360)
    push!(sections, pill_group(part_fn, host, on_act, obj_key, "Rotate", :rotate, cur_rot, ROTATE_OPTIONS; per_row=4))
    cur_anchor = lowercase(strip(obj.anchor))
    anchor_rows = Any[section_label("Anchor")]
    for grid_row in ANCHOR_GRID
      push!(anchor_rows, Row(width(grow=GROW), child_gap=4px, Alignment.Center,
        [prop_btn!(part_fn, host, on_act, (obj_key, :anchor, val), (:prop, :anchor, val);
                   words=sym, on=(cur_anchor == val), grow_w=true) for (val, sym) in grid_row]...))
    end
    push!(sections, Column(width(grow=GROW), child_gap=4px, Alignment.Start, anchor_rows...))
    can_flush = !isempty(cur_anchor) && cur_anchor != "center"
    push!(sections, Column(width(grow=GROW), child_gap=4px, Alignment.Start,
      section_label("Options"),
      Row(width(grow=GROW), child_gap=6px, Alignment.Center,
        prop_btn!(part_fn, host, on_act, (obj_key, :flush), (:prop, :flush, !obj.flush);
                  words="Flush", on=obj.flush, off=!can_flush, grow_w=true),
        prop_btn!(part_fn, host, on_act, (obj_key, :mirror), (:prop, :mirror, !obj.mirror);
                  words="Mirror", on=obj.mirror, grow_w=true))))

  elseif kind === :wall && obj isa WallInfo
    if obj.from_rooms
      ext_mm = obj.exterior_thickness > 0 ? obj.exterior_thickness : obj.thickness
      part_mm = obj.partition_thickness > 0 ? obj.partition_thickness : 100.0
      push!(sections, info_line("Source", "Auto from rooms"))
      push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Exterior", :exterior, ext_mm, 20, 80, 600))
      push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Partition", :partition, part_mm, 10, 50, 400))
    else
      push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Thick", :thickness, obj.thickness, 10, 50, 800))
      push!(sections, stepper_row(part_fn, host, on_act, obj_key, "Height", :height, obj.height > 0 ? obj.height : 2800, 100, 500, 8000))
      cur_status = isempty(obj.status) ? "existing" : lowercase(obj.status)
      push!(sections, pill_group(part_fn, host, on_act, obj_key, "Status", :status, cur_status, STATUS_OPTIONS; per_row=3))
    end
  end

  footer_btns = Any[]
  if obj.line > 0
    push!(footer_btns, prop_btn!(part_fn, host, on_act, (obj_key, :jump_line), (:jump_line, obj.line);
                                 words="Edit L$(obj.line)", grow_w=true))
  end
  if obj.span_end > obj.span_start
    del_words = (kind === :wall && obj isa WallInfo && obj.from_rooms) ? "Delete All Walls" : "Delete"
    push!(footer_btns, prop_btn!(part_fn, host, on_act, (obj_key, :delete), (:prop, :delete, nothing);
                                 words=del_words, danger=true, grow_w=true))
  end

  footer = isempty(footer_btns) ? () : (
    Row(width(grow=GROW), padding(10px, 8px), child_gap=6px, Alignment.Center,
        border(1px, :solid, pal.line)[:top],
        footer_btns...),
  )

  Column(fixed_w(INSPECTOR_W), height(grow=GROW), Alignment.Start, background(pal.panel),
         border(1px, :solid, pal.line)[:left],
         header,
         notice...,
         reuse!(scroll, Column(width(grow=GROW), padding(10px, 10px), child_gap=10px, Alignment.Start, sections...)),
         footer...)
end

export INSPECTOR_W, PropButton, PropField, commit_prop_field!, find_selected_object, apply_property_edit, build_properties_drawer
