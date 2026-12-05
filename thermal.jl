#=
The thermal model of a plan: one temperature for each room, and a path for heat wherever
the plan puts a wall, a window, a door, a roof or a floor between two temperatures.

It is the model in Dyad's ThermalHouseDemo (github.com/DyadLang/DyadDemos), which treats a
house as one warm lump, taken one step further: each room is its own lump, the rooms trade
heat through the walls and doorways between them, and each window knows which way it faces.
The equations are linear, so the model needs no solver package:

  capacity × dT/dt = heat in from the sun, the people and the heater
                   − loss × (T − outdoors)
                   − Σ link × (T − the room next door)
=#
@use "github.com/jkroso/Prospects.jl" @def
@use LinearAlgebra: Diagonal, lu
@use "./model" PlanResult RoomInfo OpeningInfo

"What a cubic metre of air stores for each degree, in J/(m³·K)"
const AIR = 1.2 * 1005.0
"The solar constant, in W/m²"
const SUN = 1353.0

"""
What the house is built from. U-values are in W/(m²·K), so a smaller number is more
insulation. The defaults are the ones in Dyad's ThermalHouseDemo, apart from `partition`,
`inner_door` and `doorway`, which that demo has no rooms to need.
"""
@def struct Construction
  wall::Float64 = 0.47
  roof::Float64 = 0.15
  floor::Float64 = 0.35
  window::Float64 = 2.2
  door::Float64 = 1.2
  # A stud wall between two rooms, lined on both sides
  partition::Float64 = 1.8
  # A closed door between two rooms
  inner_door::Float64 = 2.0
  # Air trading places through a doorway with no door in it, for each m² of doorway
  doorway::Float64 = 60.0
  # Convection at the outer face of a wall. `Inf` leaves it out
  outside_film::Float64 = 10.0
  # The share of the sun on a window that ends up as heat in the room
  shgc::Float64 = 0.6
  # How many times an hour draughts and fans replace the air in a room
  air_changes::Float64 = 0.5
  # What a m² of wall or ceiling lining stores, in J/(m²·K). The default is 12.7mm plasterboard
  lining::Float64 = 0.0127 * 800 * 1000
  # What a m² of floor stores, in J/(m²·K). The default is 19mm boards. A 100mm slab is near 200_000
  flooring::Float64 = 0.019 * 700 * 1600
end

"One room as the model sees it. The six paths to outdoors are in W/K, `capacity` is in J/K"
@def struct Zone
  id::String = ""
  label::String = ""
  # m² of floor
  floor::Float64 = 0.0
  # m³ of air
  volume::Float64 = 0.0
  walls::Float64 = 0.0
  windows::Float64 = 0.0
  doors::Float64 = 0.0
  roof::Float64 = 0.0
  ground::Float64 = 0.0
  air::Float64 = 0.0
  capacity::Float64 = 1.0
end

"A room's whole loss to outdoors for each degree of difference, in W/K"
loss(z::Zone) = z.walls + z.windows + z.doors + z.roof + z.ground + z.air

"Glass in an outside wall. Lengths are in metres"
@def struct Glazing
  id::String = ""
  # The index of the room it lights
  zone::Int = 1
  area::Float64 = 0.0
  # The compass direction it faces, in degrees clockwise from north
  bearing::Float64 = 0.0
  sill::Float64 = 0.9
  head::Float64 = 2.1
  # How far the eave reaches out past the glass. 0 is no eave
  eave::Float64 = 0.0
  # The height of the eave above the floor
  eave_height::Float64 = 2.4
end

"""
A plan as a thermal network. `links[i, j]` is the W/K between rooms `i` and `j`.
`notes` lists what the model had to guess.
"""
@def struct House
  zones::Vector{Zone} = Zone[]
  links::Matrix{Float64} = zeros(length(zones), length(zones))
  glazing::Vector{Glazing} = Glazing[]
  construction::Construction = Construction()
  notes::Vector{String} = String[]
end

"The length of wall two rooms share, in the plan's millimetres"
shared(a::RoomInfo, b::RoomInfo) = begin
  overlap(lo, hi, lo2, hi2) = max(0.0, min(hi, hi2) - max(lo, lo2))
  touch(p, q) = abs(p - q) <= 1
  if touch(a.x + a.w, b.x) || touch(b.x + b.w, a.x)
    overlap(a.y, a.y + a.h, b.y, b.y + b.h)
  elseif touch(a.y + a.h, b.y) || touch(b.y + b.h, a.y)
    overlap(a.x, a.x + a.w, b.x, b.x + b.w)
  else
    0.0
  end
