# The year's heating and cooling of a plan in a page: the page names a weather file, EnergyPlus
# runs in the background, and the plan gives the page's sums the loads. These tests use a window
# that isn't on the screen, and run EnergyPlus for about 20 seconds. Run them with:
#   KIP_FROZEN=1 julia -O0 --threads=2,1 --project=/Users/jake/Desktop/JuliaLang/Ladder /Users/jake/Desktop/JuliaLang/ArchLang.lad/test/ladder_year_test.jl
# They are skipped when EnergyPlus is not installed.
@use Test: @test, @testset
@use "github.com/jkroso/MiniFB.jl" Window
@use "github.com/jkroso/UI.jl" px
@use "github.com/jkroso/Units.jl" MJ m
@use "/Users/jake/Desktop/JuliaLang/Ladder/main" => K
@use "/Users/jake/Desktop/JuliaLang/Ladder/test/drive" drive
@use "../main" => ArchLang
@use "../arch_view" ArchView
@use "../view" year_of plan_block_names loaded_weather isweather
@use "../loads" => Yearly
@use "../energyplus" find_energyplus
@use "../model" PlanResult RoomInfo

const PAGE = """
# Studio

```sheet
Weather file = "golden.epw"
Climate zone = 7
Wall r = 2.5m²*K/W
Ceiling r = 4.0m²*K/W
Window u = 4.0W/m²/K
```

```archlang
plan "Studio" {
  let wall_r = 1.5
  room id=living at (0, 0) size 4.6m x 4m label "Living" uses living
  room id=bed right-of living size 3.2m x 4m label "Bed" uses bedroom
  room id=bath below bed size 3.2m x 2m label "Bath" uses bath
  walls from rooms exterior 200 partition 100
  roof overhang 450
  door on living.bottom at center width 900
  door between living and bed at center width 800
  door between bed and bath at center width 800
  window on living.top at center width 1800
  window on bed.top at center width 1200
}
```

```sheet
Heating = studio.heating
Cooling = studio.cooling
Bed heating = studio.rooms.bed.heating
Bath heating = studio.rooms.bath.heating
Each m2 = studio.heating / studio.heated_area
Reference heating = studio.reference.heating
Passes = studio.heating <= studio.reference.heating && studio.cooling <= studio.reference.cooling
```
"""

@testset "the loads in a plan's sums" begin
  res = PlanResult(ok=true, title="House", rooms=[RoomInfo(id="a", label="A", area_m2=12), RoomInfo(id="b", label="B", area_m2=9)])
  bare = only(plan_block_names(res))[2]
  @test !occursin("heating", bare)
  with = only(plan_block_names(res, Yearly.Loads(heating=[1200.4, 0], cooling=[300, 0], heated=12)))[2]
  @test occursin("a = (area = 12m^2", with) && occursin("windows = 0, heating = 1200MJ, cooling = 300MJ)", with)
  @test occursin("heating = 1200MJ, cooling = 300MJ, heated_area = 12m^2)", with) && !occursin("reference", with)
  ref = only(plan_block_names(res, Yearly.Loads(heating=[1200, 0], cooling=[300, 0], heated=12, reference_heating=1500, reference_cooling=280)))[2]
  @test endswith(ref, "heated_area = 12m^2, reference = (heating = 1500MJ, cooling = 280MJ))")
  # loads of another plan, or of a year that failed, are left out
  @test only(plan_block_names(res, Yearly.Loads(heating=[1.0], cooling=[1.0])))[2] == bare
  @test only(plan_block_names(res, Yearly.Loads(error="no")))[2] == bare
end

