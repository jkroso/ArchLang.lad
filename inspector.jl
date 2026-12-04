@use "github.com/jkroso/Prospects.jl" @def
@use "github.com/jkroso/MiniFB.jl" KeyPress KeyRelease MouseMove Keys onkey onmouse
@use "github.com/jkroso/UI.jl" Box Column Row Scroll Text TextInput Icon SemanticUI GrowType Alignment WrapMode width height padding background border radius px describe handled focus onblur window_of ishovered cursor click_starts! click_ends!
@use Colors: @colorant_str, RGBA
@use "./model" RoomInfo WallInfo OpeningInfo FurnitureInfo PlanResult
@use "./source_edit" parse_dim_mm snap_mm statement_header_end can_resize_room rewrite_room_dimension can_resize_furniture rewrite_furniture_dimension set_clause_value remove_clause set_statement_flag set_door_kind set_window_kind set_room_label delete_statement splice_bytes
@use "./canvas" format_dim_human
@use "./host" palette dark_theme sans_font ui_label code_input input_code set_input_code!
@use "./panels" faded mixed panel_colour panel_look icon_look word_look menu! menu_width show_tip!
@use "./lengths" workspace Typed read_length set_length length_code size_spans keep_code figures one_length text_at kept_codes comment_of

const GROW = GrowType.Grow
const CLEAR = RGBA(0.0, 0.0, 0.0, 0.0)
const INSPECTOR_W = 268px
"How wide the names at the left of the panel's rows are"
const LABEL_W = 70px
"How tall a field of the panel is"
const FIELD_H = 28px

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

"""
The word of the clause of the length `prop` of a part of the kind `kind`,
like "width", or `:w` or `:h` for a side of its `size`. Nothing for a `prop`
that isn't a length.
"""
length_key(kind::Symbol, prop::Symbol, obj) =
  kind in (:window, :door, :opening) ? (prop in (:width, :sill, :head) ? string(prop) : nothing) :
  kind === :room ? (prop === :width ? :w : prop === :depth ? :h : prop === :height ? "height" : nothing) :
  kind === :furniture ? (prop === :width ? :w : prop === :depth ? :h : nothing) :
  kind === :wall ? (obj isa WallInfo && obj.from_rooms ? (prop in (:exterior, :partition) ? string(prop) : nothing) :
                    prop in (:thickness, :height) ? string(prop) : nothing) :
  nothing

"`source` with the length `prop` of `obj` made the number `mm`, which the clause `key` says, and its comment keeping no code for it"
number_length(source, obj, key, prop, mm) =
  set_length(source, obj.span_start, obj.span_end, key, prop, Typed(figures(round(Int, mm)), nothing, Float64(mm)))

"""
`source` with the side `axis` of the size of `obj` made `mm`, to 10 mm, and
at least `least`. A size of plain numbers keeps its units, as `4.6m`.
"""
sized(source, obj, axis, prop, mm, least) = begin
  src = String(source)
  out = obj isa RoomInfo ? rewrite_room_dimension(src, obj, axis, mm; fine=true) : rewrite_furniture_dimension(src, obj, axis, mm; fine=true)
  out === nothing && return number_length(src, obj, axis, prop, snap_mm(mm; fine=true, min_mm=least))
  stop = statement_header_end(codeunits(out), obj.span_start, obj.span_end + ncodeunits(out) - ncodeunits(src))
  keep_code(out, stop, prop, nothing, "")
end

"""
`src` with the two sides of the `size` of the statement from `start0` to
`end0` swapped, as a part's room on the plan is when it turns a quarter, and
the code that the line's comment keeps for each side going with it. `src`
when the statement has no size.
"""
turned_size(src::String, start0::Int, end0::Int) = begin
  spans = size_spans(src, start0, end0)
  spans === nothing && return src
  (w0, w1), (h0, h1) = spans
  out = splice_bytes(src, w0, h1, text_at(src, (h0, h1)) * text_at(src, (w1, h0)) * text_at(src, (w0, w1)))
  stop = statement_header_end(codeunits(out), start0, end0)
  _, codes = kept_codes(comment_of(out, stop))
  kept(name) = (i = findfirst(p -> p.first == name, codes); i === nothing ? (nothing, "") : codes[i].second)
  (wc, wt), (dc, dt) = kept("width"), kept("depth")
  out = keep_code(out, stop, :width, dc, dt)
  keep_code(out, stop, :depth, wc, wt)