end

"A room's four sides as (start, end, the unit vector that points out of the room). y runs down the page"
sides(r::RoomInfo) = begin
  x, y, x2, y2 = r.x, r.y, r.x + r.w, r.y + r.h
  (((x, y), (x2, y), (0.0, -1.0)), ((x2, y), (x2, y2), (1.0, 0.0)),
   ((x2, y2), (x, y2), (0.0, 1.0)), ((x, y2), (x, y), (-1.0, 0.0)))
end

"How far a point is from a line segment"
distance(p, a, b) = begin
  d = b .- a
  t = clamp(sum((p .- a) .* d) / max(sum(d .* d), eps()), 0.0, 1.0)
  hypot((p .- a .- t .* d)...)
end

"How far a point is from the nearest side of a room, with the way that side faces"
nearest_side(r::RoomInfo, p) = minimum((distance(p, a, b), out) for (a, b, out) in sides(r))

"The compass direction a page direction points, in degrees clockwise from north"
bearing(out, north) = mod(atand(out[1], -out[2]) - north, 360.0)

"How far the eaves line is from a point on a wall, looking the way the wall faces. 0 when there is none"
eave(roof, p, out) = begin
  best = Inf
  for i in eachindex(roof)
    a, b = roof[i], roof[mod1(i + 1, length(roof))]
    d = b .- a
    cross = out[1] * d[2] - out[2] * d[1]
    abs(cross) < 1e-9 && continue
    ap = a .- p
    t = (ap[1] * d[2] - ap[2] * d[1]) / cross
    s = (ap[1] * out[2] - ap[2] * out[1]) / cross
    t > 0 && 0 <= s <= 1 && (best = min(best, t))
  end
  isfinite(best) ? best : 0.0
end

"An outside door this kind of which is glass, so the sun comes through it"
glazed(o::OpeningInfo) = o.kind == "window" || (o.kind == "door" && o.opening_kind in ("sliding", "glazed_sliding"))

"""
Build the thermal network of a compiled plan. `height` is the ceiling height in metres to
use for a room when the plan gives none.

What it takes from the plan: each room's floor area and height, the walls that rooms share,
the walls that face outdoors, each door, window and opening with its size, and for each
window the way it faces (the plan's `north`) and the eave above it (the plan's `roof`).
"""
House(plan::PlanResult; construction::Construction=Construction(), height::Real=2.4) = begin
  c, rooms, n = construction, plan.rooms, length(plan.rooms)
  index = Dict(r.id => i for (i, r) in enumerate(rooms))
  tall = [r.height > 0 ? r.height / 1000 : Float64(height) for r in rooms]
  area = [r.area_m2 > 0 ? r.area_m2 : r.w * r.h / 1e6 for r in rooms]
  notes = String[]
  links = zeros(n, n)
  outside = [2(r.w + r.h) / 1000 for r in rooms] .* tall # m² of wall that faces outdoors
  for i in 1:n, j in i+1:n
    wall = shared(rooms[i], rooms[j]) / 1000 * min(tall[i], tall[j])
    wall > 0 || continue
    outside[i] -= wall
    outside[j] -= wall
    links[i, j] = links[j, i] = c.partition * wall
  end
  windows, doors, glazing = zeros(n), zeros(n), Glazing[]
  for o in plan.openings
    p = (o.x, o.y)
    named = [index[id] for id in split(o.room_or_between, " / ") if haskey(index, id)]
    near = sort!(isempty(named) ? collect(1:n) : named, by=i -> nearest_side(rooms[i], p)[1])
    isempty(near) && continue
    i = near[1]
    top = (o.head > o.sill ? o.head : min(2100.0, tall[i] * 1000)) / 1000
    sill = min(o.sill / 1000, top)
    hole = o.width / 1000 * (top - sill)
    if o.exterior
      out = nearest_side(rooms[i], p)[2]
      outside[i] -= hole
      if glazed(o)
        windows[i] += c.window * hole
        push!(glazing, Glazing(id=o.id, zone=i, area=hole, bearing=bearing(out, plan.north), sill=sill,
                               head=top, eave=eave(plan.roof, p, out) / 1000, eave_height=tall[i]))
      else
        doors[i] += c.door * hole
      end
    elseif length(near) >= 2
      j = near[2]
      through = o.kind == "door" ? c.inner_door : c.doorway
      links[i, j] = links[j, i] = max(0.0, links[i, j] + (through - c.partition) * hole)
    end
  end
  zones = map(1:n) do i
    r = rooms[i]
    abs(area[i] - r.w * r.h / 1e6) > 0.01area[i] &&
      push!(notes, "$(r.label) is not a rectangle. Its wall lengths come from the rectangle around it.")
    Zone(id=r.id, label=isempty(r.label) ? r.id : r.label, floor=area[i], volume=area[i] * tall[i],
         walls=max(0.0, outside[i]) / (1 / c.wall + 1 / c.outside_film),
         windows=windows[i], doors=doors[i], roof=c.roof * area[i], ground=c.floor * area[i],
         air=c.air_changes * area[i] * tall[i] * AIR / 3600,
         capacity=AIR * area[i] * tall[i] + c.flooring * area[i] +
                  c.lining * (area[i] + 2(r.w + r.h) / 1000 * tall[i]))
  end
  isempty(plan.roof) && !isempty(glazing) && push!(notes, "The plan draws no roof, so no eave shades a window.")
  House(zones=zones, links=links, glazing=glazing, construction=c, notes=notes)
