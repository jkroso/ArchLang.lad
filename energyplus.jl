#=
A plan as an EnergyPlus model, and a year of EnergyPlus's results as an object.

EnergyPlus (energyplus.net) is the US Department of Energy's building energy program. It
meets ANSI/ASHRAE Standard 140, which Australia's National Construction Code asks of the
calculation method in H6V2, "Verification using a reference building". That method compares
the heating load and the cooling load of the house as designed with those of a reference
house that has the same plan and the code's own insulation and glazing. So `epjson` runs
the house the way H6V2(3) says both houses must be run: its thermostat settings, its hours
of heating and cooling, its occupants and its heat from lights, cooking and appliances.

The tables below are NCC 2022 Volume Two, H6V2, as the ABCB's site showed them on
5 December 2026. Check them against the code before you rely on a result.
=#
@use "github.com/jkroso/Prospects.jl" @def
@use "github.com/jkroso/JSON.jl" json parse_json
@use "github.com/jkroso/Units.jl" => Units
@use "./model" PlanResult RoomInfo OpeningInfo
@use "./thermal" eave glazed bearing
@use "./params" plan_params FABRIC_UNITS in_unit
@use "./lengths" archlang julia_code
@use "./engine" compile_sync

"""
What the house is built from. An R-value is in m²·K/W, so a bigger number is more insulation.
The defaults are an example of a brick veneer house on a slab. They are not the code's values.
"""
@def struct Fabric
  # "brick" is a brick veneer wall. "light" is weatherboards or sheet on a frame
  cladding::String = "brick"
  # The insulation in the outside walls
  wall_r::Float64 = 2.5
  # The insulation over the ceiling
  ceiling_r::Float64 = 4.0
  # The share of sunlight that the roof and the walls take in: 0.3 is a light colour, 0.9 is dark
  roof_absorptance::Float64 = 0.6
  wall_absorptance::Float64 = 0.6
  # The thickness of the concrete slab that the house sits on, in metres
  slab::Float64 = 0.1
  # A whole window, with its frame: W/(m²·K), and the share of the sun on it that comes in
  window_u::Float64 = 4.0
  window_shgc::Float64 = 0.6
  # How many times an hour leaks replace a room's air. H6V2(3)(t) sets 0.75
  air_changes::Float64 = 0.75
  # "tiles" or "metal" on the roof
  roofing::String = "tiles"
  # The mean height of the space between the ceiling and the roof, in metres. 0 is a flat roof with no space
  roof_space::Float64 = 0.8
  # How many times an hour outdoor air replaces the air of the roof space
  roof_air_changes::Float64 = 2.0
  # Insulation under the slab, and around its edge to 300mm below the ground
  under_slab_r::Float64 = 0.0
  slab_edge_r::Float64 = 0.0
  # What covers the slab: "bare", "tiles", "vinyl", "timber" or "carpet". A wet room is a bathroom or a laundry
  living_floor::String = "timber"
  bedroom_floor::String = "carpet"
  wet_floor::String = "tiles"
  # The share of each window that opens when a room is warm and it is cooler outdoors. 0 keeps the windows shut
  opening_share::Float64 = 0.5
end

"Parse a numeric code string from a plan's `let`, allowing lengths (like `100mm`) for metre fields"
fabric_code(name::Symbol, code::AbstractString) = begin
  fieldtype(Fabric, name) == String && return String(strip(code, '"'))
  v = tryparse(Float64, code)
  v === nothing || return isfinite(v) ? v : nothing
  if get(FABRIC_UNITS, name, nothing) === Units.m
    ex = try Meta.parse(julia_code(code)) catch; return nothing end
    parsed = archlang(ex)
    return parsed === nothing || !isfinite(parsed.value) ? nothing : parsed.value / 1000
  end
  nothing
end

"""
Convert a value `x` from a page sheet to what `Fabric`'s field `name` holds, or nothing when
it has the wrong kind or unit. Plain numbers pass through as SI; a `Units.jl` quantity converts
to the field's SI unit (`m²·K/W`, `W/(m²·K)`, `m`, or `1/hr`).
"""
fabric_value(name::Symbol, x) = begin
  name in fieldnames(Fabric) || return nothing
  fieldtype(Fabric, name) == String && return x isa AbstractString ? String(strip(x)) : nothing
  x isa Bool && return nothing
  unit = get(FABRIC_UNITS, name, nothing)
  if x isa Units.ScalingUnit
    unit === nothing && isfinite(Float64(x)) ? Float64(x) : nothing
  elseif x isa Units.Unit
    in_unit(x, unit)
  elseif x isa Real && isfinite(x)
    Float64(x)
  else
    nothing
  end
end

"""
The fabric that a plan's own text sets. A plan sets a part of it with a parameter of the same
name, like `let wall_r = 2.5` or `let cladding = "light"`. The page can then give that
parameter another value, as it can any parameter. What the plan leaves out comes from `base`.
"""
Fabric(source::AbstractString; base::Fabric=Fabric()) = begin
  set = Dict{Symbol,Any}()
  for p in plan_params(source)
    name, code = Symbol(p.name), strip(p.code)
    name in fieldnames(Fabric) || continue
    value = fabric_code(name, code)
    value === nothing || (set[name] = value)
  end
  isempty(set) ? base : Fabric(; (k => get(set, k, getfield(base, k)) for k in fieldnames(Fabric))...)