end

"Apply a single property edit `(prop, value)` to the selected object in `source`, returning updated source or `nothing`."
apply_property_edit(source::AbstractString, res::PlanResult, kind::Symbol, id::AbstractString, prop::Symbol, value) = begin
  obj = find_selected_object(res, kind, id)
  obj === nothing && return nothing

  if prop === :delete
    return delete_statement(source, obj.span_start, obj.span_end)
  end

  # A length typed in a field goes in as it is: see lengths.jl
  key = length_key(kind, prop, obj)
  key !== nothing && value isa Typed && return set_length(source, obj.span_start, obj.span_end, key, prop, value)

  if kind === :window && obj isa OpeningInfo
    if prop === :width
      mm = to_mm(value); mm === nothing && return nothing
      return number_length(source, obj, "width", :width, clamp(mm, 300.0, 6000.0))
    elseif prop === :sill
      mm = to_mm(value); mm === nothing && return nothing
      return number_length(source, obj, "sill", :sill, clamp(mm, 0.0, 2400.0))
    elseif prop === :head
      mm = to_mm(value); mm === nothing && return nothing
      return number_length(source, obj, "head", :head, clamp(mm, 600.0, 3500.0))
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
      return number_length(source, obj, "width", :width, clamp(mm, 500.0, 4000.0))
    elseif prop === :head
      mm = to_mm(value); mm === nothing && return nothing
      return number_length(source, obj, "head", :head, clamp(mm, 1500.0, 3500.0))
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
      return number_length(source, obj, "width", :width, clamp(mm, 400.0, 6000.0))
    elseif prop === :head
      mm = to_mm(value); mm === nothing && return nothing
      return number_length(source, obj, "head", :head, clamp(mm, 1500.0, 3500.0))
    end
  elseif kind === :room && obj isa RoomInfo
    if prop === :label
      return set_room_label(source, obj, String(value))
    elseif prop === :width
      mm = to_mm(value); mm === nothing && return nothing
      return sized(source, obj, :w, :width, mm, 600.0)
    elseif prop === :depth
      mm = to_mm(value); mm === nothing && return nothing
      return sized(source, obj, :h, :depth, mm, 600.0)
    elseif prop === :height
      mm = to_mm(value); mm === nothing && return nothing
      return number_length(source, obj, "height", :height, clamp(mm, 1800.0, 8000.0))
    end
  elseif kind === :furniture && obj isa FurnitureInfo
    if prop === :width
      mm = to_mm(value); mm === nothing && return nothing
      return sized(source, obj, :w, :width, mm, 100.0)
    elseif prop === :depth
      mm = to_mm(value); mm === nothing && return nothing
      return sized(source, obj, :h, :depth, mm, 100.0)
    elseif prop === :rotate
      deg = value isa Real && !(value isa Bool) ? round(Int, Float64(value)) : tryparse(Int, strip(String(value)))
      deg === nothing && return nothing
      deg = mod(deg, 360)
      was = round(Int, obj.rotate)
      deg == mod(was, 360) && return String(source)
      # Always `rotate 0` and never no clause: with none, ArchLang turns a part
      # against a wall to face the room, as it turns a toilet at the bottom to 180°
      out = set_clause_value(source, obj.span_start, obj.span_end, "rotate", string(deg))
      out === nothing && return nothing
      # A quarter turn swaps the sides of the size, which is the part's room on the
      # plan, as ArchLang does for a part with no size
      quarter = mod(was, 90) == 0 && isodd(div(mod(deg - was, 360), 90))
      return quarter ? turned_size(out, obj.span_start, obj.span_end + ncodeunits(out) - ncodeunits(source)) : out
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
        return number_length(source, obj, "exterior", :exterior, clamp(mm, 80.0, 600.0))
      elseif prop === :partition
        mm = to_mm(value); mm === nothing && return nothing
        return number_length(source, obj, "partition", :partition, clamp(mm, 50.0, 400.0))
      end
    else
      if prop === :thickness
        mm = to_mm(value); mm === nothing && return nothing
        return number_length(source, obj, "thickness", :thickness, clamp(mm, 50.0, 800.0))
      elseif prop === :height
        mm = to_mm(value); mm === nothing && return nothing
        return number_length(source, obj, "height", :height, clamp(mm, 500.0, 8000.0))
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
  compact::Bool = false   # only its icon, as the heading's buttons
  icon::String = ""       # the icon of a compact button, or "" for the icon of its words
  tip::String = ""        # what it does, in a tooltip while the mouse is over it
  grow_w::Bool = false
  tick::Bool = false      # a box to tick, with its words at its right
  cell::Bool = false      # a cell of a grid of choices, like the anchor's
