# Run with:
#   julia -O0 --project=/Users/jake/Desktop/JuliaLang/Ladder test/thermal_test.jl
@use Test: @testset, @test
@use "../model" PlanResult RoomInfo OpeningInfo
@use "../thermal" Construction Zone Glazing House Steady DesignDay loss design_load outdoor irradiance sunlight simulate energy sun lit bearing eave shared

# The house in Dyad's ThermalHouseDemo (dyad/ThermalHouse.dyad), worked from its own parameters
dyad_house() = begin
  floor, height = 92.9, 2.44
  length = sqrt(floor * 1.25)
  width = length / 1.25
  walls = 2(length + width) * height
  volume = floor * height
  Zone(id="house", label="House", floor=floor, volume=volume,
       walls=1 / (1 / (0.47walls) + 1 / (10walls)), windows=2.2 * 0.15walls, doors=1.2 * 2 * 1.75,
       roof=0.15floor, ground=0.35floor, air=0.5volume * 1.2 / 3600 * 1005,
       capacity=1.2volume * 1005 + (floor + walls) * 0.0127 * 800 * 1000 + floor * 0.019 * 700 * 1600)
end

two_rooms(; north=0.0, roof=[(-600.0, -600.0), (7600.0, -600.0), (7600.0, 3600.0), (-600.0, 3600.0)]) = PlanResult(
  ok=true, north=north, roof=roof,
  rooms=[RoomInfo(id="a", label="A", x=0, y=0, w=4000, h=3000, height=2400, area_m2=12),
         RoomInfo(id="b", label="B", x=4000, y=0, w=3000, h=3000, height=2400, area_m2=9)],
  openings=[OpeningInfo(id="w1", kind="window", x=2000, y=0, width=1500, sill=900, head=2100, exterior=true, room_or_between="a"),
            OpeningInfo(id="d1", kind="door", x=5500, y=3000, width=900, head=2100, exterior=true, room_or_between="exterior / b"),
            OpeningInfo(id="d2", kind="door", x=4000, y=1500, width=800, head=2100, room_or_between="a / b")])

