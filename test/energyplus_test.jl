# Run with:
#   julia -O0 --project=/Users/jake/Desktop/JuliaLang/Ladder test/energyplus_test.jl
# The last set runs EnergyPlus itself, for about 10 seconds. It is skipped when EnergyPlus is not installed.
@use Test: @testset, @test, @test_throws
@use "github.com/jkroso/Units.jl" => Units
@use "../model" PlanResult RoomInfo OpeningInfo
@use "../reference" reference glazing verify overhang sector ceiling_r wall_r
@use "../report" report commas
@use Dates: Date
@use "../energyplus" Fabric Year epjson energyplus find_energyplus loads conditioned kind passes occupancy schedule sides upright LIVING_WEEKDAY BEDROOM_HOURS

two_rooms(; north=0.0, opening="door", head=2100, width=800) = PlanResult(
  ok=true, title="Two rooms", north=north, roof=[(-600.0, -600.0), (7600.0, -600.0), (7600.0, 3600.0), (-600.0, 3600.0)],
  rooms=[RoomInfo(id="a", label="A", x=0, y=0, w=4000, h=3000, height=2400, area_m2=12, uses=["living", "kitchen"]),
         RoomInfo(id="b", label="B", x=4000, y=0, w=3000, h=3000, height=2400, area_m2=9, uses=["bedroom"]),
         RoomInfo(id="c", label="C", x=4000, y=3000, w=3000, h=1500, height=2400, area_m2=4.5, uses=["bath"])],
  openings=[OpeningInfo(id="w1", kind="window", x=2000, y=0, width=1500, sill=900, head=2100, exterior=true, room_or_between="a"),
            OpeningInfo(id="d1", kind="door", x=2000, y=3000, width=900, head=2100, exterior=true, room_or_between="exterior / a"),
            OpeningInfo(id="d2", kind=opening, x=4000, y=1500, width=width, head=head, room_or_between="a / b"),
            OpeningInfo(id="d3", kind="door", x=5500, y=3000, width=800, head=2100, room_or_between="b / c")])

points(s) = [(v["vertex_x_coordinate"], v["vertex_y_coordinate"], v["vertex_z_coordinate"]) for v in s["vertices"]]
cross(a, b) = (a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1])
"The way a surface faces, with a length of its area: EnergyPlus reads the corners anticlockwise from outside"
facing(p) = reduce((a, b) -> a .+ b, [cross(p[k] .- p[1], p[k+1] .- p[1]) for k in 2:length(p)-1]) ./ 2
size_of(s) = hypot(facing(points(s))...)

