#=
The reference house of H6V2, and the test of a house against it.

H6V2(2) of the National Construction Code 2022, Volume Two, says what the reference house is:
the same house, built to the Deemed-to-Satisfy rules of the ABCB Housing Provisions for its
fabric (Part 13.2), its glazing (Part 13.3) and its ceiling fans (Part 13.5). H6V2(3) keeps the
rest of the two houses the same.

This file holds those rules for climate zone 7 only, which is Canberra's, for one storey on a
concrete slab that isn't a waffle pod, with a timber frame. The numbers are the tables of the
Housing Provisions as the ABCB's site showed them on 5 December 2026. Check them against the
code before you rely on a result.

- The ceiling: Table 13.2.3h for a pitched roof, and Table 13.2.3q for a flat one.
- The walls: Table 13.2.5m for brick veneer, and R0.3 more for a light wall: 13.2.5(2).
- The slab: R0.64 under it and around its edge: 13.2.6(5).
- The glazing: 13.3.2 for winter and 13.3.3 for summer. The reference house gets one glass for
  every window: the most sun that the summer rule allows, and then the most heat loss that the
  winter rule allows with it. The code allows other glass too, so say this to the surveyor.
- Ceiling fans: Part 13.5 asks for none in climate zone 7.
=#
@use "github.com/jkroso/Prospects.jl" @def
@use "./model" PlanResult
@use "./thermal" bearing eave
@use "./engine" compile_sync
@use "./energyplus" Fabric Year energyplus kind covering outside_openings heights outer_wall sides spans passes

"The number of the first of `edges` that `x` is no more than, or nothing when it is past them all"
band(x, edges) = findfirst(>=(x - 1e-9), edges)

# Tables 13.2.3h and 13.2.3q. The roof's solar absorptance up to each of these, and the ceiling's R-value:
# a standard roof and a vented one, each with no reflective insulation and less than R1.0 under the roof, and a flat roof
const ROOF_ABSORPTANCE = (0.23, 0.32, 0.42, 0.53, 0.64, 0.73, 0.85, 0.96)
const CEILING = (standard=(5.0, 4.5, 4.5, 4.0, 4.0, 3.5, 3.5, 3.5), vented=(5.0, 4.5, 4.5, 4.5, 4.0, 4.0, 3.5, 3.5), flat=(5.0, 4.5, 4.5, 4.0, 4.0, 3.5, 3.5, 3.5))

"The R-value of the reference house's ceiling insulation"
ceiling_r(absorptance; flat=false, vented=false) =
  (flat ? CEILING.flat : vented ? CEILING.vented : CEILING.standard)[something(band(absorptance, ROOF_ABSORPTANCE), length(ROOF_ABSORPTANCE))]

# Table 13.2.5m, brick veneer. A block for each band of the wall's solar absorptance, a row for each band of the
# eave's overhang, and a column for each band of the wall's height. NaN is "not permitted"
const WALL_ABSORPTANCE, OVERHANG, WALL_HEIGHT = (0.35, 0.5, 0.7, 0.85), (0, 300, 450, 600, 900, 1200), (2.4, 2.7, 3.0, 3.6)
const X = NaN
const WALLS = ([1.5 1.5 1.5 2.4; 2.0 1.5 2.0 2.4; 2.4 2.0 2.0 2.4; X 2.4 2.0 2.4; X X X X; X X X X],
               [1.5 1.5 1.5 2.0; 1.5 1.5 2.0 2.4; 2.4 2.0 2.0 2.4; X 2.0 2.0 2.4; X X 2.5 2.4; X X X X],
               [1.5 1.5 1.5 2.0; 1.5 1.5 1.5 2.0; 2.0 1.5 1.5 2.0; 2.5 2.0 2.0 2.0; X X 2.4 2.4; X X X X],
               [1.5 1.5 1.5 1.5; 1.5 1.5 1.5 2.0; 2.0 1.5 1.5 2.0; 2.4 2.0 2.0 2.0; X X 2.4 2.0; X X X 2.4])

