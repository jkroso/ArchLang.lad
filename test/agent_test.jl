# Tests of what a floor plan offers the agent beside it in Ladder: agent.jl.
# Run with:
#   KIP_FROZEN=1 julia -O0 --threads=2,1 --project=/Users/jake/Desktop/JuliaLang/Ladder /Users/jake/Desktop/JuliaLang/ArchLang.lad/test/agent_test.jl
#
# The agent's code runs as an agent's would, through Ladder's Repl and its
# sandbox, which says no to each step that it would ask the user about.

@use Test: @test, @testset
@use "github.com/jkroso/URI.jl/FS" => FS
@use "/Users/jake/Desktop/JuliaLang/Ladder/main" => K
@use "/Users/jake/Desktop/JuliaLang/Ladder/agent/repl" => Repls
@use "/Users/jake/Desktop/JuliaLang/Ladder/agent/for_agents" => Offer
@use "../main" => ArchLang

const dir = realpath(mktempdir())

const PLAN = """
plan "Studio" {
  let living_width = 4.6m
  room id=living at (0, 0) size living_width x 4m label "Living"
  room id=kitchen right-of living size 3.2m x 2.2m label "Kitchen"
  room id=bath below kitchen align left size 3.2m x 1.8m label "Bath"
  walls from rooms exterior 200 partition 100
  door on living.bottom at center width 900 swing inward
  opening between living and kitchen at center width 1400
  door between living and bath at center width 800
  window on living.top at center width 1800
  window on kitchen.top at center width 1200
  furniture sofa in living anchor left flush size 900x2000 rotate 270
  furniture counter in kitchen anchor right flush size 600x1400 rotate 90
  furniture shower in bath anchor top-right flush size 900x900
  furniture toilet in bath anchor bottom flush size 400x650 rotate 180
}
"""

wait_for(pred; timeout=25.0, tick=() -> nothing) = begin
  deadline = time() + timeout
  while time() < deadline
    tick()
    pred() && return true
    sleep(0.02)
  end
  pred()
end

"Run `code` as the agent would, and give what it says, failing the test when the code fails"
said(r, code) = ((text, failed) = Repls.run_code(r, code); failed && @warn "The agent's code failed" code text; @test !failed; text)
"Run `code` as the agent would, and give what it says when it fails, failing the test when it doesn't"
refused(r, code) = ((text, failed) = Repls.run_code(r, code); @test failed; text)

ArchLang.start(K)