@testset "energyplus" begin
  @testset "the code's tables" begin
    @test occupancy(80) == (41.2, 36.2) && occupancy(100) == (41.2, 36.2) && occupancy(500) == (89.0, 12.7)
    @test all(occupancy(112.5) .≈ ((41.2 + 44.3) / 2, (36.2 + 34.7) / 2))
    @test LIVING_WEEKDAY[[6, 7, 9, 11, 17, 22, 24]] == [0, 0.3, 1, 0.5, 1, 0.3, 0]
    @test BEDROOM_HOURS[[1, 9, 10, 18, 19, 24]] == [1, 1, 0, 0, 1, 1]
    data = [d["field"] for d in schedule(LIVING_WEEKDAY, zeros(24))["data"]]
    @test length(data) == 1 + 2 * 49 && data[1:4] == ["Through: 12/31", "For: Weekdays", "Until: 01:00", 0.0]
    @test data[51] == "For: AllOtherDays" && data[end-1] == "Until: 24:00"
    @test kind.(two_rooms().rooms) == [:living, :bedroom, :service]
    @test kind(RoomInfo(id="x")) == :living
  end

  @testset "a plan as a model" begin
    model, notes = epjson(two_rooms(); climate_zone=6)
    @test isempty(notes)
    @test sort(collect(keys(model["Zone"]))) == ["a", "b", "c", "roof space"]
    surfaces = model["BuildingSurface:Detailed"]
    # every surface faces out of its room
    for (name, out) in ("a top 1" => (0, 1, 0), "a left 1" => (-1, 0, 0), "a bottom 1" => (0, -1, 0), "b right 1" => (1, 0, 0),
                        "a ceiling" => (0, 0, 1), "roof space over a" => (0, 0, -1), "roof over a" => (0, 0, 1), "a floor" => (0, 0, -1), "a > b 1" => (1, 0, 0), "b > a 1" => (-1, 0, 0), "b > c 1" => (0, -1, 0))
      n = facing(points(surfaces[name]))
      @test all(isapprox.(n ./ hypot(n...), out; atol=1e-9))
    end
    @test size_of(surfaces["a top 1"]) ≈ 4 * 2.4 && size_of(surfaces["a floor"]) ≈ 12 && size_of(surfaces["roof over a"]) ≈ 12
    @test points(surfaces["a top 1"])[1] == (4.0, 0.0, 2.4) # the top left corner, seen from the north
    outside = sum(size_of(s) for (name, s) in surfaces if s["zone_name"] == "a" && s["outside_boundary_condition"] == "Outdoors" && s["surface_type"] == "Wall")
    @test outside ≈ (4 + 3 + 4) * 2.4
    # the walls between rooms pair up, and each pair is one piece of wall
    between = [(name, s) for (name, s) in surfaces if s["outside_boundary_condition"] == "Surface" && s["surface_type"] == "Wall"]
    @test length(between) == 4
    for (name, s) in between
      other = surfaces[s["outside_boundary_condition_object"]]
      @test other["outside_boundary_condition_object"] == name
      @test other["construction_name"] == s["construction_name"] == "Partition"
      @test size_of(other) ≈ size_of(s)
      @test sort(points(other)) == sort(points(s))
    end
    @test surfaces["a floor"]["outside_boundary_condition"] == "Foundation"
    # the roof space is a zone over every room, under a roof at its mean height
    roof, ceiling, under = surfaces["roof over a"], surfaces["a ceiling"], surfaces["roof space over a"]
    @test (roof["zone_name"], roof["sun_exposure"], roof["construction_name"]) == ("roof space", "SunExposed", "Roof")
    @test all(p -> p[3] ≈ 2.4 + 0.8, points(roof)) && all(p -> p[3] == 2.4, points(ceiling))
    @test (ceiling["outside_boundary_condition_object"], under["outside_boundary_condition_object"]) == ("roof space over a", "a ceiling")
    @test (ceiling["construction_name"], under["zone_name"], under["construction_name"]) == ("Ceiling", "roof space", "Roof space floor")
    @test model["Construction"]["Ceiling"] == Dict("outside_layer" => "Ceiling insulation", "layer_2" => "Plasterboard")
    @test model["Construction"]["Roof space floor"] == Dict("outside_layer" => "Plasterboard", "layer_2" => "Ceiling insulation")
    @test model["Zone"]["roof space"]["volume"] ≈ 25.5 * 0.8
    @test model["ZoneInfiltration:DesignFlowRate"]["roof space air"]["air_changes_per_hour"] == 2
    flat, _ = epjson(two_rooms(); fabric=Fabric(roof_space=0.0))
    @test !haskey(flat["Zone"], "roof space") && flat["BuildingSurface:Detailed"]["a roof"]["construction_name"] == "Flat roof"
    @test all(p -> p[3] == 2.4, points(flat["BuildingSurface:Detailed"]["a roof"]))
    # what covers each room's slab: a living room, a bedroom and a bathroom
    @test [surfaces["$r floor"]["construction_name"] for r in "abc"] == ["Slab with timber", "Slab with carpet", "Slab with tiles"]
    @test model["Construction"]["Slab with carpet"] == Dict("outside_layer" => "Concrete", "layer_2" => "Floor carpet")
    @test model["Material"]["Floor carpet"]["thickness"] / model["Material"]["Floor carpet"]["conductivity"] ≈ 0.2
    @test !haskey(model["Foundation:Kiva"]["Ground"], "exterior_vertical_insulation_material_name")
    warm, odd = epjson(two_rooms(); fabric=Fabric(under_slab_r=0.64, slab_edge_r=1.0, living_floor="bare", wet_floor="cork", roofing="metal"))
    @test warm["Construction"]["Bare slab"] == Dict("outside_layer" => "Under-slab insulation", "layer_2" => "Concrete")
    @test warm["Material"]["Under-slab insulation"]["thickness"] ≈ 0.64 * 0.03 && warm["Material"]["Slab edge insulation"]["thickness"] ≈ 0.03
    @test warm["Foundation:Kiva"]["Ground"]["exterior_vertical_insulation_material_name"] == "Slab edge insulation"
    @test warm["BuildingSurface:Detailed"]["c floor"]["construction_name"] == "Bare slab" && any(contains("\"cork\""), odd)
    @test warm["Material"]["Roofing"]["conductivity"] == 45
    # a window opens: half of its 1.5m by 1.2m, and it faces north
    opens = model["ZoneVentilation:WindandStackOpenArea"]
    @test collect(keys(opens)) == ["w1 opens"] # the solid door d1 is not a window
    @test (opens["w1 opens"]["zone_or_space_name"], opens["w1 opens"]["opening_area"], opens["w1 opens"]["effective_angle"]) == ("a", 0.9000000000000001, 0)
    @test (opens["w1 opens"]["minimum_indoor_temperature"], opens["w1 opens"]["delta_temperature"], opens["w1 opens"]["height_difference"]) == (24, 1, 0.6000000000000001)
    @test only(values(epjson(two_rooms(north=90.0))[1]["ZoneVentilation:WindandStackOpenArea"]))["effective_angle"] == 270
    @test !haskey(epjson(two_rooms(); fabric=Fabric(opening_share=0.0))[1], "ZoneVentilation:WindandStackOpenArea")
    edges = model["SurfaceProperty:ExposedFoundationPerimeter"]
    @test edges["a floor edge"]["total_exposed_perimeter"] ≈ 11 && edges["c floor edge"]["total_exposed_perimeter"] ≈ 6
    # the window and the outside door
    w = model["FenestrationSurface:Detailed"]["w1"]
    @test (w["building_surface_name"], w["surface_type"], w["construction_name"]) == ("a top 1", "Window", "Window")
    @test [w["vertex_$(k)_x_coordinate"] for k in 1:4] == [2.75, 2.75, 1.25, 1.25]
    @test [w["vertex_$(k)_z_coordinate"] for k in 1:4] == [2.1, 0.9, 0.9, 2.1] && all(w["vertex_$(k)_y_coordinate"] == 0 for k in 1:4)
    d = model["FenestrationSurface:Detailed"]["d1"]
    @test (d["building_surface_name"], d["surface_type"], d["construction_name"]) == ("a bottom 1", "Door", "Outside door")
    eave = model["Shading:Overhang"]["w1 eave"]
    @test eave["depth"] ≈ 0.6 && eave["height_above_window_or_door"] ≈ 0.3 && eave["window_or_door_name"] == "w1"
    @test model["Building"]["Two rooms"]["north_axis"] == 0
    @test epjson(two_rooms(north=90.0))[1]["Building"]["Two rooms"]["north_axis"] == 270
    # only the habitable rooms have a heater, a cooler and people
    @test sort(collect(keys(model["ZoneHVAC:IdealLoadsAirSystem"]))) == ["a air", "b air"]
    @test model["ZoneControl:Thermostat"]["b thermostat"]["control_1_name"] == "Bedroom settings"
    @test model["ZoneHVAC:IdealLoadsAirSystem"]["b air"]["heating_availability_schedule_name"] == "Bedroom hours"
    @test model["Schedule:Constant"]["Cool living rooms to"]["hourly_value"] == 26
    @test epjson(two_rooms(); climate_zone=2)[1]["Schedule:Constant"]["Cool living rooms to"]["hourly_value"] == 27
    gains = model["OtherEquipment"]
    people = 21 / 41.2
    @test gains["a people"]["design_level"] ≈ people * 105 && gains["b people"]["design_level"] ≈ people * 75
    @test gains["a appliances"]["design_level"] ≈ 450 && gains["a lights"]["design_level"] ≈ 48 && gains["a cooking"]["design_level"] ≈ 36.2 * 12
    @test !haskey(gains, "b appliances") && !any(startswith("c "), keys(gains))
    @test length(model["ZoneInfiltration:DesignFlowRate"]) == 4
    @test model["ZoneInfiltration:DesignFlowRate"]["c leaks"]["air_changes_per_hour"] == 0.75
    # the fabric
    @test model["Material:NoMass"]["Wall insulation"]["thermal_resistance"] == 2.5
    light, _ = epjson(two_rooms(); fabric=Fabric(cladding="light", wall_r=1.5, window_u=2.0, slab=0.15))
    @test light["Construction"]["Outside wall"]["outside_layer"] == "Cladding"
    @test light["Material:NoMass"]["Wall insulation"]["thermal_resistance"] == 1.5
    @test light["WindowMaterial:SimpleGlazingSystem"]["Glazing"]["u_factor"] == 2.0 && light["Material"]["Concrete"]["thickness"] == 0.15
  end

  @testset "a doorway with no door" begin
    model, _ = epjson(two_rooms(opening="opening", head=2100, width=600))
    surfaces = model["BuildingSurface:Detailed"]
    # the wall between a and b is now four pieces: wall, doorway, the wall over the doorway, wall
    @test [size_of(surfaces["a > b $k"]) for k in 1:4] ≈ [1.2 * 2.4, 0.6 * 2.1, 0.6 * 0.3, 1.2 * 2.4]
    @test surfaces["a > b 2"]["construction_name"] == surfaces["b > a 2"]["construction_name"] == "a to b doorway 2"
    @test surfaces["a > b 3"]["construction_name"] == "Partition"
    air = model["Construction:AirBoundary"]["a to b doorway 2"]
    @test air["air_exchange_method"] == "SimpleMixing"
    @test air["simple_mixing_air_changes_per_hour"] ≈ 0.04 * 0.6 * 2.1 * 3600 / (9 * 2.4)
    wide, _ = epjson(two_rooms(opening="opening", head=2400, width=2000))
    @test wide["Construction:AirBoundary"]["a to b doorway 2"]["simple_mixing_air_changes_per_hour"] == 10 # the most the model lets through
    @test !haskey(wide["BuildingSurface:Detailed"], "a > b 4") # a doorway to the ceiling has no wall over it
    @test !haskey(epjson(two_rooms())[1], "Construction:AirBoundary") # a door is a wall
  end

  @testset "the fabric in a plan's own text" begin
    f = Fabric("""
    plan "P" {
      let wall_r = 1.5
      let cladding = "light"
      let window_shgc = 0.4
      let slab = 150mm
      let eaves = 600mm
    }
    """)
    @test (f.wall_r, f.cladding, f.window_shgc, f.slab) == (1.5, "light", 0.4, 0.15)
    @test f.ceiling_r == Fabric().ceiling_r
    @test Fabric("plan \"P\" {\n}\n"; base=Fabric(ceiling_r=6.0)).ceiling_r == 6
    # From a page's sheet values, with Units.jl quantities or plain numbers
    vals = Dict{String,Any}(
      "wall_r" => 3.0 * Units.m^2 * Units.K / Units.W,
      "ceiling_r" => 5.5 * Units.m^2 * Units.°C / Units.W,
      "window_u" => 2400 * Units.mW / Units.m^2 / Units.K,
      "window_shgc" => 45 * Units.Percent,
      "slab" => 120 * Units.mm,
      "air_changes" => 0.5 / Units.hr,
      "cladding" => "light",
      "under_slab_r" => 2.0 * Units.m,  # wrong dimension: ignored
      "roof_space" => 1.2 * Units.m,
    )
    p = Fabric(vals; base=f, skip=Set(["roof_space"]))
    @test p.wall_r ≈ 3.0 && p.ceiling_r ≈ 5.5 && p.window_u ≈ 2.4 && p.window_shgc ≈ 0.45
    @test p.slab ≈ 0.12 && p.air_changes ≈ 0.5 && p.cladding == "light"
    @test p.under_slab_r == f.under_slab_r && p.roof_space == f.roof_space
  end

  @testset "the reference house of climate zone 7" begin
    # Table 13.2.3h and 13.2.3q
    @test (ceiling_r(0.2), ceiling_r(0.3), ceiling_r(0.6), ceiling_r(0.7), ceiling_r(0.99)) == (5.0, 4.5, 4.0, 3.5, 3.5)
    @test ceiling_r(0.5; vented=true) == 4.5 && ceiling_r(0.7; vented=true) == 4.0 && ceiling_r(0.5; flat=true) == 4.0
    @test ceiling_r(0.23) == 5.0 && ceiling_r(0.2301) == 4.5 # a band takes its top edge
    # Table 13.2.5m, and R0.3 more for a light wall
    @test wall_r(0.6, 600, 2.7) == 2.0 && wall_r(0.6, 600, 2.4) == 2.5 && wall_r(0.3, 0, 3.6) == 2.4 && wall_r(0.8, 1200, 3.6) == 2.4
    @test wall_r(0.6, 450, 2.4) == 2.0 && wall_r(0.6, 451, 2.4) == 2.5 && wall_r(0.5, 300, 3.0) == 2.0
    @test wall_r(0.6, 600, 2.7; light=true) ≈ 2.3
    @test_throws ErrorException wall_r(0.6, 900, 2.4) # the table permits no such wall
    @test_throws ErrorException wall_r(0.9, 0, 2.4)
    # Figure 13.3.2a: north is from just past 337.5° to 22.5°
    @test sector.((0, 22.5, 22.6, 90, 180, 270, 337.5, 337.6, 359)) == (1, 1, 2, 3, 5, 7, 8, 1, 1)
    # the plan's eave is 600mm from the walls' centrelines, and the walls here have no thickness
    plan = two_rooms()
    @test overhang(plan) == 600
    g = glazing(plan)
    w = only(g.windows) # the north window of the living room: 1.5m by 1.2m, under an eave 300mm above its top
    @test (w.id, w.sector) == ("w1", :north) && w.area ≈ 1.8 && w.shade ≈ 0.6 / (2.4 - 0.9)
    north_summer, north_winter = 0.44, 1.46 # Tables 13.3.3p and 13.3.2n at P/H 0.4
    @test g.summer ≈ 1.8 * north_summer && g.winter ≈ 1.8 * north_winter && g.conductance ≈ 1.8 * 1.30
    @test g.floor ≈ 25.5 && g.opening ≈ 0.9 / 25.5 && g.allowed ≈ 25.5 * 0.0762
    @test g.shgc == 0.7 # the summer rule would allow more, and the code stops at 0.7
    @test g.u ≈ 7.02 * 0.7 * north_winter / 1.30
    # a bedroom's window, on a tiled floor, with the eave more than 500mm over the glass
    bed = two_rooms()
    bed.rooms[1] = RoomInfo(id="a", label="A", x=0, y=0, w=4000, h=3000, height=3000, area_m2=12, uses=["bedroom"])
    gb = glazing(bed, Fabric(bedroom_floor="tiles"))
    @test only(gb.windows).shade ≈ 0.3 / 2.1
    summer, winter = 0.84 + (0.68 - 0.84) * (0.3 / 2.1 - 0.1) / 0.1, 1.81 + (1.70 - 1.81) * (0.3 / 2.1 - 0.1) / 0.1
    @test gb.summer ≈ 1.8 * summer * 0.40 * 0.85 && gb.winter ≈ 1.8 * winter * 0.60 * 1.22 * 1.03 && gb.conductance ≈ 1.8 * 1.08 * 1.30 * 0.60
    # the reference house keeps the plan's own choices, and takes the code's insulation and glass
    mine = Fabric(wall_r=4.0, ceiling_r=6.0, window_u=2.0, window_shgc=0.4, roof_absorptance=0.3, cladding="light", wet_floor="vinyl")
    ref = reference(plan, mine)
    @test (ref.ceiling_r, ref.wall_r, ref.under_slab_r, ref.slab_edge_r) == (4.5, 2.8, 0.64, 0.64) # a 2.4m wall under a 600mm overhang is R2.5
    @test ref.window_shgc == 0.7 && ref.window_u ≈ g.u
    @test (ref.cladding, ref.roof_absorptance, ref.wet_floor, ref.air_changes, ref.opening_share) == ("light", 0.3, "vinyl", 0.75, 0.5)
    @test reference(plan, Fabric(roof_space=0.0, roof_absorptance=0.5)).ceiling_r == 4.0
    @test_throws ErrorException reference(plan, mine; climate_zone=6)
  end

  @testset "a note for what the model guesses" begin
    plan = two_rooms()
    plan.rooms[3] = RoomInfo(id="c", label="C", x=4000, y=3000, w=3000, h=1500, height=2400, area_m2=3.0)
    _, notes = epjson(plan)
    @test any(contains("C is not a rectangle"), notes)
    @test any(contains("C says no use"), notes)
  end

  program = find_energyplus()
  weather = program === nothing ? "" : joinpath(dirname(realpath(program)), "WeatherData", "USA_CO_Golden-NREL.724666_TMY3.epw")
  if isfile(weather)
    @testset "a year in EnergyPlus" begin
      north = energyplus(two_rooms(), weather)
      @test isempty(north.notes) # EnergyPlus found nothing severe
      @test occursin("0 Severe Errors", read(joinpath(north.folder, "eplusout.end"), String))
      @test north.rooms == ["A", "B", "C"] && north.kinds == [:living, :bedroom, :service]
      @test size(north.temperature) == (8760, 3) && length(north.outdoor) == 8760
      @test -30 < minimum(north.outdoor) < 0 && 30 < maximum(north.outdoor) < 45 # Golden, Colorado
      @test all(north.heating[1:2] .> 0) && all(north.cooling[1:2] .> 0) && north.heating[3] == north.cooling[3] == 0
      @test conditioned(north) == 21 && loads(north).heating ≈ sum(north.heating) / 21
      @test isfile(joinpath(north.folder, "eplustbl.htm")) && isfile(joinpath(north.folder, "house.epJSON"))
      # EnergyPlus reads each wall's direction as the plan draws it
      eio = read(joinpath(north.folder, "eplusout.eio"), String)
      azimuth(name) = parse(Float64, split(only(filter(startswith("HeatTransfer Surface,$name,"), strip.(split(eio, '\n')))), ',')[13])
      @test (azimuth("W1"), azimuth("A LEFT 1"), azimuth("B RIGHT 1"), azimuth("A BOTTOM 1")) == (0, 270, 90, 180)
      # Golden is north of the equator, so the window does more good when it faces south
      south = energyplus(two_rooms(north=180.0), weather)
      turned = read(joinpath(south.folder, "eplusout.eio"), String)
      @test occursin(r"HeatTransfer Surface,W1,Window,A TOP 1,[^\n]*,180\.00,90\.00,", turned)
      @test south.heating[1] < north.heating[1]
      # more insulation and better glass need less heating, and pass against the house as it was
      better = energyplus(two_rooms(), weather; fabric=Fabric(wall_r=4.0, ceiling_r=7.0, window_u=2.0))
      @test sum(better.heating) < sum(north.heating)
      @test passes(north, north) && passes(better, north; climate_zone=8) && !passes(north, better; climate_zone=8)
      # shut windows need more cooling, and a carpet on the slab needs more heating than a bare slab
      shut = energyplus(two_rooms(), weather; fabric=Fabric(opening_share=0.0))
      @test sum(shut.cooling) > sum(north.cooling)
      # a well insulated house passes against its reference house, and a bare one fails
      good = verify(two_rooms(), weather; fabric=Fabric(wall_r=4.0, ceiling_r=7.0, window_u=2.0, under_slab_r=1.0, slab_edge_r=1.0))
      @test good.heating && good.passes && good.fabric.wall_r == 2.5 && good.fabric.under_slab_r == 0.64
      @test sum(good.designed.heating) < sum(good.reference.heating)
      @test basename(good.designed.folder) == "designed" && basename(good.reference.folder) == "reference" && dirname(good.designed.folder) == dirname(good.reference.folder)
      # the page for a building surveyor
      made = Fabric(wall_r=4.0, ceiling_r=7.0, window_u=2.0, under_slab_r=1.0, slab_edge_r=1.0)
      page = report(good, two_rooms(), weather; fabric=made, day=Date(2026, 12, 5))
      @test startswith(page, "# Two rooms: heating and cooling against a reference house\n\nArchLang made this page on 5 December 2026, with EnergyPlus ")
      @test occursin("**The house passes.**", page) && occursin("| Heating | $(commas(sum(good.designed.heating))) MJ | $(commas(sum(good.reference.heating))) MJ | Pass |", page)
      @test occursin("| Place in the weather file | Denver Centennial  Golden   Nr, CO, USA |", page) && occursin("| Latitude and longitude | 39.740°, -105.180° |", page) && occursin("| Climate zone of the code | 7 |", page)
      @test occursin("| Outside walls | Brick veneer, R4.0 | R2.5 | Table 13.2.5m: a 2.4 m wall with a solar absorptance of 0.6, under a 600 mm overhang |", page)
      @test occursin("| Insulation under the slab | R1.0 | R0.64 | Clause 13.2.6(5) |", page)
      @test occursin("| w1 | A | 1.80 | North | ", page) && occursin("| C | Not heated | 4.5 |  |  |  |  |", page)
      @test occursin("The model and EnergyPlus gave no notes.", page) && !occursin("NaN", page) && !occursin("nothing", page)
      dir = mktempdir()
      plain = "plan \"Hut\" {\n  room id=a at (0, 0) size 4m x 3m label \"Living\" uses living\n  room id=b right-of a size 3m x 3m label \"Bed\" uses bedroom\n  walls from rooms exterior 200 partition 100\n  roof overhang 600\n  window on a.top at center width 1500\n  window on b.top at center width 1200\n  door on a.bottom at center width 900\n  door between a and b at center width 800\n}\n"
      hut = report(joinpath(dir, "hut.md"), plain, weather; day=Date(2026, 12, 5))
      @test hut.designed.rooms == ["Living", "Bed"]
      written = read(joinpath(dir, "hut.md"), String)
      @test startswith(written, "# Hut: heating and cooling") && occursin("The folder `hut files` beside this page", written)
      @test all(isfile(joinpath(dir, "hut files", house, f)) for house in ("designed", "reference"), f in ("house.epJSON", "eplustbl.htm", "eplusout.err"))
      @test commas(1234567.4) == "1,234,567" && commas(999) == "999" && commas(0.2) == "0"
      bare = verify(two_rooms(), weather; fabric=Fabric(wall_r=0.5, ceiling_r=1.0))
      @test !bare.heating && !bare.passes
      @test_throws ErrorException energyplus(two_rooms(), "/no/such/file.epw")
    end
  else
    @info "EnergyPlus is not installed, so its tests did not run"
  end
end