end

"""
The fabric with overrides from a page's sheet values `values` (keyed by Julia name, like
`"wall_r"`), falling back to `base` and ignoring names in `skip`. Accepts plain SI numbers or
`Units.jl` quantities with matching dimensions.
"""
Fabric(values::AbstractDict; base::Fabric=Fabric(), skip=()) = begin
  set = Dict{Symbol,Any}()
  for k in fieldnames(Fabric)
    s = String(k)
    (s in skip || !haskey(values, s)) && continue
    v = fabric_value(k, values[s])
    v === nothing || (set[k] = v)
  end
  isempty(set) ? base : Fabric(; (k => get(set, k, getfield(base, k)) for k in fieldnames(Fabric))...)
end

# H6V2a. The hours a room's heater and cooler may run: 1 is the hour that ends at 1am, 24 the hour that ends at midnight
const LIVING_HOURS = [h in 7:23 for h in 1:24]
const BEDROOM_HOURS = [!(h in 10:18) for h in 1:24]
"Spread a list of (hours, value) over the 24 hours of a day"
day(parts...) = (v = zeros(24); for (hours, x) in parts; v[hours] .= x; end; v)
# H6V2c. The share of the occupants who are in a room
const LIVING_WEEKDAY = day(7:8 => 0.3, 9:10 => 1, 11:16 => 0.5, 17:21 => 1, 22:23 => 0.3)
const LIVING_WEEKEND = day(7:9 => 0.3, 10:13 => 1, 14:18 => 0.5, 19:22 => 1, 23:23 => 0.3)
const BEDROOM_PEOPLE = day(1:6 => 1, 7:9 => 0.5, 19:21 => 0.5, 22:24 => 1)
# H6V2d. The share of the lights, the cooking and the appliances that is on
const LIGHTING = day(7:8 => 0.1, 9:9 => 0.05, 18:18 => 0.2, 19:19 => 0.3, 20:20 => 0.35, 21:21 => 0.3, 22:22 => 0.25, 23:23 => 0.15)
const COOKING = day(7:7 => 0.05, 8:9 => 0.1, 10:12 => 0.15, 13:16 => 0.2, 17:17 => 0.25, 18:18 => 0.4, 19:20 => 0.8, 21:21 => 0.4, 22:22 => 0.2, 23:23 => 0.1, 24:24 => 0.05)
const APPLIANCES = day(1:1 => 0.45, 2:6 => 0.4, 7:7 => 0.5, 8:8 => 0.7, 9:9 => 0.55, 10:16 => 0.5, 17:17 => 0.75, 18:18 => 0.95, 19:19 => 0.8, 20:21 => 0.7, 22:22 => 0.65, 23:24 => 0.55)
# H6V2b. m² of habitable floor => (m² for each occupant, W of cooking for each m² of kitchen)
const OCCUPANCY = [100 => (41.2, 36.2), 125 => (44.3, 34.7), 150 => (47.8, 28.9), 175 => (51.7, 24.8), 200 => (55.8, 25.3),
                   225 => (60.0, 22.5), 250 => (64.4, 20.2), 275 => (68.9, 18.4), 300 => (73.3, 16.9), 325 => (77.5, 15.6),
                   350 => (81.6, 14.5), 375 => (85.4, 13.5), 400 => (89.0, 12.7)]
# H6V2(3)(r) and (s): W for each occupant, W of appliances, W of lights for each m²
const BEDROOM_PERSON, LIVING_PERSON, APPLIANCE_POWER, LIGHTING_POWER = 75.0, 105.0, 450.0, 4.0
"The m³/s of air that trades places through each m² of a doorway with no door, at half a degree of difference"
const DOORWAY_FLOW = 0.04

"Read H6V2b for a house with `area` m² of habitable rooms, between its rows"
occupancy(area) = begin
  area <= OCCUPANCY[1][1] && return OCCUPANCY[1][2]
  for k in 2:length(OCCUPANCY)
    (a, x), (b, y) = OCCUPANCY[k-1], OCCUPANCY[k]
    area <= b && return x .+ (y .- x) .* ((area - a) / (b - a))
  end
  OCCUPANCY[end][2]
end

"""
What the code calls a room: `:bedroom`, `:living` for any other habitable room, or `:service`
for a room that is not habitable, like a bathroom, a laundry or a hall. A service room has no
heater, cooler or occupants. A room that says no use counts as `:living`.
"""
kind(r::RoomInfo) =
  "bedroom" in r.uses ? :bedroom :
  isempty(r.uses) || any(in(("living", "dining", "kitchen", "office", "study", "family", "lounge", "media")), r.uses) ? :living : :service

"A room with water on its floor"
wet(r::RoomInfo) = any(in(("bath", "bathroom", "wc", "toilet", "ensuite", "laundry", "utility")), r.uses)
"What covers a room's floor"
covering(f::Fabric, r::RoomInfo) = wet(r) ? f.wet_floor : "bedroom" in r.uses ? f.bedroom_floor : f.living_floor
# thickness m, conductivity W/(m·K), density kg/m³, specific heat J/(kg·K)
const COVERINGS = Dict("tiles" => (0.008, 1.3, 2300, 840), "vinyl" => (0.003, 0.19, 1200, 1400),
                       "timber" => (0.014, 0.14, 650, 1600), "carpet" => (0.012, 0.06, 200, 1300))
