# A length's field in the properties panel is Ladder's own field of Julia code
# when Ladder shows the plan. These tests click and type in a window that
# isn't on the screen. Run them with:
#   KIP_FROZEN=1 julia -O0 --project=/Users/jake/Desktop/JuliaLang/Ladder /Users/jake/Desktop/JuliaLang/ArchLang.lad/test/ladder_field_test.jl
# Set `LADDER_SHOTS` to a folder, and they save pictures of the panel there.
@use Test: @test, @testset
@use "github.com/jkroso/MiniFB.jl" Window Keys
@use "github.com/jkroso/UI.jl" px rect save_png
@use "/Users/jake/Desktop/JuliaLang/Ladder/main" => K
@use "/Users/jake/Desktop/JuliaLang/Ladder/test/drive" drive
@use "../main" => ArchLang
@use "../arch_view" select_object!
@use "../inspector" PropField typed_text
@use "/Users/jake/Desktop/JuliaLang/Ladder/code/code_field" code_outcome!
@use "github.com/jkroso/URI.jl/FS" => FS

const SHOTS = get(ENV, "LADDER_SHOTS", "")
const STUDIO = """
plan "Studio" {
  room id=living at (0, 0) size 4.6m x 4m label "Living"
  room id=kitchen right-of living size 3.2m x 2.2m label "Kitchen"
  walls from rooms exterior 200 partition 100
  furniture kitchen_sink in kitchen anchor top-right flush size 2m x 500mm
}
"""

ArchLang.start(K)
const dir = mktempdir()
const path = joinpath(dir, "studio.arch")
write(path, STUDIO)
const e = K.build_editor(path)
const w = Window(e, size=(1300px, 860px))
const (; frames, at, click, typed, key) = drive(w)
const v = K.page_view(e, FS.File(path))
wait!(pred; n=500) = (for _ in 1:n; K.EACH_FRAME[:archlang](e); frames(1); pred() && return true; sleep(0.02); end; false)
@test wait!(() -> v.result !== nothing && v.result.ok)
const SINK = only(v.result.furniture).id
select_object!(v, :furniture, SINK)
frames(3)
field() = v.parts[(:pfield, ((:furniture, SINK), :width))]::PropField
shot(name) = isempty(SHOTS) || save_png(joinpath(SHOTS, name * ".png"), w)

@testset "a length's field is Ladder's field of code" begin
  f = field()
  @test f.code_box isa K.CodeField
  @test typed_text(f) == "2m"
  @test K.kinds(f.code_box.sub.buf)[1].lang == "julia"
  shot("box_shown")
  # A click gives it the keyboard, and the typing goes into the code
  click(f.code_box)
  @test w.focus === f.code_box.sub
  key(Keys.a, Keys.cmd)
  typed("1m + 50cm")
  @test typed_text(field()) == "1m + 50cm"
  shot("box_typed")
  # ⌘Z takes back the typing in the field, and not the plan's last change
  before = v.source
  key(Keys.z, Keys.cmd)
  @test v.source == before
  key(Keys.z, Keys.cmd, Keys.shft)
  @test typed_text(field()) == "1m + 50cm"
  # Return gives the plan the length, and the keyboard goes back to the plan
  key(Keys.enter)
  @test occursin("flush size 1m + 50cm x 500mm", v.source)
  @test w.focus !== field().code_box.sub
  wait!(() -> !v.compiling && v.result !== nothing && v.result.ok)
  frames(3)
  @test typed_text(field()) == "1m + 50cm"
  shot("box_after")
  # Code that isn't a length stays, with what's wrong with it under it
  click(field().code_box)
  key(Keys.a, Keys.cmd)
  typed("900")
  key(Keys.enter)
  @test field().wrong == "Needs a unit, like 900mm"
  @test w.focus === field().code_box.sub
  shot("box_wrong")
  # Esc puts the length back
  key(Keys.escape)
  @test typed_text(field()) == "1m + 50cm" && field().wrong == ""
  # Tab goes to the next field
  click(field().code_box)
  key(Keys.tab)
  depth = v.parts[(:pfield, ((:furniture, SINK), :depth))]::PropField
  @test w.focus === depth.code_box.sub
end

@testset "the keys of a page work in a length's field" begin
  K.RUN_WAIT[] = Inf   # code that ⌘Return runs is done before the next frame
  click(field().code_box)
  key(Keys.a, Keys.cmd)
  typed("1m + 20cm")
  b = field().code_box.sub.buf
  # ⌥← goes back a word, and ⌘D selects the word at the caret
  key(Keys.left, Keys.opt)
  @test b.caret == (1, 5)
  key(Keys.d, Keys.cmd)
  @test (b.anchor, b.caret) == ((1, 5), (1, 9))
  # ⌃↑ and ⌃↓ change the number at the caret
  key(Keys.right)
  foreach(_ -> key(Keys.left), 1:3)
  key(Keys.up, Keys.ctrl)
  @test typed_text(field()) == "1m + 21cm"
  key(Keys.down, Keys.ctrl)
  key(Keys.down, Keys.ctrl)
  @test typed_text(field()) == "1m + 19cm"
  # ⌘Return runs the code, and what it comes to shows after it. The plan doesn't get it.
  key(Keys.enter, Keys.cmd)
  frames(3)
  o = code_outcome!(field().code_box)
  @test o !== nothing && o.shown == "119cm"
  @test occursin("flush size 1m + 50cm x 500mm", v.source)
  shot("box_ran")
  # Return gives the plan the length
  key(Keys.enter)
  @test occursin("flush size 1m + 19cm x 500mm", v.source)
end

@testset "what ⌘Return makes of a length hangs under its field, whole" begin
  K.RUN_WAIT[] = Inf
  ran(code) = begin
    click(field().code_box)
    key(Keys.a, Keys.cmd)
    typed(code)
    frames(2)
    before = rect(field())
    key(Keys.enter, Keys.cmd)
    frames(3)
    (code_outcome!(field().code_box), before)
  end
  for code in ("1200mm*2.5e3", "(1200mm, 2400mm, 3600mm, 4800mm, 6000mm)")
    o, before = ran(code)
    # It shows all of its line, with no … at its end
    @test o !== nothing && o.shown == o.brief && !endswith(o.shown, '…')
    # The code keeps all of the field's width: it isn't pushed on to a second line
    sub = field().code_box.sub
    code == "1200mm*2.5e3" && @test length(sub.layout) == 1 && length(sub.layout[1].content.lines) == 1
    # The field, and the panel that it's in, are as big as they were, however wide the box is
    after = rect(field())
    @test (after.width, after.height) == (before.width, before.height)
    # The box is under the field, over the field under it, and takes a click there
    r = rect(o)
    @test r !== nothing && r.top >= after.top + after.height
    # A box that would go past the window's right edge moves left
    @test r.left + r.width <= w.size[1]
    hit = K.hittest(w, (r.left + r.width / 2, r.top + r.height / 2))
    @test hit === o
    shot(code == "1200mm*2.5e3" ? "box_hangs" : "box_hangs_long")
    key(Keys.escape)
  end
end