end

"The heater each room needs to stay at `inside` when it is `outside` outdoors, in W"
design_load(h::House; inside::Real=20.0, outside::Real=0.0) = [loss(z) * (inside - outside) for z in h.zones]

"""
The weather a house sits in. A kind of weather defines `outdoor(w, t)`, the air temperature
in °C, and `irradiance(w, t, g)`, the W/m² of sun on a pane of glass. `t` is in seconds
after midnight by the sun, so the sun is highest at `t = 12 * 3600`.
"""
abstract type Weather end

"Weather that does not change: one outdoor temperature and no sun"
@def struct Steady <: Weather
  temperature::Float64 = 0.0
end

outdoor(w::Steady, t) = w.temperature
irradiance(::Steady, t, ::Glazing) = 0.0

"""
One day that repeats, with a clear sky. The air is coldest at 3am and warmest at 3pm.
`latitude` is in degrees and negative south of the equator. `day` counts from 1 January.
`clearness` scales the sun: 1 is a clear sky and 0 is none.
"""
@def struct DesignDay <: Weather
  latitude::Float64 = -37.8
  day::Int = 21
  low::Float64 = 15.0
  high::Float64 = 30.0
  clearness::Float64 = 1.0
  # The share of sunlight the ground bounces back up
  ground::Float64 = 0.2
end

outdoor(w::DesignDay, t) = (w.high + w.low) / 2 + (w.high - w.low) / 2 * cos(2π * (t / 3600 - 15) / 24)

"The direction of the sun as a unit vector (east, north, up)"
sun(w::DesignDay, t) = begin
  tilt = 23.45sind(360 * (284 + w.day) / 365)
  hour = 15 * (t / 3600 - 12)
  (-cosd(tilt) * sind(hour),
   cosd(w.latitude) * sind(tilt) - sind(w.latitude) * cosd(tilt) * cosd(hour),
   sind(w.latitude) * sind(tilt) + cosd(w.latitude) * cosd(tilt) * cosd(hour))
end

"The share of a pane that an eave leaves in the sun. `slope` is how steeply the sun's rays fall across the eave"
lit(g::Glazing, slope) =
  g.eave <= 0 || g.head <= g.sill ? 1.0 : clamp((g.eave_height - g.eave * slope - g.sill) / (g.head - g.sill), 0.0, 1.0)

irradiance(w::DesignDay, t, g::Glazing) = begin
  east, north, up = sun(w, t)
  up <= 0 && return 0.0
  beam = w.clearness * SUN * 0.7^((1 / up)^0.678) # Meinel's clear-sky estimate of the direct sun
  sky = 0.1beam
  facing = east * sind(g.bearing) + north * cosd(g.bearing)
  direct = facing > 0 ? beam * facing * lit(g, up / facing) : 0.0
  direct + sky / 2 + w.ground * (beam * up + sky) / 2
end

"The heat the sun puts in each room through its glass, in W"
sunlight(h::House, w::Weather, t) = begin
  gain = zeros(length(h.zones))
  for g in h.glazing
    gain[g.zone] += irradiance(w, t, g) * g.area * h.construction.shgc
  end
  gain
end

"""
What a simulation recorded. Row `k` of each matrix is the moment `time[k]`, and column `i`
is room `i` of `house`. `power` is the heater's output in W over the step that ends at that
moment: positive is heating, negative is cooling.
"""
@def struct Run
  house::House
  time::Vector{Float64}
  outdoor::Vector{Float64}
  temperature::Matrix{Float64}
  power::Matrix{Float64}
  sun::Matrix{Float64}