"""
The R-value of the reference house's wall insulation, for a wall of `height` metres under an
eave that overhangs it by `overhang` mm. It is an error when the code's table permits no wall
like it.
"""
wall_r(absorptance, overhang, height; light=false) = begin
  a, o, h = band(absorptance, WALL_ABSORPTANCE), band(overhang, OVERHANG), band(height, WALL_HEIGHT)
  r = a === nothing || o === nothing || h === nothing ? X : WALLS[a][o, h]
  isnan(r) && error("Table 13.2.5m of the Housing Provisions permits no wall $(height)m high with a solar absorptance of $absorptance under a $(round(Int, overhang))mm overhang. So this house has no reference house by the code's tables.")
  light ? r + 0.3 : r
end

"The R-value that 13.2.6(5) asks for under a slab and around its edge, in climate zones 6 and 7"
const SLAB_R = 0.64

# Part 13.3, for a floor in direct contact with the ground in climate zone 7.
# The eight sectors that a window can face, from Figure 13.3.2a: each is 45° wide, and north is from just past 337.5° to 22.5°
const SECTORS = (:north, :north_east, :east, :south_east, :south, :south_west, :west, :north_west)
"The number of the sector that a window faces, from the degrees clockwise from north that its outside faces"
sector(degrees) = mod(ceil(Int, (mod(degrees, 360) - 22.5) / 45 - 1e-9), 8) + 1
# P/H: how far a window's shade comes out, over the height from the window's sill to the shade
const SHADE = (0.0, 0.05, 0.1, 0.2, 0.4, 0.6, 0.8, 1.0, 1.2, 1.4, 1.6, 1.8, 2.0)
# Table 13.3.2n: the winter exposure factor. A row for each P/H and a column for each sector
const WINTER = [1.87 1.92 1.20 0.52 0.46 0.53 1.13 1.80; 1.81 1.83 1.12 0.44 0.38 0.45 1.04 1.73; 1.81 1.80 1.06 0.41 0.36 0.42 0.99 1.69
                1.70 1.68 0.99 0.37 0.33 0.38 0.90 1.54; 1.46 1.46 0.84 0.32 0.27 0.32 0.75 1.36; 1.34 1.28 0.73 0.28 0.25 0.28 0.66 1.15
                1.14 1.10 0.64 0.25 0.22 0.25 0.59 1.00; 1.04 0.98 0.59 0.22 0.21 0.22 0.51 0.85; 0.82 0.82 0.49 0.21 0.20 0.21 0.45 0.76
                0.75 0.80 0.48 0.19 0.18 0.20 0.41 0.58; 0.58 0.58 0.44 0.18 0.17 0.17 0.38 0.54; 0.47 0.55 0.35 0.17 0.17 0.17 0.35 0.47
                0.35 0.46 0.35 0.15 0.16 0.17 0.30 0.40]
# Table 13.3.3p: the summer exposure factor
const SUMMER = [1.06 1.30 1.36 1.09 0.77 1.11 1.49 1.39; 0.91 1.17 1.23 0.96 0.65 0.99 1.36 1.26; 0.84 1.08 1.16 0.93 0.61 0.93 1.29 1.15
                0.68 0.94 1.04 0.81 0.54 0.83 1.14 1.01; 0.44 0.72 0.85 0.67 0.46 0.67 0.93 0.75; 0.35 0.57 0.73 0.58 0.40 0.58 0.79 0.60
                0.31 0.44 0.60 0.51 0.34 0.50 0.66 0.47; 0.28 0.37 0.54 0.43 0.30 0.43 0.55 0.38; 0.24 0.31 0.46 0.39 0.28 0.38 0.48 0.32
                0.21 0.26 0.40 0.35 0.25 0.34 0.41 0.28; 0.20 0.23 0.37 0.31 0.24 0.32 0.39 0.25; 0.19 0.22 0.31 0.28 0.22 0.29 0.34 0.22
                0.18 0.21 0.30 0.27 0.22 0.26 0.31 0.21]