try
  @testset "a plan in its own file says what it is, and its functions read and change it" begin
    path = joinpath(dir, "studio.arch")
    write(path, PLAN)
    e = K.build_editor(path)
    v = K.page_view(e, FS.File(path))
    @test v isa ArchLang.ArchView
    @test wait_for(() -> v.result !== nothing && v.result.ok; tick=() -> K.EACH_FRAME[:archlang](e))
    @test K.agent_shown(e) === v

    # What Ladder tells the agent
    @test occursin("floor plan", Offer.about(v))
    g = Offer.guide(v)
    @test occursin("reference(shown)", g) && occursin("- `size!(shown, id, width, depth)`", g)
    @test occursin("- A door: width (a length), head (a length), type (hinged, sliding,", g)
    @test occursin("- A wall that `walls from rooms` makes: exterior (a length), partition (a length)", g)
    st = Offer.status(v)
    @test occursin("\"Studio\"", st) && occursin("studio.arch", st) && occursin("3 rooms with 31.2 m² in all, 2 doors, 2 windows", st)
    @test length(Offer.tools(v)) == 21

    asked = String[]
    r = Repls.Repl("Test", dir; shown=() -> v, ask=(action, code) -> (push!(asked, action.words); false))

    # Reading
    @test said(r, "length(rooms(shown))") == "3"
    @test said(r, "k = only(filter(p -> p.id == \"kitchen\", rooms(shown))); (k.width, k.depth, k.label)") == "(3200.0, 2200.0, \"Kitchen\")"
    @test said(r, "plan(shown).title") == "Studio"
    @test said(r, "(plan(shown).doors, plan(shown).saved, plan(shown).home)") == "(2, true, :file)"
    @test said(r, "join((o.id for o in openings(shown) if o.kind == :door), \",\")") == "door_1,door_2"
    @test said(r, "only(filter(o -> o.id == \"door_1\", openings(shown))).type") == "hinged"
    @test said(r, "only(filter(f -> f.id == \"sofa_1\", furniture(shown))).rotate") == "270.0"
    @test said(r, "join((w.id for w in walls(shown)), \",\")") == "exterior,living|kitchen,living|bath,kitchen|bath"
    @test said(r, "checks(shown) isa Vector") == "true"
    @test said(r, "selected(shown)") == "It ran, and came to nothing."
    @test said(r, "occursin(\"room id=kitchen\", source(shown))") == "true"
    @test said(r, "p = only(parameters(shown)); (p.name, p.code, p.from_page)") == "(\"living_width\", \"4.6m\", nothing)"

    # Changing: each change goes in the code in the window, is drawn, and says so
    out = said(r, "size!(shown, \"kitchen\", 3600, \"2.4m\")")
    @test occursin("kitchen is now 3600 × 2400 mm", out) && occursin("ArchLang drew the plan", out)
    @test occursin("room id=kitchen right-of living size 3.6m x 2.4m", v.source)
    # One change, which one step of ⌘Z takes back
    said(r, "undo!(shown)")
    @test occursin("size 3.2m x 2.2m label \"Kitchen\"", v.source)
    said(r, "redo!(shown)")
    @test occursin("size 3.6m x 2.4m label \"Kitchen\"", v.source)
    # A side that's a parameter changes as the parameter, in its unit
    @test occursin("Its parameter living_width changed with it", said(r, "size!(shown, \"living\", 5000, 4000)"))
    @test occursin("let living_width = 5m", v.source) && occursin("size living_width x 4m", v.source)
    @test v.result.rooms[1].w ≈ 5000
    @test occursin("door_1's swing is now \"outward\"", said(r, "property!(shown, \"door_1\", :swing, \"outward\")"))
    @test occursin("door on living.bottom at center width 900 swing outward", v.source)
    said(r, "property!(shown, \"kitchen\", \"label\", \"Galley\")")
    @test occursin("label \"Galley\"", v.source)
    said(r, "property!(shown, \"window_1\", :type, \"casement\")")
    @test occursin("window casement on living.top", v.source)
    # The panel keeps a length within its limits, and says what it is now
    @test occursin("door_2's width is now 500 mm", said(r, "property!(shown, \"door_2\", :width, 300)"))
    # A quarter turn swaps the sides of the piece's size
    said(r, "property!(shown, \"sofa_1\", :rotate, 0)")
    @test occursin("rotate 0", v.source) && occursin("size 2000x900", v.source)
    # A line that makes more than one part changes each of them
    out = said(r, "property!(shown, \"living|kitchen\", :partition, 120)")
    @test occursin("makes 3 other parts too", out) && occursin("partition 120", v.source)
    @test occursin("Took toilet_4 out", said(r, "remove!(shown, \"toilet_4\")"))
    @test !occursin("furniture toilet", v.source)
    said(r, "set!(shown, \"living_width\", \"4.8m\")")
    @test occursin("let living_width = 4.8m", v.source) && v.result.rooms[1].w ≈ 4800
    @test said(r, "select!(shown, \"bath\")") == "Selected bath. The Properties panel shows it."
    @test said(r, "selected(shown)") == "(kind = :room, id = \"bath\")"
    @test occursin("The room bath is selected", Offer.status(v))
    said(r, "select!(shown)")
    @test v.canvas.selected_kind === nothing

    # What isn't a length, a choice or plain words never reaches the code
    before = v.source
    @test occursin("plain text", refused(r, "property!(shown, \"kitchen\", :label, \"{living_width}\")"))
    @test occursin("plain text", refused(r, "property!(shown, \"kitchen\", :label, \"a\\\" size 1x1\")"))
    @test occursin("length like", refused(r, "size!(shown, \"kitchen\", \"4.5 metres\", 2000)"))
    @test occursin("finite", refused(r, "property!(shown, \"sofa_1\", :rotate, NaN)"))
    @test occursin("true or false", refused(r, "property!(shown, \"sofa_1\", :flush, \"yes\")"))
    @test occursin("one of inward, outward", refused(r, "property!(shown, \"door_1\", :swing, \"sideways\")"))
    @test occursin("no property called colour", refused(r, "property!(shown, \"kitchen\", :colour, \"red\")"))
    @test occursin("walls from rooms", refused(r, "property!(shown, \"exterior\", :thickness, 300)"))
    @test occursin("no part with the id bedroom", refused(r, "remove!(shown, \"bedroom\")"))
    @test occursin("The room called Galley has the id kitchen", refused(r, "size!(shown, \"Galley\", 3000, 2000)"))
    @test occursin("no room or piece of furniture with the id door_1", refused(r, "size!(shown, \"door_1\", 3000, 2000)"))
    @test occursin("no parameter called depth", refused(r, "set!(shown, \"depth\", 3000)"))
    @test occursin("plain text", refused(r, "set!(shown, \"living_width\", \"4m\\\" }\")"))
    @test v.source == before

    # ArchLang's own finish, which furnishes and adds the sheet's statements
    out = said(r, "finish!(shown)")
    @test occursin("ArchLang made", out) && v.source != before
    said(r, "undo!(shown)")
    @test v.source == before

    # The 3D model
    @test said(r, "see!(shown, \"3d\")") == "The window shows the 3D model now."
    @test v.mode === :plan3d && v.glb_bytes !== nothing
    said(r, "see!(shown, \"2d\")")
    @test v.mode === :plan2d
    @test occursin("\"2d\" or \"3d\"", refused(r, "see!(shown, \"side\")"))

    # ArchLang's skill
    @test startswith(said(r, "reference(shown)"), "[In Ladder:")
    @test occursin("# ArchLang in one prompt", said(r, "reference(shown, \"spec\")"))
    @test said(r, "reference(shown, \"edit-plan\") == reference(shown, \"archlang-edit-plan\") == reference(shown, \"skills/archlang-edit-plan/SKILL.md\")") == "true"
    @test occursin("Edit an existing plan", said(r, "reference(shown, \"edit-plan\")"))
    @test occursin("no part called", refused(r, "reference(shown, \"../agent.jl\")"))

    # Saving, and reading the file again after it changed
    @test occursin("aren't saved", refused(r, "reload!(shown)"))
    said(r, "save!(shown)")
    @test read(path, String) == v.source
    write(path, replace(v.source, "let living_width = 4.8m" => "let living_width = 6m"))
    said(r, "reload!(shown)")
    @test v.result.rooms[1].w ≈ 6000

    # The functions' own module is the agent's, but the module that checks is not
    @test isempty(asked)
    refused(r, "methods(size!).ms[1].module.edit!(shown, \"plan \\\"X\\\" {}\")")
    @test !isempty(asked) && !occursin("plan \"X\"", v.source)
    # A method that the agent gives a function is its own code, which the sandbox checks
    @test said(r, "M = parentmodule(size!); M.size!(v::Int) = v + 1; size!(1)") == "2"
    Repls.close!(r)
  end

  @testset "a plan in a page offers itself while the caret is in it, and leaves the page's values to the page" begin
    path = joinpath(dir, "flat.md")
    write(path, """
    # Flat

    ```sheet
    Living width = 5m
    ```

    ```archlang
    $(rstrip(PLAN))
    ```
    """)
    e = K.build_editor(path)
    fence = findfirst(==("```archlang"), e.buf.lines)
    close = findnext(==("```"), e.buf.lines, fence + 1)
    v = K.block_view(e, "archlang", 1)
    v.first, v.last = fence, close
    K.reread!(v, e.buf.lines[fence+1:close-1])
    @test wait_for(() -> v.result !== nothing && v.result.ok && v.given == Dict("living_width" => "5000mm"); tick=() -> K.block_tick!(v))

    e.buf.caret = (fence + 2, 0)
    @test K.agent_shown(e) === v
    @test occursin("an archlang block of the page", Offer.status(v))

    r = Repls.Repl("Test", dir; shown=() -> v, ask=(action, code) -> false)
    @test said(r, "plan(shown).home") == ":page"
    @test said(r, "only(parameters(shown)).from_page") == "5m"
    # The page gives living_width its value, so the page changes it
    @test occursin("The page gives living_width", refused(r, "set!(shown, \"living_width\", 6000)"))
    @test occursin("parameter living_width, and the page gives it", refused(r, "size!(shown, \"living\", 6000, 4000)"))
    # A change goes in the page's text
    said(r, "property!(shown, \"kitchen\", :label, \"Galley\")")
    @test any(l -> occursin("label \"Galley\"", l), e.buf.lines)
    said(r, "size!(shown, \"bath\", 3200, 2000)")
    @test any(l -> occursin("room id=bath below kitchen align left size 3.2m x 2m", l), e.buf.lines)
    @test occursin("no file of its own", refused(r, "reload!(shown)"))
    @test occursin("only while a window shows the page", refused(r, "undo!(shown)"))
    Repls.close!(r)
  end
finally
  ArchLang.stop_worker!()
  rm(dir; recursive=true, force=true)
end