@testset "thermal" begin
  @testset "matches Dyad's ThermalHouseDemo" begin
    house = House(zones=[dyad_house()])
    # TestHouseWinterDesign: 0°C outdoors, a 7500W heater and 500W of people and appliances, from 21.11°C
    run = simulate(house, Steady(0.0); days=7200 / 86400, step=10, start=294.26 - 273.15, gains=[8000.0])
    @test run.time[end] == 7200
    # docs/upgrade-3.5-validation.md records 301.165778263 K at the end
    @test run.temperature[end, 1] + 273.15 ≈ 301.165778263 atol = 0.005
    # TestControlledHouseWinterDesign: a thermostat holds 21.11°C, and Dyad's heater is at 3478W
    # after two hours while its controller still settles. The steady answer is loss × 21.11
    held = simulate(house, Steady(0.0); days=7200 / 86400, start=15.5, heat_to=21.11, capacity=10_000)
    @test held.temperature[end, 1] ≈ 21.11
    @test held.power[end, 1] ≈ loss(house.zones[1]) * 21.11 rtol = 1e-6
    @test held.power[end, 1] ≈ 3478.31 rtol = 0.02
    @test maximum(held.power) == 10_000 # flat out while it warms up from 15.5°C
  end

  @testset "a plan's rooms, walls and openings" begin
    h = House(two_rooms())
    a, b = h.zones
    @test shared(two_rooms().rooms...) == 3000
    @test a.floor == 12 && a.volume ≈ 28.8
    @test a.walls ≈ (11 * 2.4 - 1.5 * 1.2) / (1 / 0.47 + 1 / 10)
    @test a.windows ≈ 2.2 * 1.8 && a.doors == 0
    @test a.roof ≈ 0.15 * 12 && a.ground ≈ 0.35 * 12
    @test a.air ≈ 0.5 * 28.8 * 1.2 * 1005 / 3600
    @test b.walls ≈ (9 * 2.4 - 0.9 * 2.1) / (1 / 0.47 + 1 / 10)
    @test b.doors ≈ 1.2 * 0.9 * 2.1 && b.windows == 0
    @test h.links[1, 2] == h.links[2, 1]
    @test h.links[1, 2] ≈ 1.8 * 3 * 2.4 + (2.0 - 1.8) * 0.8 * 2.1
    @test a.capacity ≈ 1.2 * 1005 * 28.8 + 0.019 * 700 * 1600 * 12 + 0.0127 * 800 * 1000 * (12 + 14 * 2.4)
    g = only(h.glazing)
    @test g.zone == 1 && [g.area, g.sill, g.head, g.eave_height] ≈ [1.8, 0.9, 2.1, 2.4]
    @test g.bearing == 0 && g.eave ≈ 0.6
    @test isempty(h.notes)
    @test design_load(h; inside=20, outside=5) ≈ 15 .* loss.(h.zones)
    # the top of the page faces east when north is to the left
    @test only(House(two_rooms(north=270.0)).glazing).bearing == 90
    @test only(House(two_rooms(roof=NTuple{2,Float64}[])).glazing).eave == 0
    # a doorway with no door lets far more heat through than a closed door
    open = two_rooms()
    open.openings[3] = OpeningInfo(id="o", kind="opening", x=4000, y=1500, width=800, head=2400, room_or_between="a / b")
    @test House(open).links[1, 2] ≈ 1.8 * 3 * 2.4 + (60 - 1.8) * 0.8 * 2.4
    # an L-shaped room is flagged
    odd = two_rooms()
    odd.rooms[1] = RoomInfo(id="a", label="A", x=0, y=0, w=4000, h=3000, height=2400, area_m2=10)
    @test occursin("A is not a rectangle", only(House(odd).notes))
  end

  @testset "the sun" begin
    melbourne = DesignDay(latitude=-37.8, day=355)
    east, north, up = sun(melbourne, 12 * 3600)
    @test abs(east) < 1e-9 && north > 0
    @test asind(up) ≈ 90 - 37.8 + 23.45 atol = 0.1
    @test sun(melbourne, 9 * 3600)[1] > 0 > sun(melbourne, 15 * 3600)[1] # east in the morning
    @test sun(DesignDay(latitude=51.5, day=172), 12 * 3600)[2] < 0 # south of London at noon
    @test bearing((0.0, -1.0), 0.0) == 0 && bearing((1.0, 0.0), 0.0) == 90 && bearing((0.0, 1.0), 90.0) == 90
    @test outdoor(DesignDay(low=10, high=30), 15 * 3600) ≈ 30 && outdoor(DesignDay(low=10, high=30), 3 * 3600) ≈ 10
    winter = DesignDay(latitude=-37.8, day=172)
    noon = 12 * 3600
    facing(b; day=winter, eave=0.0) = irradiance(day, noon, Glazing(bearing=b, eave=eave))
    @test facing(0) > 3facing(180) > 0 # a north window in winter, against one that sees only the sky
    @test irradiance(winter, 0, Glazing()) == 0 # night
    # a 600mm eave shades all of a north window at noon in summer, and little of it in winter
    @test facing(0; day=melbourne, eave=0.6) ≈ facing(180; day=melbourne)
    @test facing(0; eave=0.6) > 0.9facing(0)
    @test lit(Glazing(eave=0.6, eave_height=2.4, sill=0.9, head=2.1), 1.0) ≈ 0.75
    @test eave([(-600.0, -600.0), (7600.0, -600.0), (7600.0, 3600.0), (-600.0, 3600.0)], (7000.0, 1000.0), (1.0, 0.0)) == 600
    h = House(two_rooms())
    @test sunlight(h, winter, noon) ≈ [facing(0; eave=0.6) * 1.8 * 0.6, 0]
  end

  @testset "a run" begin
    h = House(two_rooms())
    # with no weather the two rooms settle to the outdoor temperature
    cold = simulate(h, Steady(5.0); days=20, step=600, start=[25.0, 15.0])
    @test cold.temperature[1, :] == [25, 15]
    @test all(t -> isapprox(t, 5; atol=1e-3), cold.temperature[end, :])
    @test all(diff(cold.temperature[:, 1]) .<= 0)
    # heat one room only: it holds 20°C, and the other sits between it and outdoors
    one = simulate(h, Steady(5.0); days=20, step=600, heat_to=20, capacity=[Inf, 0])
    Ta, Tb = one.temperature[end, :]
    @test Ta ≈ 20 && 5 < Tb < 20
    @test Tb ≈ (h.links[1, 2] * 20 + loss(h.zones[2]) * 5) / (h.links[1, 2] + loss(h.zones[2])) atol = 1e-6
    @test one.power[end, :] ≈ [loss(h.zones[1]) * 15 + h.links[1, 2] * (20 - Tb), 0] atol = 1e-6
    # heat both: each heater gives what its own room loses, as design_load says
    both = simulate(h, Steady(5.0); days=20, step=600, heat_to=20)
    @test both.power[end, :] ≈ design_load(h; inside=20, outside=5) atol = 1e-6
    @test energy(both).cooling == 0 && energy(both).heating > 0
    # a heater that is too small falls short, and a cooler holds the top of the band
    short = simulate(h, Steady(5.0); days=20, step=600, heat_to=20, capacity=100)
    @test all(short.power[end, :] .== 100) && all(short.temperature[end, :] .< 20)
    hot = simulate(h, Steady(35.0); days=20, step=600, heat_to=20, cool_to=25)
    @test hot.temperature[end, :] ≈ [25, 25]
    @test hot.power[end, :] ≈ -10 .* loss.(h.zones) atol = 1e-6
    # people and lights warm a house that drifts
    busy = simulate(h, Steady(5.0); days=20, step=600, gains=5.0)
    @test all(busy.temperature[end, :] .> 5.5)
    # a repeating day repeats after the warm-up, and the sun warms the room with the window more
    day = simulate(h, DesignDay(latitude=-37.8, day=172, low=4, high=14); days=1, warmup=6, step=300)
    @test day.temperature[1, :] ≈ day.temperature[end, :] atol = 0.01
    @test size(day.temperature) == (289, 2) && day.time[end] == 86400
    @test maximum(day.sun[:, 1]) > 300 && all(day.sun[:, 2] .== 0)
    @test maximum(day.temperature[:, 1]) > maximum(day.temperature[:, 2])
    @test day.outdoor[1] ≈ outdoor(DesignDay(low=4, high=14), 0)
  end
end