end

"""
Solve one time step with a thermostat in each room. `M * T = r + Q`, where each room either
drifts (Q = 0), holds a set temperature (`lo` when it heats, `hi` when it cools) with the Q
that takes, or runs flat out at its `cap` and falls short.
"""
settle(M, r, lo, hi, cap) = begin
  n = length(r)
  mode = zeros(Int, n) # 0 drifts, ±1 holds lo/hi, ±2 heats/cools flat out
  T, Q = zeros(n), zeros(n)
  for _ in 1:4n+4
    held = findall(m -> abs(m) == 1, mode)
    rest = setdiff(1:n, held)
    Q = [abs(m) == 2 ? sign(m) * cap[i] : 0.0 for (i, m) in enumerate(mode)]
    T[held] = [mode[i] > 0 ? lo : hi for i in held]
    T[rest] = M[rest, rest] \ (r[rest] + Q[rest] - M[rest, held] * T[held])
    Q[held] = M[held, :] * T - r[held]
    next = map(1:n) do i
      m = mode[i]
      m == 0 ? (T[i] < lo - 1e-9 ? 1 : T[i] > hi + 1e-9 ? -1 : 0) :
      m == 1 ? (Q[i] < -1e-9 ? 0 : Q[i] > cap[i] ? 2 : 1) :
      m == -1 ? (Q[i] > 1e-9 ? 0 : Q[i] < -cap[i] ? -2 : -1) :
      m == 2 ? (T[i] > lo ? 1 : 2) : (T[i] < hi ? -1 : -2)
    end
    next == mode && break
    mode = next
  end
  T, Q
end

"""
Run the house through the weather and record each room's temperature.

- `days` is how long to record, and `warmup` is how many days to run first without
  recording, so that a repeating day no longer depends on `start`.
- `step` is the time step in seconds. `start` is the temperature the rooms begin at, in °C.
- `heat_to` and `cool_to` are thermostat settings in °C. Leave both out and the house drifts.
- `capacity` is the most a room's heater or cooler can give, in W: one number, or one for each room.
- `gains` is the heat from people, lights and appliances: W for each m² of floor, or a
  vector with the W in each room.
"""
simulate(h::House, w::Weather; days::Real=1, warmup::Real=0, step::Real=60.0, start=20.0,
         heat_to=nothing, cool_to=nothing, capacity=Inf, gains=0.0) = begin
  n = length(h.zones)
  C = [z.capacity for z in h.zones] ./ step
  out = loss.(h.zones)
  M = Diagonal(C .+ out .+ vec(sum(h.links, dims=2))) - h.links
  drift = lu(M)
  inside = gains isa Number ? [gains * z.floor for z in h.zones] : Float64.(gains)
  cap = capacity isa Number ? fill(Float64(capacity), n) : Float64.(capacity)
  lo, hi = something(heat_to, -Inf), something(cool_to, Inf)
  steps, skip = round(Int, days * 86400 / step), round(Int, warmup * 86400 / step)
  T = start isa Number ? fill(Float64(start), n) : Float64.(start)
  run = Run(house=h, time=collect(0:steps) .* Float64(step), outdoor=zeros(steps + 1),
            temperature=zeros(steps + 1, n), power=zeros(steps + 1, n), sun=zeros(steps + 1, n))
  for k in 0:skip+steps
    t = k * step
    s = sunlight(h, w, t)
    Q = zeros(n)
    if k > 0 # backward Euler: the step ends in the weather at its own end
      r = C .* T .+ out .* outdoor(w, t) .+ s .+ inside
      T, Q = isfinite(lo) || isfinite(hi) ? settle(M, r, lo, hi, cap) : (drift \ r, Q)
    end
    row = k - skip + 1
    row >= 1 || continue
    run.outdoor[row] = outdoor(w, t)
    run.temperature[row, :] = T
    run.power[row, :] = Q
    run.sun[row, :] = s
  end
  run
end

"The energy a run's heaters and coolers used, in kWh, for the whole house"
energy(r::Run) = begin
  step = length(r.time) > 1 ? r.time[2] - r.time[1] : 0.0
  (heating = sum(q -> max(q, 0.0), r.power) * step / 3.6e6, cooling = sum(q -> max(-q, 0.0), r.power) * step / 3.6e6)
end

export Construction, Zone, Glazing, House, Weather, Steady, DesignDay, Run,
       loss, design_load, outdoor, irradiance, sunlight, simulate, energy