"The conductivity of the foam under a slab and at its edge, in W/(m·K)"
const FOAM = 0.03
# A window that opens on one side of a room, after Warren and Parkins: wind gives 0.025·A·V m³/s, and warm air 0.2·A·√(g·H·ΔT/T)
const OPEN_WIND, OPEN_STACK = 0.025, 0.2
# A window opens when its room is warmer than OPEN_ABOVE, in °C, and at least OPEN_COOLER degrees warmer than outdoors
const OPEN_ABOVE, OPEN_COOLER = 24.0, 1.0

"The thickness of the plan's outside walls, in mm"
outer_wall(plan::PlanResult) = maximum((w.exterior_thickness > 0 ? w.exterior_thickness : w.category == "exterior" ? w.thickness : 0.0 for w in plan.walls); init=0.0)

"One side of a room: the line `at` that it lies on, the stretch of that line it covers, and the way it faces, in plan millimetres"
@def struct Side
  name::String
  out::NTuple{2,Float64}
  at::Float64
  from::Float64
  to::Float64
end

sides(r::RoomInfo) = (Side("top", (0.0, -1.0), r.y, r.x, r.x + r.w), Side("right", (1.0, 0.0), r.x + r.w, r.y, r.y + r.h),
                      Side("bottom", (0.0, 1.0), r.y + r.h, r.x, r.x + r.w), Side("left", (-1.0, 0.0), r.x, r.y, r.y + r.h))

"The point `t` along a side, in EnergyPlus's metres: x runs east and y runs up the page"
point(s::Side, t) = s.out[1] == 0 ? (t / 1000, -s.at / 1000) : (s.at / 1000, -t / 1000)

"Where a point of the plan is along a side, or nothing when it is not on the side's line"
along(s::Side, x, y; within=50) = begin
  off, t = s.out[1] == 0 ? (y - s.at, x) : (x - s.at, y)
  abs(off) <= within && s.from <= t <= s.to ? t : nothing
end

"The stretch of side `s` that room `r` touches from the other side of the wall, or nothing"
across(s::Side, r::RoomInfo) = begin
  far, lo, hi = s.out == (0.0, -1.0) ? (r.y + r.h, r.x, r.x + r.w) : s.out == (0.0, 1.0) ? (r.y, r.x, r.x + r.w) :
                s.out == (-1.0, 0.0) ? (r.x + r.w, r.y, r.y + r.h) : (r.x, r.y, r.y + r.h)
  abs(far - s.at) <= 1 || return nothing
  lo, hi = max(lo, s.from), min(hi, s.to)
  hi - lo > 1 ? (lo, hi) : nothing
end

"The stretches of side `s` of room `i` with another room behind them, as (from, to, room), and the stretches that face outdoors"
spans(s::Side, rooms, i) = begin
  shared = sort!([(span..., j) for j in eachindex(rooms) if j != i for span in (across(s, rooms[j]),) if span !== nothing])
  t, open_air = s.from, Tuple{Float64,Float64}[]
  for (lo, hi, _) in shared
    lo - t > 1 && push!(open_air, (t, lo))
    t = max(t, hi)
  end
  s.to - t > 1 && push!(open_air, (t, s.to))
  shared, open_air
end

"""
Each window and outside door of the plan, as the model places it: its opening `o`, its room's
number, the side and the piece of outside wall it is in, the stretch of the side that it takes,
its sill and its top in metres, whether it is glass, and how far the eave over it comes out
from the wall's centreline, in metres.
"""
outside_openings(plan::PlanResult, tall) = begin
  found = NamedTuple[]
  for (i, r) in enumerate(plan.rooms), s in sides(r), (k, (lo, hi)) in enumerate(spans(s, plan.rooms, i)[2]), o in plan.openings
    o.exterior || continue
    c = along(s, o.x, o.y)
    (c === nothing || !(lo <= c <= hi)) && continue
    top = min(o.head > o.sill ? o.head / 1000 : 2.1, tall[i] - 0.02)
    sill = min(o.sill / 1000, top - 0.1)
    a, b = max(c - o.width / 2, lo + 20), min(c + o.width / 2, hi - 20)
    b - a > 50 || continue
    push!(found, (o=o, room=i, side=s, piece=k, from=a, to=b, sill=sill, top=top, glass=glazed(o), eave=eave(plan.roof, (o.x, o.y), s.out) / 1000))
  end
  found
end

"The heights of the plan's rooms in metres, with `height` for a room that gives none"
heights(plan::PlanResult, height::Real=2.4) = [r.height > 0 ? r.height / 1000 : Float64(height) for r in plan.rooms]

"The four corners of an upright rectangle on a side, in the order EnergyPlus wants: from the top left, as seen from the way the side faces"
upright(s::Side, t0, t1, z0, z1) = begin
  a, b = point(s, t0), point(s, t1)
  left = (-s.out[2], -s.out[1]) # to the left of someone who stands outside and looks at the wall
  l, r = sum(a .* left) > sum(b .* left) ? (a, b) : (b, a)
  [(l..., z1), (l..., z0), (r..., z0), (r..., z1)]
end

vertices(points) = [Dict{String,Any}("vertex_x_coordinate" => x, "vertex_y_coordinate" => y, "vertex_z_coordinate" => z) for (x, y, z) in points]

