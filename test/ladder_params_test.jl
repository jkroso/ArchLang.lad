# The parameters of a plan in a page: the page's sums and sheets give them
# values, and the Parameters panel is Ladder's sheet. These tests click and type
# in a window that isn't on the screen. Run them with:
#   KIP_FROZEN=1 julia -O0 --project=/Users/jake/Desktop/JuliaLang/Ladder /Users/jake/Desktop/JuliaLang/ArchLang.lad/test/ladder_params_test.jl
# Set `LADDER_SHOTS` to a folder, and they save pictures of the panel there.
@use Test: @test, @testset
@use "github.com/jkroso/MiniFB.jl" Window Keys
@use "github.com/jkroso/UI.jl" px rect save_png
@use "/Users/jake/Desktop/JuliaLang/Ladder/main" => K
@use "/Users/jake/Desktop/JuliaLang/Ladder/test/drive" drive
@use "../main" => ArchLang
@use "../arch_view" ArchView act! select_object!
@use "../inspector" PropField typed_text

const SHOTS = get(ENV, "LADDER_SHOTS", "")
const PAGE = """
# Studio

```archlang
plan "Studio" {
  let living_width = 4.6m
  let depth = 4m
  let label_words = "Living"
  room id=living at (0, 0) size living_width x depth label "{label_words}"
  room id=kitchen right-of living size 3.2m x 2.2m label "Kitchen"
  walls from rooms exterior 200 partition 100
}
```

The kitchen is !`kitchen_depth = studio.rooms.kitchen.depth` deep, so !`depth = kitchen_depth * 2`.

```sheet
Living width = 5m
Floor = studio.area
```
"""

ArchLang.start(K)
const dir = mktempdir()
const path = joinpath(dir, "studio.md")
write(path, PAGE)
const e = K.build_editor(path)
const w = Window(e, size=(1300px, 900px))
const (; frames, at, click, typed, key) = drive(w)
views() = [n for n in values(e.nodes) if n isa ArchView]
wait!(pred; n=600) = (for _ in 1:n; frames(1); pred() && return true; sleep(0.02); end; false)
@test wait!(() -> !isempty(views()) && only(views()).result !== nothing && only(views()).result.ok)
const v = only(views())
room(id) = only(r for r in v.result.rooms if r.id == id)
shot(name) = isempty(SHOTS) || save_png(joinpath(SHOTS, name * ".png"), w)
settled() = !v.compiling && v.pending_compile_at == 0.0 && v.result !== nothing && v.result.ok

@testset "the page gives the plan's parameters their values" begin
  # The sheet's row "Living width" is living_width, so the living room is 5m wide. The plan's text keeps 4.6m.
  @test wait!(() -> settled() && room("living").w ≈ 5000)
  @test occursin("let living_width = 4.6m", v.source)
  @test v.given == Dict("living_width" => "5000mm")
  # depth uses the plan's own numbers, through kitchen_depth, so the plan keeps its own
  notes = Dict(f.name => f for f in v.from_page)
  @test notes["living_width"].shown == "5m" && notes["living_width"].why == ""
  @test startswith(notes["depth"].why, "It uses the numbers of this plan")
  @test room("living").h ≈ 4000
  # The panel doesn't show the page's values. A toast tells of the one that the plan doesn't use, once.
  page_toasts() = [t for t in K.TOASTS if t.key isa Tuple && t.key[1] == :archlang_page]
  @test length(page_toasts()) == 1
  @test page_toasts()[1].title == "The plan doesn't use the page's depth" && startswith(page_toasts()[1].words, "It uses the numbers of this plan")
  frames(3)
  @test length(page_toasts()) == 1
  # The page's values: a name that uses the plan's own numbers is left out when the plan asks
  values, tied = K.page_values(e; besides=("studio",))
  @test values["living_width"] == K.page_values(e)[1]["living_width"] && !haskey(values, "floor")
  @test tied == Set(["floor", "kitchen_depth", "depth"])
  # A new value on the page draws the plan again
  i = findfirst(l -> startswith(l, "Living width"), e.buf.lines)
  K.edit!(e.buf, (i, 0), (i, length(e.buf.lines[i])), "Living width = 5.5m")
  @test wait!(() -> settled() && room("living").w ≈ 5500)
  @test v.given == Dict("living_width" => "5500mm")
  # The toast goes when the page no longer gives depth a value
  k = findfirst(l -> occursin("!`depth = kitchen_depth * 2`", l), e.buf.lines)
  K.edit!(e.buf, (k, 0), (k, length(e.buf.lines[k])), "The kitchen is !`kitchen_depth = studio.rooms.kitchen.depth` deep.")
  @test wait!(() -> isempty(page_toasts()))
end

@testset "a change in the properties panel lands in the plan's own text" begin
  # The page's value is longer than the plan's, so the places of the parts after it move
  act!(v, :toggle_full, w)
  frames(3)
  select_object!(v, :room, "kitchen")
  frames(3)
  f = v.parts[(:pfield, ((:room, "kitchen"), :width))]::PropField
  click(f.code_box)
  key(Keys.a, Keys.cmd)
  typed("3m")
  key(Keys.enter)
  @test occursin("room id=kitchen right-of living size 3m x 2.2m label \"Kitchen\"", v.source)
  @test occursin("let living_width = 4.6m\n  let depth = 4m\n", v.source)
  @test wait!(() -> settled() && room("kitchen").w ≈ 3000)
end

@testset "the Parameters panel is a sheet of the plan's parameters" begin
  act!(v, :parameters, w)
  frames(3)
  s = v.parts[:param_sheet]
  @test s isa K.PanelSheet
  @test K.field_rows(s) == [("living_width", "4.6m"), ("depth", "4m"), ("label_words", "\"Living\"")]
  shot("params_shown")
  b = s.sub.buf
  # A new code goes to the plan when the caret leaves its row
  click(s)
  b.caret = b.anchor = (3, length(b.lines[3]))
  frames(2)
  key(Keys.backspace); key(Keys.backspace)
  typed("4.5m")
  @test K.field_rows(s)[2] == ("depth", "4.5m") && occursin("let depth = 4m\n", v.source)
  key(Keys.up)
  @test occursin("let depth = 4.5m\n", v.source)
  @test wait!(() -> settled() && room("living").h ≈ 4500)
  # A new row adds a parameter under the row over it. A name with a space is Julia's name for it.
  b.caret = b.anchor = (4, length(b.lines[4]))
  frames(2)
  key(Keys.enter)
  # Return starts a row with the caret in its name, and Tab goes to its code
  typed("Wall height")
  key(Keys.tab)
  typed("2.4m")
  key(Keys.up)
  @test occursin("let label_words = \"Living\"\n  let wall_height = 2.4m\n", v.source)
  frames(3)
  @test K.field_rows(s)[end] == ("wall_height", "2.4m")
  # The toasts of the plan's checks cover the lower part of the panel: they go, for the picture
  foreach(d -> K.untoast!((:archlang_check, objectid(v), "$(d.code)|$(d.message)")), v.result.diagnostics)
  frames(3)
  shot("params_added")
  # A row taken away that the plan uses comes back, and a toast says why
  b.caret = b.anchor = (2, 0)
  frames(2)
  K.edit!(b, (2, 0), (2, length(b.lines[2])), " = ")
  frames(2)
  key(Keys.down)
  frames(3)
  @test occursin("let living_width = 4.6m", v.source)
  @test K.field_rows(s)[1] == ("living_width", "4.6m")
  # Esc closes the panel, and the plan has the keyboard
  key(Keys.escape)
  @test v.drawer === :none && w.focus !== s.sub
end
