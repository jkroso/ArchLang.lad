# The parts of the panels that lie over a floor plan, as SolidCraft's lie over a design (Ladder's `cad/view.jl`):
# round cards with a shadow, buttons that show a tip, a toolbar's tabs and big tool buttons, and menus.

@use "github.com/jkroso/Prospects.jl" @def
@use "github.com/jkroso/MiniFB.jl" KeyPress KeyRelease MouseMove Keys onkey onmouse
@use "github.com/jkroso/UI.jl" Box Column Row Icon SemanticUI GrowType Alignment width height padding background border radius shadow px describe handled window_of ishovered cursor rect click_starts! click_ends! popup! close_popup! show_tooltip! hide_tooltip! drag_window!
@use Colors: @colorant_str, RGB, RGBA, Colorant, red, green, blue, alpha
@use "./host" palette dark_theme ui_label

const GROW = GrowType.Grow
const CLEAR = RGBA(0.0, 0.0, 0.0, 0.0)

"How tall the toolbar's top row is: as tall as its buttons"
const RIBBON_ROW = 28px

"`c` with the opacity `a`"
faded(c, a) = (x = convert(RGBA{Float64}, c); RGBA(red(x), green(x), blue(x), alpha(x) * a))

"The colour `t` of the way from `a` to `b`"
mixed(a, b, t) = begin
  x, y = convert(RGBA{Float64}, a), convert(RGBA{Float64}, b)
  RGBA(red(x) + (red(y) - red(x)) * t, green(x) + (green(y) - green(x)) * t,
       blue(x) + (blue(y) - blue(x)) * t, alpha(x) + (alpha(y) - alpha(x)) * t)
end

"The colour of a panel over the plan: the page's colour of floating things, a little see-through"
panel_colour(pal=palette()) = faded(pal.float, 0.97)

"How a panel over the plan looks, with corners `round` that much, or four numbers from the top left"
panel_look(round=9px; pal=palette()) =
  (background(panel_colour(pal)), round isa Tuple ? radius(round...) : radius(round), border(1px, :solid, pal.line),
   shadow(0, 3, 14, RGBA(0, 0, 0, dark_theme() ? 0.35 : 0.12)))

"The colour of the band under a panel's rows, with its buttons"
foot_colour(pal=palette()) = mixed(panel_colour(pal), colorant"black", dark_theme() ? 0.16 : 0.035)

"Something to click. `look(hovered)` gives how it shows. Its tip shows under it while the mouse is over it."
@def mutable struct Press <: SemanticUI
  look::Any = nothing
  act::Any = nothing      # what a click does, a function of the click
  twice::Any = nothing    # what two clicks do
  tip::String = ""
  off::Bool = false       # it does nothing, and shows so
  clicked::Float64 = 0.0
  quiet::Bool = false     # it was clicked, so its tip stays away until the mouse leaves
end

describe(p::Press) = (ishovered(p) || (p.quiet = false); p.look(ishovered(p) && !p.off))
cursor(p::Press) = p.off ? :arrow : :hand

onkey(p::Press, e::KeyPress{Keys.mouse_left}) = begin
  p.quiet = true
  e.window === nothing || hide_tooltip!(e.window)
  click_starts!(p, e)
  handled
end
onkey(p::Press, e::KeyRelease{Keys.mouse_left}) = begin
  click_ends!(p, e) do
    p.off && return nothing
    now = time()
    twice = p.twice !== nothing && now - p.clicked < 0.4
    p.clicked = twice ? 0.0 : now
    twice ? p.twice(e) : p.act === nothing || p.act(e)
    nothing
  end
  handled
end

const TIP_INK = colorant"rgb(236,236,238)"

"Show `tip` under the node `n`, which the mouse is over, as a tooltip"
show_tip!(window, n, tip) =
  (isempty(tip) || window === nothing || rect(n) === nothing) ||
    show_tooltip!(window, Box(padding(10px, 7px), ui_label(tip, 12px; color=TIP_INK)), n, placement=:bottom, gap=6px)

onmouse(p::Press, e::MouseMove) = (p.quiet || show_tip!(e.window, p, p.tip); handled)

"A panel over the plan. A click on it, or a move of the mouse over it, isn't the plan's."
@def mutable struct Card <: SemanticUI
  look::Any = nothing
end
describe(c::Card) = c.look()
onkey(::Card, ::KeyPress{Keys.mouse_left}) = handled
onkey(::Card, ::KeyPress{Keys.mouse_right}) = handled
onkey(::Card, ::KeyRelease{Keys.mouse_left}) = handled
onmouse(::Card, ::MouseMove) = handled

"""
The part of the toolbar's top row between its tabs and its buttons, with the
plan's name, or the file's path, in its middle. When the toolbar is at the top
of the window, a drag of it moves the window, as a drag of a Mac window's
toolbar does.
"""
@def mutable struct Grip <: SemanticUI
  inside::Any = nothing
  drags::Bool = false
end
describe(g::Grip) = Box(width(grow=GROW), height(RIBBON_ROW), Alignment.Center, justify=Alignment.Center, g.inside)
onkey(g::Grip, ::KeyPress{Keys.mouse_left}) = (g.drags && (w = window_of(g); w === nothing || drag_window!(w)); handled)

# --- buttons -----------------------------------------------------------------------------

"A small button with only an icon, 28px square"
icon_look(icon; hovered=false, on=false, off=false, size=16px, color=nothing) = begin
  pal = palette()
  ink = off ? faded(pal.dim, 0.5) : on ? pal.accent : something(color, pal.dim)
  Box(width(28px), height(28px), radius(6px), Alignment.Center, justify=Alignment.Center,
      background(on ? pal.active : hovered ? pal.hover : CLEAR),
    Icon(icon, size=size, color=ink))