"A schedule of one day's 24 values that repeats, with other values at the weekend if given"
schedule(weekday, weekend=weekday) = begin
  fields = Any["Through: 12/31"]
  for (days, values) in ("For: Weekdays" => weekday, "For: AllOtherDays" => weekend)
    push!(fields, days)
    for h in 1:24
      push!(fields, "Until: $(lpad(h, 2, '0')):00", Float64(values[h]))
    end
  end
  Dict{String,Any}("schedule_type_limits_name" => "Any number", "data" => [Dict{String,Any}("field" => f) for f in fields])
end

material(thickness, conductivity, density, heat; solar=0.6, roughness="MediumRough") =
  Dict{String,Any}("roughness" => roughness, "thickness" => thickness, "conductivity" => conductivity, "density" => density,
                   "specific_heat" => heat, "thermal_absorptance" => 0.9, "solar_absorptance" => solar, "visible_absorptance" => solar)

construction(layers...) = Dict{String,Any}((k == 1 ? "outside_layer" : "layer_$k") => l for (k, l) in enumerate(layers))

"""
The EnergyPlus model of a compiled plan, as the tree of an epJSON file, with a list of what
the model had to guess: `(model, notes)`.

- Each room is a zone, on the plan's wall centrelines, with the plan's ceiling height or `height`.
- A wall that faces outdoors, the roof and each window gets the sun, the wind and the shade of
  the rest of the house. The eave over a window is the plan's `roof` line.
- The space between the ceilings and the roof is a zone of its own, with its own temperature.
  The roof over it is flat, at the space's mean height.
- The floor is a concrete slab on the ground, with a covering, which EnergyPlus's Kiva ground
  model solves.
- A wall between two rooms stores and passes heat. A doorway with no door trades air.
- A window opens when its room is warm and it is cooler outdoors.
- `climate_zone` is the code's climate zone, 1 to 8. It sets how warm a living room may get.
"""
epjson(plan::PlanResult; fabric::Fabric=Fabric(), climate_zone::Integer=6, height::Real=2.4) = begin
  f, rooms, n = fabric, plan.rooms, length(plan.rooms)
  notes = String[]
  tall = heights(plan, height)
  area = [r.w * r.h / 1e6 for r in rooms]
  kinds = kind.(rooms)
  for (r, a) in zip(rooms, area)
    abs(r.area_m2 - a) > 0.01a && r.area_m2 > 0 && push!(notes, "$(r.label) is not a rectangle. The model uses the rectangle around it.")
    isempty(r.uses) && push!(notes, "$(r.label) says no use, so it counts as a living room. Write `uses bedroom`, `uses bath` and the like in the plan.")
  end
  m = Dict{String,Any}()
  add(type, name, fields) = (get!(m, type, Dict{String,Any}())[name] = Dict{String,Any}(fields); name)

  add("Version", "Version 1", ("version_identifier" => "26.2",))
  add("Building", isempty(plan.title) ? "House" : plan.title,
      ("north_axis" => mod(-plan.north, 360.0), "terrain" => "Suburbs", "solar_distribution" => "FullExterior"))
  add("GlobalGeometryRules", "GlobalGeometryRules 1", ("starting_vertex_position" => "UpperLeftCorner",
      "vertex_entry_direction" => "Counterclockwise", "coordinate_system" => "Relative")) # "World" would ignore north_axis
  add("SimulationControl", "SimulationControl 1", ("do_zone_sizing_calculation" => "No", "do_system_sizing_calculation" => "No",
      "do_plant_sizing_calculation" => "No", "run_simulation_for_sizing_periods" => "No", "run_simulation_for_weather_file_run_periods" => "Yes"))
  add("Timestep", "Timestep 1", ("number_of_timesteps_per_hour" => 6,))
  add("RunPeriod", "Year", ("begin_month" => 1, "begin_day_of_month" => 1, "end_month" => 12, "end_day_of_month" => 31,
      "day_of_week_for_start_day" => "Sunday", "use_weather_file_holidays_and_special_days" => "No",
      "use_weather_file_daylight_saving_period" => "No", "apply_weekend_holiday_rule" => "No"))

  # what the house is made of
  m["Material"] = Dict{String,Any}(
    "Brick" => material(0.11, 0.61, 1690, 878; solar=f.wall_absorptance, roughness="Rough"),
    "Cladding" => material(0.009, 0.25, 1360, 840; solar=f.wall_absorptance),
    "Plasterboard" => material(0.01, 0.17, 847, 1090; roughness="Smooth"),
    "Roofing" => f.roofing == "metal" ? material(0.0006, 45.0, 7800, 500; solar=f.roof_absorptance, roughness="Smooth") :
                                        material(0.02, 0.84, 1900, 800; solar=f.roof_absorptance, roughness="Rough"),
    "Concrete" => material(f.slab, 1.44, 2400, 880),
    "Door timber" => material(0.04, 0.15, 600, 1600; roughness="Smooth"))
  for (name, r) in ("Under-slab insulation" => f.under_slab_r, "Slab edge insulation" => f.slab_edge_r)
    r > 0 && (m["Material"][name] = material(r * FOAM, FOAM, 35, 1400))
  end
  f.roofing in ("tiles", "metal") || push!(notes, "The model knows the roofings \"tiles\" and \"metal\". It used tiles for \"$(f.roofing)\".")
  nomass(r) = Dict{String,Any}("roughness" => "MediumRough", "thermal_resistance" => r)
  m["Material:NoMass"] = Dict{String,Any}("Wall insulation" => nomass(max(f.wall_r, 0.01)), "Ceiling insulation" => nomass(max(f.ceiling_r, 0.01)))
  m["Material:AirGap"] = Dict{String,Any}("Wall cavity" => Dict{String,Any}("thermal_resistance" => 0.17),
                                         "Roof space" => Dict{String,Any}("thermal_resistance" => 0.28),
                                         "Partition cavity" => Dict{String,Any}("thermal_resistance" => 0.15))
  add("WindowMaterial:SimpleGlazingSystem", "Glazing", ("u_factor" => f.window_u, "solar_heat_gain_coefficient" => f.window_shgc))
  m["Construction"] = Dict{String,Any}(
    "Outside wall" => construction(f.cladding == "light" ? "Cladding" : "Brick", "Wall cavity", "Wall insulation", "Plasterboard"),
    "Flat roof" => construction("Roofing", "Roof space", "Ceiling insulation", "Plasterboard"),
    "Roof" => construction("Roofing"),
    "Ceiling" => construction("Ceiling insulation", "Plasterboard"),
    "Roof space floor" => construction("Plasterboard", "Ceiling insulation"),
    "Partition" => construction("Plasterboard", "Partition cavity", "Plasterboard"),
    "Outside door" => construction("Door timber"),
    "Window" => construction("Glazing"))
  f.cladding in ("brick", "light") || push!(notes, "The model knows the claddings \"brick\" and \"light\". It used brick for \"$(f.cladding)\".")
  # the slab of a room as a construction, from the ground up, made when a room first needs it
  slab(cover) = begin
    known = haskey(COVERINGS, cover)
    known || cover == "bare" || push!(notes, "The model knows the floors \"bare\", \"tiles\", \"vinyl\", \"timber\" and \"carpet\". It used a bare slab for \"$cover\".")
    name = known ? "Slab with $cover" : "Bare slab"
    haskey(m["Construction"], name) && return name
    known && (m["Material"]["Floor $cover"] = material(COVERINGS[cover]...; roughness="Smooth"))
    layers = String[]
    f.under_slab_r > 0 && push!(layers, "Under-slab insulation")
    push!(layers, "Concrete")
    known && push!(layers, "Floor $cover")
    m["Construction"][name] = construction(layers...)
    name
  end
  ground = Dict{String,Any}("wall_height_above_grade" => 0.15)
  # the code asks for the edge insulation to go 300mm below the ground: 13.2.6(6)
  f.slab_edge_r > 0 && merge!(ground, Dict("exterior_vertical_insulation_material_name" => "Slab edge insulation", "exterior_vertical_insulation_depth" => 0.45))
  add("Foundation:Kiva", "Ground", ground)
  # EnergyPlus guesses a water table from how high the site is. Deep soil with no heat through its base is the same for every site
  add("Foundation:Kiva:Settings", "Foundation:Kiva:Settings 1", ("deep_ground_boundary_condition" => "ZeroFlux", "deep_ground_depth" => 40.0))

  surface(name, zone, type, build, boundary, points; other=nothing, exposed=boundary == "Outdoors") = begin
    s = Dict{String,Any}("zone_name" => zone, "surface_type" => type, "construction_name" => build, "outside_boundary_condition" => boundary,
                         "sun_exposure" => exposed ? "SunExposed" : "NoSun", "wind_exposure" => exposed ? "WindExposed" : "NoWind",
                         "number_of_vertices" => length(points), "vertices" => vertices(points))
    other === nothing || (s["outside_boundary_condition_object"] = other)
    add("BuildingSurface:Detailed", name, s)
  end
  hole(name, wall, type, build, points) = begin
    s = Dict{String,Any}("building_surface_name" => wall, "surface_type" => type, "construction_name" => build, "number_of_vertices" => 4)
    for (k, p) in enumerate(points), (axis, v) in zip("xyz", p)
      s["vertex_$(k)_$(axis)_coordinate"] = v
    end
    add("FenestrationSurface:Detailed", name, s)
  end

  attic = f.roof_space > 0
  placed = outside_openings(plan, tall)
  for (i, r) in enumerate(rooms)
    x0, x1, y0, y1, h = r.x / 1000, (r.x + r.w) / 1000, -(r.y + r.h) / 1000, -r.y / 1000, tall[i]
    add("Zone", r.id, ("x_origin" => 0, "y_origin" => 0, "z_origin" => 0))
    down, up = z -> [(x1, y1, z), (x1, y0, z), (x0, y0, z), (x0, y1, z)], z -> [(x0, y1, z), (x0, y0, z), (x1, y0, z), (x1, y1, z)]
    surface("$(r.id) floor", r.id, "Floor", slab(covering(f, r)), "Foundation", down(0.0); other="Ground")
    if attic
      surface("$(r.id) ceiling", r.id, "Ceiling", "Ceiling", "Surface", up(h); other="roof space over $(r.id)")
      surface("roof space over $(r.id)", "roof space", "Floor", "Roof space floor", "Surface", down(h); other="$(r.id) ceiling")
      surface("roof over $(r.id)", "roof space", "Roof", "Roof", "Outdoors", up(h + f.roof_space))
    else
      surface("$(r.id) roof", r.id, "Roof", "Flat roof", "Outdoors", up(h))
    end
    outside = 0.0 # metres of this room's walls that face outdoors
    for s in sides(r)
      shared, open_air = spans(s, rooms, i)
      # walls that face outdoors, with their windows and doors
      for (k, (lo, hi)) in enumerate(open_air)
        wall = surface("$(r.id) $(s.name) $k", r.id, "Wall", "Outside wall", "Outdoors", upright(s, lo, hi, 0.0, h))
        outside += (hi - lo) / 1000
        for w in placed
          (w.room == i && w.side.name == s.name && w.piece == k) || continue
          o = w.o
          hole(o.id, wall, w.glass ? (o.kind == "door" ? "GlassDoor" : "Window") : "Door", w.glass ? "Window" : "Outside door", upright(s, w.from, w.to, w.sill, w.top))
          w.glass || continue
          w.eave > 0 && add("Shading:Overhang", "$(o.id) eave", ("window_or_door_name" => o.id, "height_above_window_or_door" => h - w.top,
              "tilt_angle_from_window_door" => 90, "left_extension_from_window_door_width" => 2.0, "right_extension_from_window_door_width" => 2.0, "depth" => w.eave))
          tall_glass = w.top - w.sill
          f.opening_share > 0 && add("ZoneVentilation:WindandStackOpenArea", "$(o.id) opens", ("zone_or_space_name" => r.id,
              "opening_area" => f.opening_share * (w.to - w.from) / 1000 * tall_glass, "opening_area_fraction_schedule_name" => "Always",
              "opening_effectiveness" => OPEN_WIND, "effective_angle" => bearing(s.out, plan.north), "height_difference" => tall_glass / 2,
              "discharge_coefficient_for_opening" => OPEN_STACK, "minimum_indoor_temperature" => OPEN_ABOVE, "delta_temperature" => OPEN_COOLER))
        end
      end
      # walls that another room is behind. Both rooms cut the wall at the same places, so the pieces pair up
      for (lo, hi, j) in shared
        q = rooms[j]
        low = min(h, tall[j])
        gaps = sort!([(c - o.width / 2, c + o.width / 2, min(o.head > 0 ? o.head / 1000 : low, low)) for o in plan.openings
                      if !o.exterior && o.kind == "opening" for c in (along(s, o.x, o.y),) if c !== nothing && lo <= c <= hi])
        pieces = Tuple{Float64,Float64,Float64,Float64,Float64}[] # from, to, bottom, top, m² of doorway
        t = lo
        for (a, b, top) in gaps
          a, b = max(a, t), min(b, hi)
          b - a > 1 || continue
          a - t > 1 && push!(pieces, (t, a, 0.0, low, 0.0))
          push!(pieces, (a, b, 0.0, top, (b - a) / 1000 * top))
          low - top > 0.01 && push!(pieces, (a, b, top, low, 0.0))
          t = b
        end
        hi - t > 1 && push!(pieces, (t, hi, 0.0, low, 0.0))
        for (k, (a, b, z0, z1, doorway)) in enumerate(pieces)
          build = "Partition"
          if doorway > 0
            build = join(sort([r.id, q.id]), " to ") * " doorway $k"
            # past 10 changes an hour the two rooms are one body of air, and EnergyPlus's time step can't follow more
            changes = min(10.0, DOORWAY_FLOW * doorway * 3600 / min(area[i] * h, area[j] * tall[j]))
            add("Construction:AirBoundary", build, ("air_exchange_method" => "SimpleMixing", "simple_mixing_air_changes_per_hour" => changes))
          end
          surface("$(r.id) > $(q.id) $k", r.id, "Wall", build, "Surface", upright(s, a, b, z0, z1); other="$(q.id) > $(r.id) $k")
        end
        h - low > 0.01 && surface("$(r.id) over $(q.id)", r.id, "Wall", "Outside wall", "Outdoors", upright(s, lo, hi, low, h))
      end
    end
    add("SurfaceProperty:ExposedFoundationPerimeter", "$(r.id) floor edge",
        ("surface_name" => "$(r.id) floor", "exposed_perimeter_calculation_method" => "TotalExposedPerimeter", "total_exposed_perimeter" => outside))
    add("ZoneInfiltration:DesignFlowRate", "$(r.id) leaks", ("zone_or_zonelist_or_space_or_spacelist_name" => r.id, "schedule_name" => "Always",
        "design_flow_rate_calculation_method" => "AirChanges/Hour", "air_changes_per_hour" => f.air_changes, "constant_term_coefficient" => 1,
        "temperature_term_coefficient" => 0, "velocity_term_coefficient" => 0, "velocity_squared_term_coefficient" => 0))
  end
  if attic && n > 0
    add("Zone", "roof space", ("x_origin" => 0, "y_origin" => 0, "z_origin" => 0, "volume" => sum(area) * f.roof_space,
        "ceiling_height" => f.roof_space, "part_of_total_floor_area" => "No"))
    add("ZoneInfiltration:DesignFlowRate", "roof space air", ("zone_or_zonelist_or_space_or_spacelist_name" => "roof space", "schedule_name" => "Always",
        "design_flow_rate_calculation_method" => "AirChanges/Hour", "air_changes_per_hour" => f.roof_air_changes, "constant_term_coefficient" => 1,
        "temperature_term_coefficient" => 0, "velocity_term_coefficient" => 0, "velocity_squared_term_coefficient" => 0))
  end

  # how the house is used: H6V2(3)(o) to (s)
  add("ScheduleTypeLimits", "Any number", ())
  constant(name, v) = add("Schedule:Constant", name, ("schedule_type_limits_name" => "Any number", "hourly_value" => v))
  constant("Always", 1.0)
  constant("Dual setpoint", 4.0)
  constant("Heat to", 20.0)
  constant("Cool bedrooms to", 24.0)
  constant("Cool living rooms to", climate_zone <= 4 ? 27.0 : 26.0)
  for (name, values) in ("Living room hours" => LIVING_HOURS, "Bedroom hours" => BEDROOM_HOURS, "Bedroom people" => BEDROOM_PEOPLE,
                         "Lighting" => LIGHTING, "Cooking" => COOKING, "Appliances" => APPLIANCES)
    m["Schedule:Compact"] = get(m, "Schedule:Compact", Dict{String,Any}())
    m["Schedule:Compact"][name] = schedule(values)
  end
  m["Schedule:Compact"]["Living room people"] = schedule(LIVING_WEEKDAY, LIVING_WEEKEND)
  add("ThermostatSetpoint:DualSetpoint", "Bedroom settings", ("heating_setpoint_temperature_schedule_name" => "Heat to", "cooling_setpoint_temperature_schedule_name" => "Cool bedrooms to"))
  add("ThermostatSetpoint:DualSetpoint", "Living room settings", ("heating_setpoint_temperature_schedule_name" => "Heat to", "cooling_setpoint_temperature_schedule_name" => "Cool living rooms to"))
  bedrooms, living = sum(area[kinds .== :bedroom]; init=0.0), sum(area[kinds .== :living]; init=0.0)
  habitable = bedrooms + living
  each, cooking = occupancy(habitable)
  people = habitable / each
  kitchens = [i for i in 1:n if "kitchen" in rooms[i].uses]
  isempty(kitchens) && living > 0 && push!(notes, "No room says `uses kitchen`, so the model leaves the heat of cooking out.")
  gain(r, what, schedule, watts) = watts > 0 && add("OtherEquipment", "$(r.id) $what", ("zone_or_zonelist_or_space_or_spacelist_name" => r.id,
      "schedule_name" => schedule, "design_level_calculation_method" => "EquipmentLevel", "design_level" => watts, "fraction_radiant" => 0.4))
  for (i, r) in enumerate(rooms)
    kinds[i] == :service && continue
    bed = kinds[i] == :bedroom
    gain(r, "people", bed ? "Bedroom people" : "Living room people", people * area[i] / (bed ? bedrooms : living) * (bed ? BEDROOM_PERSON : LIVING_PERSON))
    gain(r, "lights", "Lighting", LIGHTING_POWER * area[i])
    bed || gain(r, "appliances", "Appliances", APPLIANCE_POWER * area[i] / living)
    i in kitchens && gain(r, "cooking", "Cooking", cooking * area[i])
    hours = bed ? "Bedroom hours" : "Living room hours"
    add("ZoneHVAC:IdealLoadsAirSystem", "$(r.id) air", ("zone_supply_air_node_name" => "$(r.id) supply", "heating_availability_schedule_name" => hours,
        "cooling_availability_schedule_name" => hours, "dehumidification_control_type" => "None", "humidification_control_type" => "None"))
    add("ZoneHVAC:EquipmentList", "$(r.id) equipment", ("load_distribution_scheme" => "SequentialLoad", "equipment" => [Dict{String,Any}(
        "zone_equipment_object_type" => "ZoneHVAC:IdealLoadsAirSystem", "zone_equipment_name" => "$(r.id) air",
        "zone_equipment_cooling_sequence" => 1, "zone_equipment_heating_or_no_load_sequence" => 1)]))
    add("ZoneHVAC:EquipmentConnections", "$(r.id) connections", ("zone_name" => r.id, "zone_conditioning_equipment_list_name" => "$(r.id) equipment",
        "zone_air_inlet_node_or_nodelist_name" => "$(r.id) supply", "zone_air_node_name" => "$(r.id) air node", "zone_return_air_node_or_nodelist_name" => "$(r.id) return"))
    add("ZoneControl:Thermostat", "$(r.id) thermostat", ("zone_or_zonelist_name" => r.id, "control_type_schedule_name" => "Dual setpoint",
        "control_1_object_type" => "ThermostatSetpoint:DualSetpoint", "control_1_name" => bed ? "Bedroom settings" : "Living room settings"))
  end
  habitable > 0 || push!(notes, "The plan has no habitable room, so nothing is heated or cooled.")

  for (k, name) in enumerate(("Site Outdoor Air Drybulb Temperature", "Zone Mean Air Temperature",
                              "Zone Ideal Loads Zone Sensible Heating Energy", "Zone Ideal Loads Zone Sensible Cooling Energy"))
    add("Output:Variable", "Output:Variable $k", ("key_value" => "*", "variable_name" => name, "reporting_frequency" => "Hourly"))
  end
  add("Output:JSON", "Output:JSON 1", ("option_type" => "TimeSeries", "output_json" => "Yes"))
  add("Output:Table:SummaryReports", "Output:Table:SummaryReports 1", ("reports" => [Dict{String,Any}("report_name" => "AllSummary")],))
  add("OutputControl:Table:Style", "OutputControl:Table:Style 1", ("column_separator" => "HTML", "unit_conversion" => "JtoMJ"))
  add("Output:Surfaces:List", "Output:Surfaces:List 1", ("report_type" => "Details",))
  m, notes