end

"How a field of the panel looks: `on` while it has the keyboard"
field_look(on=false, hovered=false) = begin
  pal = palette()
  (height(FIELD_H), radius(5px), border(1px, :solid, on ? pal.accent : hovered ? mixed(pal.line, pal.ink, 0.25) : pal.line),
   background(mixed(panel_colour(pal), RGBA(0, 0, 0, 1), dark_theme() ? 0.2 : 0.03)))
end

describe(b::PropButton) = begin
  pal = palette()
  hovered = ishovered(b) && !b.off
  if b.tick
    box = Box(width(15px), height(15px), radius(3.5px), Alignment.Center, justify=Alignment.Center,
              background(b.on ? pal.accent : CLEAR), border(1.5px, :solid, b.on ? pal.accent : hovered ? pal.ink : pal.dim),
      (b.on ? (Icon("check-lg", size=10px, color=pal.bg),) : ())...)
    return Row(height(24px), child_gap=7px, Alignment.Center, box,
               Box(ui_label(b.words, 12px; color=b.off ? faded(pal.dim, 0.6) : pal.ink)))
  end
  if b.compact
    icon = !isempty(b.icon) ? b.icon : b.words == "−" ? "dash" : b.words == "+" ? "plus" : b.words == "×" ? "x-lg" : ""
    ink = b.off ? faded(pal.dim, 0.5) : b.danger && hovered ? pal.removed : pal.dim
    return Box(width(22px), height(FIELD_H), radius(5px), Alignment.Center, justify=Alignment.Center,
               background(hovered ? pal.hover : CLEAR),
      isempty(icon) ? ui_label(b.words, 12px; color=ink) : Icon(icon, size=14px, color=ink))
  end
  if b.cell
    return Row(width(grow=GROW), height(26px), radius(5px), Alignment.Center, justify=Alignment.Center,
               background(b.on ? faded(pal.accent, 0.18) : hovered ? pal.hover : CLEAR),
               border(1px, :solid, b.on ? pal.accent : faded(pal.line, 0.8)),
      Box(ui_label(b.words, 12px; color=b.on ? pal.accent : pal.ink, weight=b.on ? "Semibold" : "")))
  end
  word_look(b.words; hovered=hovered, danger=b.danger, strong=b.on, off=b.off, grow=b.grow_w)
end

"While a field of the panel has text typed in it, a click elsewhere in the panel throws that text away, so two changes don't race"
cancel_field!(host, window) = begin
  (window === nothing || host === nothing) && return nothing
  foc = window.focus
  if foc !== nothing && foc !== host
    p = prop_field_of(foc)
    if p isa PropField
      p.cancelled = true
      reset_text!(p)
    end
    focus(host)
  end
  nothing
end

prop_button_cancels_field(action) =
  action === :close_properties || (action isa Tuple && length(action) >= 2 && action[1] === :prop)

cursor(b::PropButton) = b.off ? :arrow : :hand
onmouse(b::PropButton, e::MouseMove) = (show_tip!(e.window, b, b.tip); handled)
onkey(b::PropButton, ev::KeyPress{Keys.mouse_left}) = begin
  if !b.off && ev.window !== nothing && b.host !== nothing
    foc = ev.window.focus
    if foc !== nothing && foc !== b.host
      p = prop_field_of(foc)
      if p isa PropField && prop_button_cancels_field(b.action)
        p.cancelled = true
        reset_text!(p)
      end
      focus(b.host)
    end
  end
  click_starts!(b, ev)
  handled