const program = find_energyplus()
const epw = program === nothing ? "" : joinpath(dirname(realpath(program)), "WeatherData", "USA_CO_Golden-NREL.724666_TMY3.epw")
if isfile(epw)
  ArchLang.start(K)
  dir = mktempdir()
  cp(epw, joinpath(dir, "golden.epw"))
  path = joinpath(dir, "studio.md")
  write(path, PAGE)
  e = K.build_editor(path)
  w = Window(e, size=(1300px, 900px))
  (; frames) = drive(w)
  views() = [n for n in values(e.nodes) if n isa ArchView]
  wait!(pred; n=3000) = (for _ in 1:n; frames(1); pred() && return true; sleep(0.02); end; false)
  page(name) = K.page_values(e)[1][name]

  @testset "a page's weather file gives its plan a year" begin
    @test wait!(() -> !isempty(views()) && only(views()).result !== nothing && only(views()).result.ok)
    v = only(views())
    @test wait!(() -> year_of(v) !== nothing)
    y = year_of(v)
    global first_year = y
    @test isempty(y.error) && length(y.heating) == 3 && y.heating[3] == 0 && all(y.heating[1:2] .> 0)
    @test y.heated ≈ 4.6 * 4 + 3.2 * 4 && y.reference_heating > 0
    # the sums of the page have the loads, with their unit
    @test wait!(() -> haskey(K.page_values(e)[1], "heating"))
    @test page("heating") ≈ round(sum(y.heating)) * MJ && page("cooling") ≈ round(sum(y.cooling)) * MJ
    @test page("bed_heating") ≈ round(y.heating[2]) * MJ && page("bath_heating") == 0MJ
    @test page("reference_heating") ≈ round(y.reference_heating) * MJ
    @test page("each_m2") ≈ round(sum(y.heating)) * MJ / (y.heated * m^2)
    @test page("passes") == (round(sum(y.heating)) <= round(y.reference_heating) && round(sum(y.cooling)) <= round(y.reference_cooling))
    # the page's wall_r, 2.5m²*K/W, is the one that ran (with no parameter warning), and its year is in a file for the next time
    @test !any(t -> t.key isa Tuple && t.key[1] == :archlang_page, K.TOASTS)
    first_key = v.parts[:year][1]
    @test isfile(joinpath(Yearly.folder(), first_key * ".json"))
    # less insulation on the page runs a new year, with more heating. The plan keeps the old loads until then
    before = sum(y.heating)
    i = findfirst(l -> startswith(l, "Wall r"), e.buf.lines)
    K.edit!(e.buf, (i, 0), (i, length(e.buf.lines[i])), "Wall r = 0.5m²*K/W")
    frames(2)
    @test year_of(v) === y
    @test wait!(() -> v.parts[:year][1] != first_key)
    @test sum(year_of(v).heating) > before
    @test wait!(() -> page("heating") ≈ round(sum(year_of(v).heating)) * MJ)
    # the first value again (even as a plain number) is there at once, from this session
    K.edit!(e.buf, (i, 0), (i, length(e.buf.lines[i])), "Wall r = 2.5")
    @test wait!(() -> v.parts[:year][1] == first_key; n=200)
    # a fabric row with no `let` in the plan (Ceiling r) also overrides Fabric and runs a new year
    c = findfirst(l -> startswith(l, "Ceiling r"), e.buf.lines)
    K.edit!(e.buf, (c, 0), (c, length(e.buf.lines[c])), "Ceiling r = 0.5m²*K/W")
    @test wait!(() -> v.parts[:year][1] != first_key)
    @test sum(year_of(v).heating) > before
    K.edit!(e.buf, (c, 0), (c, length(e.buf.lines[c])), "Ceiling r = 4.0m²*K/W")
    @test wait!(() -> v.parts[:year][1] == first_key; n=200)
    # a weather file that isn't there: a toast says so, and the plan has no loads
    j = findfirst(l -> startswith(l, "Weather file"), e.buf.lines)
    K.edit!(e.buf, (j, 0), (j, length(e.buf.lines[j])), "Weather file = \"nowhere.epw\"")
    toasts() = [t for t in K.TOASTS if t.key isa Tuple && t.key[1] == :archlang_year]
    @test wait!(() -> !isempty(toasts()); n=200)
    @test only(toasts()).title == "The year's heating and cooling did not run" && occursin("nowhere.epw", only(toasts()).words)
    @test !isempty(year_of(v).error)
    # with no weather file on the page, the plan has no year and the toast goes
    K.edit!(e.buf, (j, 0), (j, length(e.buf.lines[j])), "Suburb = \"Golden\"")
    @test wait!(() -> year_of(v) === nothing && isempty(toasts()); n=200)
  end

  # A `load` block gets the weather from a web address. The test stands in for the server, so it uses no network
  K.LOAD_CACHE[] = mktempdir()
  asked = String[]
  K.LOAD_GETTER[] = (url, key, out) -> (push!(asked, url); cp(epw, out; force=true); () -> (nokey=false, code=200, type="application/octet-stream", body=out, error=""))
  loaded = joinpath(dir, "loaded.md")
  write(loaded, replace(PAGE, "Weather file = \"golden.epw\"\n" => "", "# Studio\n" => "# Studio\n\n```load\nfrom: https://weather.example/golden.epw\n```\n"))
  e2 = K.build_editor(loaded)
  w2 = Window(e2, size=(1300px, 900px))
  frames2 = drive(w2).frames
  wait2!(pred; n=3000) = (for _ in 1:n; frames2(1); pred() && return true; sleep(0.02); end; false)
  @testset "a load block's weather file gives the plan a year" begin
    views2() = [n for n in values(e2.nodes) if n isa ArchView]
    @test wait2!(() -> !isempty(views2()) && year_of(only(views2())) !== nothing)
    @test asked == ["https://weather.example/golden.epw"]
    y2 = year_of(only(views2()))
    # the same plan and the same weather as the first page's first year, so the loads come from its file
    @test isempty(y2.error) && y2.heating == first_year.heating && y2.reference_heating == first_year.reference_heating
    @test wait2!(() -> haskey(K.page_values(e2)[1], "heating"))
    @test K.page_values(e2)[1]["heating"] ≈ round(sum(y2.heating)) * MJ
    # a load block of rows that are no weather file gives no year
    @test !isweather(path) && isweather(epw) && loaded_weather(e) == ""
  end
  K.LOAD_GETTER[] = K.get_rows
else
  @info "EnergyPlus is not installed, so its tests did not run"
end