end

"The `energyplus` program: `ENV[\"ENERGYPLUS\"]`, the one on the PATH, or the newest in an Applications folder. Nothing when there is none"
find_energyplus() = begin
  named = get(ENV, "ENERGYPLUS", "")
  isfile(named) && return named
  found = Sys.which("energyplus")
  found === nothing || return found
  for apps in ("/Applications", joinpath(homedir(), "Applications"))
    isdir(apps) || continue
    for dir in sort!(filter(startswith("EnergyPlus-"), readdir(apps)); rev=true)
      exe = joinpath(apps, dir, "energyplus")
      isfile(exe) && return exe
    end
  end
  nothing
end

"""
A year of a house in EnergyPlus. Each vector has one entry for each room, and each column of
`temperature` is a room. Heating and cooling are the sensible loads, in MJ for the year.
`folder` holds EnergyPlus's own files: `eplustbl.htm` is its report, and `eplusout.err` its log.
"""
@def struct Year
  rooms::Vector{String}
  kinds::Vector{Symbol}
  floor::Vector{Float64}
  heating::Vector{Float64}
  cooling::Vector{Float64}
  temperature::Matrix{Float64}
  outdoor::Vector{Float64}
  notes::Vector{String}
  folder::String
end

"The m² of floor that the house heats and cools"
conditioned(y::Year) = sum(y.floor[y.kinds .!= :service]; init=0.0)
"The heating and the cooling of the whole house for a year, in MJ for each m² of heated and cooled floor"
loads(y::Year) = (heating = sum(y.heating) / conditioned(y), cooling = sum(y.cooling) / conditioned(y))