end

"""
A field that shows one of `options`, pairs of a value and its name, and lists
them all in a menu when it's clicked, as SolidCraft's choices do
"""
@def mutable struct PropChoice <: SemanticUI
  host::Any = nothing
  on_act::Any = nothing
  prop::Symbol = :none
  options::Vector{Any} = Any[]
  current::Any = nothing
end

describe(c::PropChoice) = begin
  pal = palette()
  i = findfirst(o -> o[1] == c.current, c.options)
  Row(width(grow=GROW), field_look(false, ishovered(c))..., padding(9px, 0px), child_gap=6px, Alignment.Center,
    Box(width(grow=GROW), Alignment.Start, clip_x=true, ui_label(i === nothing ? "" : c.options[i][2], 12px; color=pal.ink)),
    Icon("chevron-down", size=10px, color=pal.dim))
end

cursor(::PropChoice) = :hand
onkey(c::PropChoice, ev::KeyPress{Keys.mouse_left}) = (cancel_field!(c.host, ev.window); click_starts!(c, ev); handled)
onkey(c::PropChoice, ev::KeyRelease{Keys.mouse_left}) = click_ends!(c, ev) do
  w = ev.window
  w === nothing && return handled
  now = something(findfirst(o -> o[1] == c.current, c.options), 0)
  menu!(w, ["" => String(o[2]) for o in c.options], i -> (c.on_act === nothing || c.on_act((:prop, c.prop, c.options[i][1])); nothing);
        anchor=c, wide=menu_width(c, 120px), now=now)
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
  code::Bool = false       # it holds Julia code for a length: see lengths.jl
  hint::String = ""        # what it says at its right while it hasn't the keyboard, in place of `suffix`
  wrong::String = ""       # what's wrong with the text `wrong_text`, which was typed and not taken
  wrong_text::String = ""
  input::TextInput = TextInput(
    placeholder = "",
    font_size = 12px,
    look = (_, txt) -> Row(width(grow=GROW), height(grow=GROW), Alignment.Center, clip=true, txt),
  )
  code_box::Any = nothing  # Ladder's own field of Julia code, in place of `input`, for a length when Ladder shows the plan
end

"What the field `f` is typed in: Ladder's field of code for a length, or else its TextInput"
entry(f::PropField) = f.code_box === nothing ? f.input : f.code_box

"The text in the field `f`"
typed_text(f::PropField) = f.code_box === nothing ? f.input.text : input_code(f.code_box)

"Put `text` in the field `f`, with nothing selected"
put_text!(f::PropField, text::AbstractString) = begin
  f.code_box === nothing || return (set_input_code!(f.code_box, text); f)
  f.input.text = text
  f.input.anchor = 0
  f.input.cursor = 0
  f
end

"True for the node `n` when the field `f` has the keyboard while `n` has it: Ladder's field of code has an editor inside it"
is_entry(f::PropField, n) = n === f.input || (f.code_box !== nothing && (n === f.code_box || n === f.code_box.sub))

"The field of the panel that `n` is part of, or nothing"
prop_field_of(n) = begin
  for _ in 1:3
    (n === nothing || !hasproperty(n, :parent)) && return nothing
    n = n.parent
    n isa PropField && return n
  end
  nothing
end

"""
Give the part what's typed in the field `f`. It's false when it isn't taken,
as code that isn't a length, and then the field says why.
"""
commit_prop_field!(f::PropField) = begin
  txt = strip(typed_text(f))
  if f.code
    f.wrong = ""
    txt == strip(f.value_text) && (reset_text!(f); return true)
    typed = read_length(txt)
    typed isa AbstractString && (f.wrong = typed; f.wrong_text = String(typed_text(f)); return false)
    f.on_commit !== nothing && f.on_commit((:prop, f.prop, typed))
  elseif f.numeric
    mm = to_mm(txt)
    prev_mm = to_mm(f.value_text)
    if mm === nothing || txt == strip(f.value_text) || (prev_mm !== nothing && round(Int, mm) == round(Int, prev_mm))
      reset_text!(f)
      return nothing
    end
    f.on_commit !== nothing && f.on_commit((:prop, f.prop, mm))
  else
    if txt == strip(f.value_text)
      reset_text!(f)
      return nothing
    end
    f.on_commit !== nothing && f.on_commit((:prop, f.prop, String(txt)))
  end
  true