# Table 13.3.2x: the conductance factor of each sector
const CONDUCTANCE = (1.30, 1.05, 0.80, 0.80, 0.80, 0.80, 0.80, 1.05)
# Tables 13.3.2a, 13.3.2r and 13.3.2af: the most that conductance may be over solar gain, and the winter factors
const WINTER_RATIO, BEDROOM_CONDUCTANCE, WINTER_ROOM, WINTER_BEDROOM, WINTER_FLOOR = 7.02, 1.08, 0.60, 1.22, 1.03
# Tables 13.3.3a and 13.3.3y: the summer constant for each share of the floor that the windows open by, and the summer factors
const SUMMER_OPENING, SUMMER_CONSTANT, SUMMER_ROOM, SUMMER_FLOOR = (0.05, 0.10, 0.15, 0.20), (0.0762, 0.0821, 0.0871, 0.0912), 0.40, 0.85
"The most that the code lets a window's solar heat gain coefficient be: 13.3.2(2) and 13.3.3(2)"
const MOST_SHGC = 0.7

"Read a table's value at `x`, on a line between the values at the two of `xs` around it"
between(x, xs, ys) = begin
  x <= first(xs) && return float(first(ys))
  for k in 2:length(xs)
    x <= xs[k] && return ys[k-1] + (ys[k] - ys[k-1]) * (x - xs[k-1]) / (xs[k] - xs[k-1])
  end
  float(last(ys))
end

"""
The code's glazing sums for a plan, and the glass that just meets them: 13.3.2 and 13.3.3.

- `shgc` is the most solar heat gain coefficient that the summer rule allows, and no more than 0.7.
- `u` is the most U-value, in W/(m²·K), that the winter rule allows with that `shgc`.
- `windows` has a row for each window with what the sums use: its area in m², the sector it
  faces, and its shade P/H.
- `opening` is the area that the windows open by, as a share of the floor. `floor` is the floor
  within the outside walls, in m².

A shade's P is how far the eave comes out from the wall's face. H is from the window's sill up to
the eave, which the model puts at the ceiling. P is halved when the eave is more than 500mm above
the top of the glass, as the note of Figure 13.3.2b says. The frames count as mid-coloured.
"""
glazing(plan::PlanResult, fabric::Fabric=Fabric(); height::Real=2.4) = begin
  tall, kinds, outer = heights(plan, height), kind.(plan.rooms), outer_wall(plan) / 2000
  summer = winter = conductance = opened = 0.0
  windows = NamedTuple[]
  for w in outside_openings(plan, tall)
    w.glass || continue
    r = plan.rooms[w.room]
    area = (w.to - w.from) / 1000 * (w.top - w.sill)
    out = max(w.eave - outer, 0.0)
    tall[w.room] - w.top > 0.5 && (out /= 2)
    shade = min(out / (tall[w.room] - w.sill), 2.0)
    s = sector(bearing(w.side.out, plan.north))
    bedroom, hard = kinds[w.room] == :bedroom, covering(fabric, r) in ("tiles", "vinyl", "bare")
    quiet = kinds[w.room] != :living # a bedroom, or a room with no heating or cooling
    summer += area * between(shade, SHADE, view(SUMMER, :, s)) * (quiet ? SUMMER_ROOM : 1) * (hard ? SUMMER_FLOOR : 1)
    winter += area * between(shade, SHADE, view(WINTER, :, s)) * (quiet ? WINTER_ROOM : 1) * (bedroom ? WINTER_BEDROOM : 1) * (hard ? WINTER_FLOOR : 1)
    conductance += area * (bedroom ? BEDROOM_CONDUCTANCE : 1) * CONDUCTANCE[s] * (quiet ? WINTER_ROOM : 1)
    opened += area * fabric.opening_share
    push!(windows, (id=w.o.id, room=r.label, area=area, sector=SECTORS[s], shade=shade))
  end
  edge = sum((hi - lo) / 1000 for (i, r) in enumerate(plan.rooms) for s in sides(r) for (lo, hi) in spans(s, plan.rooms, i)[2]; init=0.0)
  floor = sum(r.w * r.h / 1e6 for r in plan.rooms; init=0.0) - edge * outer
  opening = floor > 0 ? opened / floor : 0.0
  allowed = floor * between(opening, SUMMER_OPENING, SUMMER_CONSTANT)
  shgc = summer > 0 ? min(MOST_SHGC, allowed / summer) : MOST_SHGC
  u = conductance > 0 ? WINTER_RATIO * shgc * winter / conductance : 0.0
  (shgc=shgc, u=u, windows=windows, opening=opening, floor=floor, summer=summer, winter=winter, conductance=conductance, allowed=allowed)
