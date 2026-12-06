# The parameters of a plan, and what the page gives them: see params.jl
@use Test: @testset, @test
@use "github.com/jkroso/Units.jl" => Units
@use "../params" Param plan_params plan_text page_given given_source moved_back param_rows uses_of sheet_edit julia_name
@use "../lengths" evaluate
@use "../model" PlanResult RoomInfo LintIssue

const PLAN = """
plan "House" {
  units mm
  let living_width = 7m   # the living room
  let depth = 3800
  let names = ["A {x}", "B"]
  let area(w, h) = w * h
  room id=living at (0, 0) size living_width x depth label "{names[0]}"
  room id=kitchen right-of living size living_width / 2 x depth label "Kitchen"
  for i in 0..2 {
    let x = i * 1000
  }
}
"""

value(code) = evaluate(code)[1]
offset(src, words) = first(findfirst(words, src)) - 1

@testset "the parameters of a plan" begin
  @testset "a let of the plan itself is a parameter" begin
    ps = plan_params(PLAN)
    # Not a function, and not the let of a loop
    @test [p.name for p in ps] == ["living_width", "depth", "names"]
    @test [p.code for p in ps] == ["7m", "3800", "[\"A {x}\", \"B\"]"]
    p = ps[1]
    @test PLAN[p.from+1:p.to] == "7m"
    @test PLAN[p.start+1:p.stop] == "  let living_width = 7m   # the living room"
    # A brace in a string opens no block, so a let after it is still the plan's
    @test param_rows(replace(PLAN, "units mm" => "title { project \"{a}\" }\n  let w = 2m")) |> rows -> any(r -> r[1] == "w", rows)
    @test isempty(plan_params("plan \"P\" {\n  room id=a at (0, 0) size 1m x 1m\n}\n"))
    # Words are a value too, and a let in a comment isn't one
    words = "plan \"P\" {\n  let label = \"Living\"  # a room\n  # let gone = 2m\n  let after = 1m\n}\n"
    @test param_rows(words) == [("label", "\"Living\""), ("after", "1m")]
  end

  @testset "the page's value as the plan's code" begin
    @test plan_text(value("6.5m")) == "6500mm"
    @test plan_text(value("1m + 20cm")) == "1200mm"
    @test plan_text(value("3")) == "3"
    @test plan_text(2.5) == "2.5"
    @test plan_text(true) == "true"
    @test plan_text("Studio") == "\"Studio\""
    @test plan_text([value("1m"), value("2m")]) == "[1000mm, 2000mm]"
    # An area, or words that ArchLang would read as code, don't go in
    @test plan_text(value("2m^2")) === nothing
    @test plan_text("a \"b\"") === nothing && plan_text("{x}") === nothing
    @test julia_name("Living width") == "living_width" && julia_name("2nd room") == "_2nd_room"
    # Thermal and rate quantities convert to SI for named fabric parameters, and wrong units are rejected
    @test plan_text(2.5 * Units.m^2 * Units.K / Units.W, "wall_r") == "2.5"
    @test plan_text(4.0 * Units.m^2 * Units.°C / Units.W, "ceiling_r") == "4"
    @test plan_text(4.0 * Units.W / Units.m^2 / Units.K, "window_u") == "4"
    @test plan_text(0.75 / Units.hr, "air_changes") == "0.75"
    @test plan_text(100 * Units.mm, "slab") == "100mm"
    @test plan_text(2.5 * Units.m, "wall_r") === nothing
    @test plan_text(4.0 * Units.W / Units.m^2 / Units.K, "wall_r") === nothing
    @test plan_text(2.5 * Units.m^2 * Units.K / Units.W, "depth") === nothing
  end

  @testset "what the page gives the parameters" begin
    ps = plan_params(PLAN)
    given, notes = page_given(ps, Dict{String,Any}("living_width" => value("6.5m"), "depth" => value("2m^2"), "other" => 1), Set(["names"]))
    @test given == Dict("living_width" => "6500mm")
    @test [(n.name, n.why == "") for n in notes] == [("living_width", true), ("depth", false), ("names", false)]
    @test notes[1].shown == "6.5m"
    @test startswith(notes[2].why, "It isn't a length") && startswith(notes[3].why, "It uses the numbers of this plan")
    # Named fabric parameters accept thermal units without warnings
    fps = plan_params("plan \"P\" {\n  let wall_r = 1.5\n  let window_u = 3.0\n}\n")
    fgiven, fnotes = page_given(fps, Dict{String,Any}("wall_r" => 2.5 * Units.m^2 * Units.K / Units.W, "window_u" => 4.0 * Units.W / Units.m^2 / Units.K))
    @test fgiven == Dict("wall_r" => "2.5", "window_u" => "4")
    @test all(n -> n.why == "", fnotes)
  end

  @testset "the compiler reads the page's values, and the places come back" begin
    text, moves = given_source(PLAN, Dict("living_width" => "6500mm", "depth" => "4m"))
    @test occursin("let living_width = 6500mm   # the living room", text) && occursin("let depth = 4m\n", text)
    # The plan's own text is the same
    @test occursin("size living_width x depth", text)
    # A place after a value is where it is in the plan's own text, and one in a value is in the plan's value
    k = offset(text, "room id=kitchen")
    @test moved_back(moves, k) == offset(PLAN, "room id=kitchen")
    @test moved_back(moves, offset(text, "6500mm") + 3) == offset(PLAN, "7m") + 2
    @test moved_back(moves, 5) == 5
    # A value with new lines in it keeps the lines after it where they were
    many = replace(PLAN, "[\"A {x}\", \"B\"]" => "[\"A\",\n    \"B\"]")
    out, _ = given_source(many, Dict("names" => "[\"C\"]"))
    @test count(==('\n'), out) == count(==('\n'), many)
    # The parts of the plan that the compiler made have their places in the plan's own text
    room = RoomInfo(id="kitchen", span_start=k, span_end=k + 15, size_span_start=k + 40, size_span_end=k + 60)
    res = moved_back(PlanResult(ok=true, rooms=[room], diagnostics=[LintIssue(span_start=k, span_end=k + 1)]), moves)
    w = offset(PLAN, "room id=kitchen")
    @test (res.rooms[1].span_start, res.rooms[1].span_end, res.rooms[1].size_span_start) == (w, w + 15, w + 40)
    @test res.rooms[1].id == "kitchen" && res.diagnostics[1].span_start == w
    @test given_source(PLAN, Dict{String,String}()) == (PLAN, NTuple{4,Int}[])
  end

  @testset "the Parameters panel changes the plan" begin
    rows = param_rows(PLAN)
    # A new code
    src, said = sheet_edit(PLAN, rows, [("living_width", "7m"), ("depth", "4m"), ("names", rows[3][2])])
    @test occursin("  let depth = 4m\n", src) && isempty(said)
    # A new name renames each use, and not the words of a string
    src, _ = sheet_edit(PLAN, rows, [("lw", "7m"), rows[2], rows[3]])
    @test occursin("let lw = 7m   # the living room", src) && occursin("size lw x depth", src) && occursin("size lw / 2 x depth", src)
    @test !occursin("living_width", src)
    # A new row goes after the row over it, and a name with a space becomes Julia's name for it
    src, _ = sheet_edit(PLAN, rows, [rows[1], rows[2], ("Wall height", "2.4m"), rows[3]])
    @test occursin("  let depth = 3800\n  let wall_height = 2.4m\n  let names", src)
    # A row that isn't done changes nothing
    @test sheet_edit(PLAN, rows, [rows..., ("height", ""), ("", "2m")]) == (PLAN, String[])
    # A row taken away takes its let away, unless the plan uses it
    added, _ = sheet_edit(PLAN, rows, [rows..., ("spare", "1m")])
    src, said = sheet_edit(added, param_rows(added), rows)
    @test src == PLAN && isempty(said)
    src, said = sheet_edit(PLAN, rows, rows[2:3])
    @test src == PLAN && said == ["The plan uses living_width, so it stays"]
    # The names in a string's braces are uses
    @test length(uses_of(PLAN, "names")) == 2
    # Two rows with one name change nothing
    src, said = sheet_edit(PLAN, rows, [rows..., ("depth", "1m")])
    @test src == PLAN && said == ["There's a parameter called depth already"]
    # A plan with no parameters gets its first under the line that opens it
    bare = "plan \"P\" {\n  units mm\n  room id=a at (0, 0) size w x 1m\n}\n"
    src, _ = sheet_edit(bare, Tuple{String,String}[], [("w", "2m")])
    @test src == "plan \"P\" {\n  let w = 2m\n  units mm\n  room id=a at (0, 0) size w x 1m\n}\n"
  end
end