end

reset_text!(f::PropField) = put_text!(f, f.value_text)

describe(f::PropField) = begin
  pal = palette()
  f.input.parent === nothing && setfield!(f.input, :parent, f)
  f.input.font_family = sans_font()
  f.input.color = pal.ink
  f.input.placeholder = f.placeholder
  w = window_of(f)
  is_foc = w !== nothing && is_entry(f, w.focus)
  !is_foc && typed_text(f) != f.value_text && reset_text!(f)
  hint = f.code ? (is_foc && typed_text(f) != f.value_text ? "" : f.hint) : f.suffix
  hint_box = isempty(hint) ? () : (Box(ui_label(hint, 11px; color=pal.dim)),)
  look = field_look(is_foc, ishovered(entry(f)))
  # Ladder's field of code is as tall as its text, which goes on to more lines when it's longer than the field
  field = f.code_box === nothing ?
    Row(width(grow=GROW), look..., padding(0px, 8px, 0px, 9px), child_gap=4px, Alignment.Center,
        Box(width(grow=GROW), height(grow=GROW), f.input), hint_box...) :
    Row(width(grow=GROW), height(min=FIELD_H), look[2:end]..., padding(4px, 8px, 4px, 9px), child_gap=4px, Alignment.Center,
        f.code_box, hint_box...)
  # What's wrong with what was typed shows under it, until it's changed
  (isempty(f.wrong) || typed_text(f) != f.wrong_text) && return field
  Column(width(grow=GROW), child_gap=4px, Alignment.Start, field,
    Text(f.wrong, size=11px, family=sans_font(), color=pal.removed, wrap=WrapMode.words))
end

onblur(f::PropField, from) = begin
  is_entry(f, from) || return nothing
  already = f.cancelled || f.committed || (f.committed_text !== nothing && strip(typed_text(f)) == f.committed_text)
  already || commit_prop_field!(f)
  # Code that wasn't taken goes when the field loses the keyboard, and the field shows the length again
  f.wrong = ""
  f.cancelled = false
  f.committed = false
  f.committed_text = nothing
  handled
end

onkey(f::PropField, ::KeyPress{Keys.enter}) = begin
  # Code that isn't a length stays in the field, with what's wrong with it under it
  commit_prop_field!(f) || return handled
  f.committed = true
  w = window_of(f)
  (w !== nothing && f.host !== nothing) && focus(f.host)
  f.committed = false
  f.cancelled = false
  f.committed_text = nothing
  handled
end

onkey(f::PropField, ::KeyPress{Keys.escape}) = begin
  f.cancelled = true
  f.wrong = ""
  reset_text!(f)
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
      f.committed_text = String(strip(typed_text(f)))
    end
    return nothing
  end
  handled
end

# --- Builder helpers ---------------------------------------------------------------------

prop_btn!(part_fn, host, on_act, key, action; words="", on=false, off=false, danger=false, compact=false, grow_w=false, tick=false, cell=false, icon="", tip="") = begin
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
  b.tick = tick
  b.cell = cell
  b.icon = icon
  b.tip = tip
  b
end

prop_field!(part_fn, host, on_act, key, prop::Symbol, val_text::AbstractString;
            numeric::Bool=true, suffix::AbstractString="", placeholder::AbstractString="", code::Bool=false, hint::AbstractString="") = begin
  f = part_fn(() -> PropField(), (:pfield, key))
  f.input.parent === nothing && setfield!(f.input, :parent, f)
  f.host = host
  f.on_commit = on_act
  f.prop = prop
  f.value_text = String(val_text)
  f.numeric = numeric
  f.suffix = String(suffix)
  f.placeholder = String(placeholder)
  f.code = code
  f.hint = String(hint)
  if code && f.code_box === nothing
    f.code_box = code_input(f.value_text; workspace=workspace())
    f.code_box === nothing || setfield!(f.code_box, :parent, f)
  end
  f