end

"How far the eave overhangs the plan's outside walls, in mm from the wall's face: the overhang over the middle metre of wall"
overhang(plan::PlanResult) = begin
  outer, found = outer_wall(plan) / 2, Tuple{Float64,Float64}[]
  for (i, r) in enumerate(plan.rooms), s in sides(r), (lo, hi) in spans(s, plan.rooms, i)[2]
    mid = (lo + hi) / 2
    push!(found, (max(round(eave(plan.roof, s.out[1] == 0 ? (mid, s.at) : (s.at, mid), s.out) - outer), 0.0), hi - lo))
  end
  isempty(found) && return 0.0
  sort!(found)
  half, run = sum(last, found) / 2, 0.0
  for (o, len) in found
    run += len
    run >= half && return o
  end
  first(last(found))
end

"""
The fabric of the reference house for a plan with the fabric `fabric`: the code's insulation for
the ceiling, the walls and the slab, and the glass of `glazing`. The rest stays as `fabric` has
it, as H6V2(3) says. `vented` is for a roof that Table 13.2.3h counts as vented, like tiles with
no sarking under them.
"""
reference(plan::PlanResult, fabric::Fabric=Fabric(); climate_zone::Integer=7, height::Real=2.4, vented::Bool=false) = begin
  climate_zone == 7 || error("reference.jl has the code's tables for climate zone 7 only, and this is climate zone $climate_zone.")
  glass = glazing(plan, fabric; height=height)
  set = (ceiling_r=ceiling_r(fabric.roof_absorptance; flat=fabric.roof_space <= 0, vented=vented),
         wall_r=wall_r(fabric.wall_absorptance, overhang(plan), maximum(heights(plan, height); init=Float64(height)); light=fabric.cladding == "light"),
         under_slab_r=SLAB_R, slab_edge_r=SLAB_R, window_u=glass.u, window_shgc=glass.shgc)
  Fabric(; (k => get(set, k, getfield(fabric, k)) for k in fieldnames(Fabric))...)
end

"""
A house against its reference house. `designed` and `reference` are each house's year, and
`fabric` is what the reference house is built from. `heating` and `cooling` say whether each
load of the designed house is no more than the reference house's, and `passes` whether the
house meets H6V2(1)(a) for its climate zone.
"""
@def struct Verified
  designed::Year
  reference::Year
  fabric::Fabric
  heating::Bool
  cooling::Bool
  passes::Bool
end

"""
Run a house and its reference house through a year of weather, and compare them as H6V2(1)(a)
says. `weather` is a weather file in EnergyPlus's EPW format. `fabric` is what the house is
built from. The two houses run at once. EnergyPlus's files for each go in a folder of its own
in `folder`: `designed` and `reference`.
"""
verify(plan::PlanResult, weather::AbstractString; fabric::Fabric=Fabric(), climate_zone::Integer=7, height::Real=2.4, vented::Bool=false,
       folder::AbstractString=mktempdir(), settings...) = begin
  standard = reference(plan, fabric; climate_zone=climate_zone, height=height, vented=vented)
  designed, base = asyncmap(((name, f),) -> energyplus(plan, weather; fabric=f, climate_zone=climate_zone, height=height, folder=joinpath(folder, name), settings...),
                            ["designed" => fabric, "reference" => standard])
  heating, cooling = sum(designed.heating) <= sum(base.heating), sum(designed.cooling) <= sum(base.cooling)
  Verified(designed=designed, reference=base, fabric=standard, heating=heating, cooling=cooling, passes=passes(designed, base; climate_zone=climate_zone))
end
verify(source::AbstractString, weather::AbstractString; fabric::Fabric=Fabric(source), settings...) =
  verify(compile_sync(source), weather; fabric=fabric, settings...)

export reference, glazing, verify, Verified, ceiling_r, wall_r, overhang, sector