"""
Run a compiled plan through a year of weather in EnergyPlus. `weather` is the path of a weather
file in EnergyPlus's EPW format, for a typical year at the site. `folder` gets EnergyPlus's files.
The other settings are those of `epjson`. It takes from a few seconds to a minute or two.
"""
energyplus(plan::PlanResult, weather::AbstractString; folder::AbstractString=mktempdir(), program=find_energyplus(), settings...) = begin
  program === nothing && error("EnergyPlus is not installed. Get it from energyplus.net, or set ENV[\"ENERGYPLUS\"] to the program.")
  isfile(weather) || error("There is no weather file at $weather")
  model, notes = epjson(plan; settings...)
  mkpath(folder)
  input = joinpath(folder, "house.epJSON")
  write(input, json(model))
  log = IOBuffer()
  ok = success(pipeline(ignorestatus(`$program -w $weather -d $folder $input`), stdout=log, stderr=log))
  err = joinpath(folder, "eplusout.err")
  problems = isfile(err) ? [strip(l) for l in eachline(err) if occursin("** Severe  **", l) || occursin("**  Fatal  **", l)] : String[]
  ok || error("EnergyPlus stopped: " * (isempty(problems) ? String(take!(log)) : join(problems, "\n")))
  hourly = parse_json(read(joinpath(folder, "eplusout_hourly.json"), String))
  cols = [uppercase(String(c["Variable"])) for c in hourly["Cols"]] # each is "KEY:Variable name"
  rows = hourly["Rows"]
  series(name, variable) = begin
    k = findfirst(==(uppercase("$name:$variable")), cols)
    k === nothing ? zeros(length(rows)) : Float64[first(values(row))[k] for row in rows]
  end
  rooms = plan.rooms
  Year(rooms=[r.label for r in rooms], kinds=kind.(rooms), floor=[r.w * r.h / 1e6 for r in rooms],
       heating=[sum(series("$(r.id) air", "Zone Ideal Loads Zone Sensible Heating Energy")) / 1e6 for r in rooms],
       cooling=[sum(series("$(r.id) air", "Zone Ideal Loads Zone Sensible Cooling Energy")) / 1e6 for r in rooms],
       temperature=reduce(hcat, [series(r.id, "Zone Mean Air Temperature") for r in rooms]; init=zeros(length(rows), 0)),
       outdoor=series("Environment", "Site Outdoor Air Drybulb Temperature"),
       notes=vcat(notes, problems), folder=String(folder))
end

energyplus(source::AbstractString, weather::AbstractString; fabric::Fabric=Fabric(source), settings...) =
  energyplus(compile_sync(source), weather; fabric=fabric, settings...)

"""
Whether the house as designed meets H6V2(1)(a) against the reference house: its heating load
and its cooling load are each no more than the reference house's. Climate zone 1 compares
only the cooling, and climate zone 8 only the heating. H6V2(1)(b) asks more of the house,
which this does not check.
"""
passes(designed::Year, reference::Year; climate_zone::Integer=6) = begin
  heat, cool = sum(designed.heating) <= sum(reference.heating), sum(designed.cooling) <= sum(reference.cooling)
  climate_zone == 1 ? cool : climate_zone == 8 ? heat : heat && cool
end

export covering, outside_openings, heights, outer_wall, sides, spans, passes, Fabric, Year, epjson, energyplus, find_energyplus, loads, conditioned, kind