end

prop_choice!(part_fn, host, on_act, key, prop::Symbol, current, options) = begin
  c = part_fn(() -> PropChoice(), (:pchoice, key))
  c.host = host
  c.on_act = on_act
  c.prop = prop
  c.options = collect(Any, options)
  c.current = current
  c
end

"A row of the panel: what it shows at the left, and its field at the right"
labelled(label_text::AbstractString, thing) =
  Row(width(grow=GROW), child_gap=8px, Alignment.Center,
    Row(width(LABEL_W), justify=Alignment.Start, clip_x=true, ui_label(label_text, 12px; color=palette().ink)),
    Box(width(grow=GROW), Alignment.Start, thing))

"""
A length of the part `obj` of the kind `kind`, which is `mm` long: a field
of Julia code with its unit, like `1400mm` or `1.2m + 30cm`. It shows the
code that the plan's text keeps for it, or the plan's own text, and at its
right how long that is when it's more than one length. A plan that doesn't say
the length shows `mm`, and a length that can't be changed shows only how long it is.
When Ladder shows the plan, the field is Ladder's own field of Julia code.
"""
length_row(part_fn, host, on_act, source, kind::Symbol, obj, obj_key, label_text::AbstractString, prop::Symbol, mm::Real) = begin
  pal = palette()
  key = length_key(kind, prop, obj)
  code = key === nothing ? nothing : length_code(source, obj.span_start, obj.span_end, key, prop)
  # A side of a size that the plan doesn't write as `size <w> x <h>` can't be changed here
  fixed = key === nothing || ((key === :w || key === :h) && code === nothing)
  fixed && return labelled(label_text, info_box(format_dim_human(round(Int, Float64(mm)))))
  code = something(code, figures(round(Int, Float64(mm))) * "mm")
  hint = one_length(code) ? "" : figures(round(Float64(mm), digits=1)) * " mm"
  labelled(label_text, prop_field!(part_fn, host, on_act, (obj_key, prop), prop, code; numeric=false, code=true, hint=hint))
end

"One of `options`, chosen from a menu"
choice_row(part_fn, host, on_act, obj_key, label_text::AbstractString, prop::Symbol, current, options) =
  labelled(label_text, prop_choice!(part_fn, host, on_act, (obj_key, prop), prop, current, options))

"Words in the panel that can't be changed there, at the right of a row"
info_box(val_text::AbstractString) = Box(width(grow=GROW), height(24px), clip_x=true, Alignment.Center, ui_label(val_text, 12px; color=palette().dim))

info_line(label_text::AbstractString, val_text::AbstractString) = labelled(label_text, info_box(val_text))

"The icon of the panel's heading, for each kind of part"
kind_icon(kind::Symbol) =
  kind === :window ? "window" : kind === :door ? "door-open" : kind === :opening ? "border-outer" :
  kind === :room ? "bounding-box" : kind === :furniture ? "lamp" : kind === :wall ? "bricks" : "sliders"

object_header_info(kind::Symbol, obj) = begin
  if kind === :window
    ("Window", obj.id)
  elseif kind === :door
    ("Door", obj.id)
  elseif kind === :opening
    ("Opening", obj.id)
  elseif kind === :room
    ("Room", obj.id)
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