end

"A tab of the toolbar's top row: `on` while its view shows"
tab_look(name; hovered=false, on=false, round=6px) = begin
  pal = palette()
  # A tab is 2px shorter than the row, with 1px over and under it, so that its middle is the buttons' middle
  Box(padding(0px, 1px),
    Box(height(RIBBON_ROW - 2px), padding(11px, 0px), radius(round), Alignment.Center,
        background(on ? pal.active : hovered ? pal.hover : CLEAR),
      ui_label(name, 12.5px; color=pal.ink, weight=on ? "Semibold" : "")))
end

"""
A button of the toolbar: an icon with its name after it, as tall as the
toolbar's row. `note` goes after the name, in the icon's colour. A button
that opens a menu has a chevron at its end.
"""
tool_look(icon, name; hovered=false, on=false, off=false, color=nothing, note="", menu=false) = begin
  pal = palette()
  ink = off ? faded(pal.dim, 0.5) : something(color, pal.ink)
  words = off ? faded(pal.dim, 0.6) : pal.ink
  Row(height(RIBBON_ROW), padding(0px, menu ? 7px : 10px, 0px, 8px), radius(6px), child_gap=6px, Alignment.Center,
      background(on ? pal.active : hovered ? pal.hover : CLEAR),
    Icon(icon, size=15px, color=ink),
    Box(ui_label(name, 12px; color=words)),
    (isempty(note) ? () : (Box(ui_label(note, 11.5px; color=ink, weight="Semibold")),))...,
    (menu ? (Icon("chevron-down", size=10px, color=pal.dim),) : ())...)
end

"A button with words. `strong` fills it with the accent colour, and `danger` makes it red."
word_look(words; hovered=false, strong=false, danger=false, off=false, grow=false) = begin
  pal = palette()
  red_ = pal.removed
  bg = off ? CLEAR :
       strong ? (hovered ? mixed(pal.accent, pal.ink, 0.12) : pal.accent) :
       danger ? (hovered ? red_ : faded(red_, dark_theme() ? 0.18 : 0.1)) :
       hovered ? pal.active : pal.hover
  ink = off ? faded(pal.dim, 0.6) : strong ? pal.bg : danger ? (hovered ? pal.bg : red_) : pal.ink
  Row((grow ? (width(grow=GROW),) : ())..., height(28px), padding(14px, 0px), radius(6px), Alignment.Center, justify=Alignment.Center,
      (strong || danger ? () : (border(1px, :solid, faded(pal.line, 0.9)),))..., background(bg),
    Box(ui_label(words, 12px; color=ink, weight="Medium")))
end

"A line between two groups of a toolbar's row"
divider(tall=18px) = Box(height(RIBBON_ROW), Alignment.Center, Box(width(1px), height(tall), background(faded(palette().line, 0.8))))

# --- menus -------------------------------------------------------------------------------

"""
A menu that hangs under a button or a field: a line for each of its `items`,
which are pairs of an icon (or "") and words. A click on a line calls `pick`
with its number. The line `now` is the one in use, and shows so.
"""
@def mutable struct Menu <: SemanticUI
  items::Vector{Any} = Any[]
  now::Int = 0
  pick::Any = nothing
  lines::Vector{Any} = Any[]
end

"A line of a `Menu`"
@def mutable struct MenuLine <: SemanticUI
  of::Any = nothing
  i::Int = 0
end

const MENU_KEY = :archlang_menu

"Show a menu of `items` under `anchor`, a node or a place in the window. See `Menu`."
menu!(window, items, pick; anchor=window.mouse, wide=180px, now=0) = begin
  m = Menu(items=collect(Any, items), pick=pick, now=now)
  m.lines = Any[MenuLine(of=m, i=i) for i in eachindex(m.items)]
  hide_tooltip!(window)
  popup!(window, m; anchor=anchor, placement=:below, gap=4px, width=wide, key=MENU_KEY)
  m
end

"How wide `node` is on the screen, and at least `least`: a menu under a field is as wide as the field"
menu_width(node, least) = (r = rect(node); r === nothing ? least : max(least, r.width))

describe(m::Menu) = begin
  pal = palette()
  Box(width(grow=GROW), padding(6px), radius(8px), background(pal.float), border(1px, :solid, pal.line),
      shadow(0, 6, 16, RGBA(0, 0, 0, dark_theme() ? 0.4 : 0.16)),
    Column(width(grow=GROW), Alignment.Start, m.lines...))
end

describe(l::MenuLine) = begin
  m = l.of
  pal = palette()
  icon, words = m.items[l.i]
  on = l.i == m.now
  Row(width(grow=GROW), height(28px), padding(8px, 0px), radius(6px), child_gap=8px, Alignment.Center,
      background(on || ishovered(l) ? pal.hover : pal.float),
    (isempty(icon) ? () : (Icon(icon, size=14px, color=pal.dim),))...,
    Box(width(grow=GROW), Alignment.Start, ui_label(words, 13px; color=pal.ink, weight=on ? "Semibold" : "")))
end

cursor(::MenuLine) = :hand
onkey(l::MenuLine, e::KeyPress{Keys.mouse_left}) = begin
  m = l.of
  e.window === nothing || close_popup!(e.window, MENU_KEY)
  m.pick === nothing || m.pick(l.i)
  handled
end
onkey(::MenuLine, ::KeyPress{Keys.mouse_right}) = handled

export RIBBON_ROW, faded, mixed, panel_colour, panel_look, foot_colour, Press, Card, Grip, show_tip!,
       icon_look, tab_look, tool_look, word_look, divider, Menu, MenuLine, MENU_KEY, menu!, menu_width