"""
Build the panel with the properties of the part `(kind, id)` of the plan, as
SolidCraft's forms: a heading with its icon, its name, a button that deletes
it and a button that closes the panel, then a row for each property. It has
`corners` that round, and it's `tall` at most: its rows scroll.
"""
build_properties_drawer(host, source::AbstractString, res::Union{Nothing,PlanResult},
                        kind::Union{Nothing,Symbol}, id::AbstractString, on_act, part_fn;
                        errored::Bool=(host !== nothing && hasproperty(host, :result) && host.result !== nothing && !host.result.ok),
                        corners=9px, tall=nothing) = begin
  pal = palette()
  obj = find_selected_object(res, kind, id)
  line = faded(pal.line, 0.7)

  title, sub_id = obj === nothing ? ("Properties", "") : object_header_info(kind, obj)
  # A part that has its own statement in the code can be deleted. A wall made from the rooms takes all such walls with it.
  bin = obj === nothing || obj.span_end <= obj.span_start ? () :
    (prop_btn!(part_fn, host, on_act, ((kind, id), :delete), (:prop, :delete, nothing); compact=true, danger=true, icon="trash",
               words=(kind === :wall && obj isa WallInfo && obj.from_rooms) ? "Delete All Walls" : "Delete",
               tip=(kind === :wall && obj isa WallInfo && obj.from_rooms) ? "Delete all the walls made from the rooms" : "Delete $(lowercase(title))"),)
  header = Row(width(grow=GROW), height(40px), padding(0px, 6px, 0px, 12px), child_gap=8px, Alignment.Center,
               border(1px, :solid, line)[:bottom],
               Icon(obj === nothing ? "sliders" : kind_icon(kind), size=16px, color=pal.ink),
               Box(width(grow=GROW), clip_x=true, Alignment.Start, ui_label(title, 13.5px; color=pal.ink, weight="Semibold")),
               bin..., prop_btn!(part_fn, host, on_act, :close_props, :close_properties; words="×", compact=true, tip="Close"))

  notice = errored ? (
    Row(width(grow=GROW), padding(12px, 7px), Alignment.Center,
        background(dark_theme() ? RGBA(0.32, 0.24, 0.08, 0.9) : colorant"rgb(254,249,231)"),
        border(1px, :solid, line)[:bottom],
        Text("Fix the plan's errors to change its parts", size=11.5px, family=sans_font(),
             color=dark_theme() ? colorant"rgb(251,191,36)" : colorant"rgb(146,64,14)",
             wrap=WrapMode.words)),
  ) : ()

  card(body...) =
    Column(width(INSPECTOR_W), panel_look(corners)..., clip=true, Alignment.Start,
      header, notice...,
      # Rows that are taller than the room under the toolbar scroll
      Scroll(width(grow=GROW), (tall === nothing ? () : (height(max=max(tall - 40px, 80px)),))...,
             key=:properties_rows,
        Column(width(grow=GROW), padding(12px, 10px), child_gap=7px, Alignment.Start, body...)))

  obj === nothing && return card(Text("Select a room, wall, door, window, or furniture item to see its properties.",
                                      size=12px, family=sans_font(), color=pal.dim, wrap=WrapMode.words))

  obj_key = (kind, id)
  rows = Any[]
  isempty(sub_id) || push!(rows, info_line("ID", sub_id))

  if kind === :window && obj isa OpeningInfo
    cur_kind = isempty(obj.opening_kind) || obj.opening_kind == "fixed" ? "" : obj.opening_kind
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Width", :width, obj.width))
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Sill", :sill, obj.sill))
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Head", :head, obj.head > 0 ? obj.head : 2100))
    push!(rows, choice_row(part_fn, host, on_act, obj_key, "Style", :opening_kind, cur_kind, WINDOW_KIND_OPTIONS))
    if cur_kind in ("casement", "tilt_turn")
      cur_hinge = isempty(obj.hinge) ? "left" : lowercase(obj.hinge)
      push!(rows, choice_row(part_fn, host, on_act, obj_key, "Hinge", :hinge, cur_hinge, SIDE_OPTIONS))
    end
    isempty(obj.relation) || push!(rows, info_line("Wall", obj.relation))

  elseif kind === :door && obj isa OpeningInfo
    cur_kind = isempty(obj.opening_kind) ? "hinged" : obj.opening_kind
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Width", :width, obj.width))
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Head", :head, obj.head > 0 ? obj.head : 2100))
    push!(rows, choice_row(part_fn, host, on_act, obj_key, "Type", :opening_kind, cur_kind, DOOR_KIND_OPTIONS))
    if cur_kind in ("hinged", "double")
      cur_swing = obj.swing == "out" ? "outward" : obj.swing == "in" ? "inward" : isempty(obj.swing) ? "inward" : obj.swing
      push!(rows, choice_row(part_fn, host, on_act, obj_key, "Swing", :swing, cur_swing, SWING_OPTIONS))
    end
    if cur_kind == "hinged"
      cur_hinge = isempty(obj.hinge) ? "left" : lowercase(obj.hinge)
      push!(rows, choice_row(part_fn, host, on_act, obj_key, "Hinge", :hinge, cur_hinge, SIDE_OPTIONS))
    elseif cur_kind in ("sliding", "pocket", "glazed_sliding", "barn", "bifold")
      cur_slide = isempty(obj.slide) ? "right" : lowercase(obj.slide)
      push!(rows, choice_row(part_fn, host, on_act, obj_key, "Slide", :slide, cur_slide, SIDE_OPTIONS))
    end
    isempty(obj.relation) || push!(rows, info_line("Wall", obj.relation))

  elseif kind === :opening && obj isa OpeningInfo
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Width", :width, obj.width))
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Head", :head, obj.head > 0 ? obj.head : 2100))
    isempty(obj.relation) || push!(rows, info_line("Wall", obj.relation))

  elseif kind === :room && obj isa RoomInfo
    push!(rows, labelled("Label", prop_field!(part_fn, host, on_act, (obj_key, :label), :label, obj.label; numeric=false, placeholder="Room name")))
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Width", :width, obj.w))
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Depth", :depth, obj.h))
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Height", :height, obj.height > 0 ? obj.height : 2800))
    push!(rows, info_line("Area", "$(round(obj.area_m2; digits=1)) m² · $(obj.doors) doors · $(obj.windows) windows"))

  elseif kind === :furniture && obj isa FurnitureInfo
    isempty(obj.room) || push!(rows, info_line("Room", obj.room))
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Width", :width, obj.w))
    push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Depth", :depth, obj.h))
    push!(rows, choice_row(part_fn, host, on_act, obj_key, "Rotate", :rotate, mod(round(Int, obj.rotate), 360), ROTATE_OPTIONS))
    cur_anchor = lowercase(strip(obj.anchor))
    grid = Column(width(grow=GROW), child_gap=3px, Alignment.Start,
      (Row(width(grow=GROW), child_gap=3px, Alignment.Center,
         [prop_btn!(part_fn, host, on_act, (obj_key, :anchor, val), (:prop, :anchor, val);
                    words=sym, on=(cur_anchor == val), cell=true) for (val, sym) in grid_row]...) for grid_row in ANCHOR_GRID)...)
    push!(rows, Row(width(grow=GROW), child_gap=8px, Alignment.Start,
      Row(width(LABEL_W), height(26px), justify=Alignment.Start, Alignment.Center, ui_label("Anchor", 12px; color=pal.ink)),
      Box(width(grow=GROW), grid)))
    can_flush = !isempty(cur_anchor) && cur_anchor != "center"
    push!(rows, labelled("", Row(child_gap=14px, Alignment.Center,
      prop_btn!(part_fn, host, on_act, (obj_key, :flush), (:prop, :flush, !obj.flush); words="Flush", on=obj.flush, off=!can_flush, tick=true),
      prop_btn!(part_fn, host, on_act, (obj_key, :mirror), (:prop, :mirror, !obj.mirror); words="Mirror", on=obj.mirror, tick=true))))

  elseif kind === :wall && obj isa WallInfo
    if obj.from_rooms
      ext_mm = obj.exterior_thickness > 0 ? obj.exterior_thickness : obj.thickness
      part_mm = obj.partition_thickness > 0 ? obj.partition_thickness : 100.0
      push!(rows, info_line("Made", "from the rooms"))
      push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Exterior", :exterior, ext_mm))
      push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Partition", :partition, part_mm))
    else
      push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Thick", :thickness, obj.thickness))
      push!(rows, length_row(part_fn, host, on_act, source, kind, obj, obj_key, "Height", :height, obj.height > 0 ? obj.height : 2800))
      cur_status = isempty(obj.status) ? "existing" : lowercase(obj.status)
      push!(rows, choice_row(part_fn, host, on_act, obj_key, "Status", :status, cur_status, STATUS_OPTIONS))
    end
  end

  card(rows...)
end

export INSPECTOR_W, ANCHOR_VALUES, PropButton, PropField, PropChoice, commit_prop_field!, find_selected_object, apply_property_edit, build_properties_drawer
