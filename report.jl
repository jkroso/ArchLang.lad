#=
A page for a building surveyor: a house against its reference house, with what went in.

`report` writes the page as Markdown. It has the result, the site, what each house is built
from and where the code gives each of the reference house's values, the glazing sums with a row
for each window, each room's loads, how the houses run, and the choices that the code leaves
open. A surveyor must be able to check each number on it against the code.
=#
@use Dates: Date, today, format
@use Printf
@use "./model" PlanResult
@use "./engine" compile_sync
@use "./energyplus" Fabric Year loads conditioned heights OPEN_ABOVE OPEN_COOLER
@use "./reference" Verified verify glazing overhang

"A whole number with a comma between each three digits"
commas(x::Real) = replace(string(round(Int, x)), r"(?<=\d)(?=(\d{3})+$)" => ",")
"A number with this many digits after its point"
fixed(x::Real, digits::Int=1) = Printf.format(Printf.Format("%.$(digits)f"), Float64(x))
r_value(x::Real) = x > 0 ? "R" * string(round(Float64(x); digits=2)) : "None"
table(head, rows) = join(["| " * join(head, " | ") * " |", "|" * "---|"^length(head), ("| " * join(r, " | ") * " |" for r in rows)...], "\n")

"What a weather file's first line says of its place: the name, the state, the country, the source, the station, the latitude, the longitude and the height"
site(weather::AbstractString) = begin
  parts = split(isfile(weather) ? readline(weather) : "", ',')
  length(parts) >= 10 && parts[1] == "LOCATION" || return nothing
  (name=replace(parts[2], "." => " "), state=String(parts[3]), country=String(parts[4]), source=String(parts[5]), station=String(parts[6]),
   latitude=something(tryparse(Float64, parts[7]), NaN), longitude=something(tryparse(Float64, parts[8]), NaN), height=something(tryparse(Float64, parts[10]), NaN))
end

"The version of EnergyPlus that ran a year, from its files, or \"\""
version(y::Year) = begin
  file = joinpath(y.folder, "eplusout.eio")
  m = isfile(file) ? match(r"Version (\d+\.\d+\.\d+)", readline(file)) : nothing
  m === nothing ? "" : String(m[1])
end

const FACES = Dict(:north => "North", :north_east => "North-east", :east => "East", :south_east => "South-east",
                   :south => "South", :south_west => "South-west", :west => "West", :north_west => "North-west")
const KINDS = Dict(:bedroom => "Bedroom", :living => "Living", :service => "Not heated")

"""
The page for a building surveyor, as Markdown. `v` is the house against its reference house,
from `verify`. `plan`, `weather` and the settings must be those that `verify` got: `fabric` is
what the house as designed is built from. `day` is the date on the page.
"""
report(v::Verified, plan::PlanResult, weather::AbstractString; fabric::Fabric=Fabric(), climate_zone::Integer=7, height::Real=2.4,
       vented::Bool=false, day::Date=today()) = begin
  d, r, f, s = v.designed, v.reference, fabric, v.fabric
  area = conditioned(d)
  both(y) = (sum(y.heating), sum(y.cooling), loads(y)...)
  (dh, dc, dhm, dcm), (rh, rc, rhm, rcm) = both(d), both(r)
  pass(ok) = ok ? "Pass" : "Fail"
  title = isempty(strip(plan.title)) ? "A house" : strip(plan.title)
  program = version(d)
  out = String[]
  say(lines...) = push!(out, join(lines, "\n"))

  say("# $title: heating and cooling against a reference house")
  say("ArchLang made this page on $(format(day, "d U yyyy")), with EnergyPlus$(isempty(program) ? "" : " " * program).")
  say("> [!IMPORTANT]",
      "> This page is a draft for a building surveyor to check. A person copied the tables of the Housing Provisions into the program by hand. Compare each value on this page with the code.")

  say("## Result")
  only_one = climate_zone == 1 ? " In climate zone 1, only the cooling load counts." : climate_zone == 8 ? " In climate zone 8, only the heating load counts." : ""
  say("**The house $(v.passes ? "passes" : "does not pass").** The method is clause H6V2 of the National Construction Code 2022, Volume Two: \"Verification using a reference building\". " *
      "A house passes when its heating load and its cooling load are each no more than the reference house's.$only_one")
  say(table(["Load for the year", "House as designed", "Reference house", "Result"],
            [["Heating", "$(commas(dh)) MJ", "$(commas(rh)) MJ", pass(v.heating)],
             ["Cooling", "$(commas(dc)) MJ", "$(commas(rc)) MJ", pass(v.cooling)],
             ["Heating for each m²", "$(fixed(dhm)) MJ", "$(fixed(rhm)) MJ", ""],
             ["Cooling for each m²", "$(fixed(dcm)) MJ", "$(fixed(rcm)) MJ", ""]]))
  say("- A load is the heat that an ideal heater adds, or an ideal cooler removes, to hold the room's temperature. It is not the energy that an appliance uses.",
      "- \"For each m²\" is for the floor that the house heats and cools: $(fixed(area)) m² of the plan's $(fixed(sum(d.floor))) m².",
      "- Clause H6V2(1)(b) asks more of the house as designed, such as thermal breaks, slab edge insulation and sealing. This page does not check those rules.")

  say("## The site")
  place = site(weather)
  say(table(["", ""],
            [["Weather file", "`$(basename(weather))`"],
             (place === nothing ? [] : [["Place in the weather file", join(filter(!isempty, [place.name, place.state, place.country]), ", ")],
                                        ["Latitude and longitude", "$(fixed(place.latitude, 3))°, $(fixed(place.longitude, 3))°"],
                                        ["Height above the sea", "$(fixed(place.height, 0)) m"],
                                        ["Source that the file names", "$(place.source), station $(place.station)"]])...,
             ["Climate zone of the code", string(climate_zone)],
             ["North", "$(fixed(plan.north, 0))° clockwise from the top of the plan"]]))

  say("## What each house is built from")
  tall, eaves = maximum(heights(plan, height); init=Float64(height)), overhang(plan)
  flat, light = f.roof_space <= 0, f.cladding == "light"
  wall_from = "Table 13.2.5m: a $(fixed(tall)) m wall with a solar absorptance of $(f.wall_absorptance), under a $(round(Int, eaves)) mm overhang" * (light ? ". Clause 13.2.5(2) adds R0.3 for a light wall" : "")
  ceiling_from = (flat ? "Table 13.2.3q, a flat roof" : "Table 13.2.3h, a $(vented ? "vented" : "standard") pitched roof") * ": a solar absorptance of $(f.roof_absorptance), with no reflective insulation"
  say(table(["Part", "House as designed", "Reference house", "Where the code gives the reference value"],
            [["Outside walls", "$(light ? "Light cladding on a frame" : "Brick veneer"), $(r_value(f.wall_r))", r_value(s.wall_r), wall_from],
             ["Ceiling insulation", r_value(f.ceiling_r), r_value(s.ceiling_r), ceiling_from],
             ["Insulation under the slab", r_value(f.under_slab_r), r_value(s.under_slab_r), "Clause 13.2.6(5)"],
             ["Insulation at the slab's edge", r_value(f.slab_edge_r), r_value(s.slab_edge_r), "Clause 13.2.6(5)"],
             ["Windows: U-value of the whole window", "$(fixed(f.window_u, 2)) W/(m²·K)", "$(fixed(s.window_u, 2)) W/(m²·K)", "Clause 13.3.2: see the glazing sums"],
             ["Windows: solar heat gain coefficient", fixed(f.window_shgc, 2), fixed(s.window_shgc, 2), "Clause 13.3.3: see the glazing sums"]]))
  say("The two houses have the rest the same, as H6V2(3) says:")
  say("- The plan, the windows and the doors, and the eaves: $(round(Int, eaves)) mm from the wall's face.",
      "- The roof: $(f.roofing), with a solar absorptance of $(f.roof_absorptance)" * (flat ? ", and no roof space." : ", over a roof space."),
      "- The walls' solar absorptance: $(f.wall_absorptance).",
      "- The floor: a $(round(Int, f.slab * 1000)) mm concrete slab on the ground. The covering is $(f.bedroom_floor) in bedrooms, $(f.wet_floor) in wet rooms and $(f.living_floor) in the other rooms.",
      "- Air leaks: $(f.air_changes) air changes an hour in each room.",
      "- Ceiling fans: none. Part 13.5 asks for none in climate zone 7.")

  say("## The glazing sums")
  g = glazing(plan, f; height=height)
  say("Clauses 13.3.2 and 13.3.3 each give a sum over the house's windows. They give no single glass. The reference house has the same glass in every window. " *
      "Its solar heat gain coefficient is the biggest that the summer sum allows. Its U-value is then the biggest that the winter sum allows. This is the modeller's choice.")
  say(table(["Window", "Room", "Area m²", "Faces", "Shade P/H"],
            [[w.id, w.room, fixed(w.area, 2), FACES[w.sector], fixed(w.shade, 2)] for w in g.windows]))
  say("- P is how far the eave comes out from the wall's face. H is the height from the window's sill to the eave. P counts as half when the eave is more than 500 mm above the top of the glass.",
      "- Floor inside the outside walls: $(fixed(g.floor)) m². The windows open by $(fixed(100g.opening)) % of it.",
      "- Summer, clause 13.3.3: the sum of each window's area and factors is $(fixed(g.summer, 2)), and the house may have $(fixed(g.allowed, 2)). " *
        "So the coefficient may be $(g.summer > 0 ? fixed(g.allowed / g.summer, 2) : "any value"). The code's limit is 0.7. The reference house has $(fixed(g.shgc, 2)).",
      "- Winter, clause 13.3.2: the conductance sum is $(fixed(g.conductance, 2)) and the solar sum is $(fixed(g.winter, 2)), each with a U-value and a coefficient of 1. " *
        "Conductance may be 7.02 times the solar gain. So the U-value may be 7.02 × $(fixed(g.shgc, 2)) × $(fixed(g.winter, 2)) ÷ $(fixed(g.conductance, 2)) = $(fixed(g.u, 2)).")

  say("## Each room")
  say(table(["Room", "Kind", "Floor m²", "Heating MJ", "Cooling MJ", "Reference heating MJ", "Reference cooling MJ"],
            [[d.rooms[i], KINDS[d.kinds[i]], fixed(d.floor[i]),
              (d.kinds[i] == :service ? ("", "", "", "") : (commas(d.heating[i]), commas(d.cooling[i]), commas(r.heating[i]), commas(r.cooling[i])))...] for i in eachindex(d.rooms)]))

  say("## How both houses run")
  say("Both houses run as H6V2(3) says.")
  say("- Heating is to 20 °C. Cooling is to 24 °C in a bedroom and to $(climate_zone <= 4 ? 27 : 26) °C in another habitable room.",
      "- A bedroom's heater and cooler can run from 6pm to 9am. Another habitable room's can run from 6am to 11pm.",
      "- A room that is not habitable, such as a bathroom, a hall or a laundry, has no heater and no cooler.",
      "- Occupants, lights, cooking and appliances give heat by the hourly tables of H6V2.")

  say("## The model")
  say("- Each room is a zone of its own. The model's time step is 10 minutes, for a year of the weather file.",
      "- The eaves shade the walls and the windows. Nothing else outside the house shades it.",
      flat ? "- The roof is flat, with the ceiling insulation under it." : "- The roof space is one zone, $(f.roof_space) m high, with a flat roof over it. $(f.roof_air_changes) air changes an hour go through it.",
      "- The slab is on the ground. EnergyPlus's ground model, Kiva, works out the heat that goes into the soil.",
      "- A doorway with no door trades air between its two rooms. A door counts as shut.",
      f.opening_share > 0 ? "- A window opens when its room is over $(round(Int, OPEN_ABOVE)) °C and the outside air is at least $(round(Int, OPEN_COOLER)) °C cooler. $(fixed(100f.opening_share, 0)) % of its area opens." : "- The windows stay shut.")

  say("## The modeller's choices")
  say("The code leaves these open, or the model makes them simple. A surveyor must accept each one.")
  say("- The reference house has one glass in every window, as the glazing sums say.",
      "- The frames of the windows count as mid-coloured in the glazing sums.",
      "- The code gives the eight directions of the glazing tables as a picture. The model takes each as 45° wide, with north from 337.5° to 22.5°.",
      "- The weather file is not one of the climate files that NatHERS uses.",
      flat ? "- The model has no roof space." : "- The model's roof is flat over the roof space. A pitched roof has more surface.",
      "- The rule for windows that open is the model's own. Both houses use it.",
      "- The reference house's wall, slab and roof are the code's kinds for brick veneer or a light wall, a slab that is not a waffle pod, and a roof with no reflective insulation.")

  say("## What the model leaves out")
  say("- A second storey.", "- Ceiling fans.", "- Shade from fences, trees and other buildings.", "- The true shape of a room that is not a rectangle. The model uses the rectangle around it.")

  notes = unique(vcat(d.notes, r.notes))
  say("## Notes from the run")
  say(isempty(notes) ? "The model and EnergyPlus gave no notes." : join(("- " * n for n in notes), "\n"))
  join(out, "\n\n") * "\n"
end

"The files of a run that a surveyor can read: the model that EnergyPlus got, EnergyPlus's report, and its log"
const KEPT = ("house.epJSON", "eplustbl.htm", "eplusout.err")

"""
Run a house and its reference house, and write the page for a building surveyor to `file`.
`source` is the plan's text and `weather` is a weather file in EnergyPlus's EPW format. The
settings are those of `verify`. It returns what `verify` returns.

A folder beside the page, with the page's name and " files", gets three files for each house:
the model that EnergyPlus got, EnergyPlus's own report, and its log.
"""
report(file::AbstractString, source::AbstractString, weather::AbstractString; fabric::Fabric=Fabric(source), climate_zone::Integer=7,
       height::Real=2.4, vented::Bool=false, day::Date=today(), settings...) = begin
  plan = compile_sync(source)
  v = verify(plan, weather; fabric=fabric, climate_zone=climate_zone, height=height, vented=vented, settings...)
  page = report(v, plan, weather; fabric=fabric, climate_zone=climate_zone, height=height, vented=vented, day=day)
  kept = first(splitext(file)) * " files"
  for (name, y) in ("designed" => v.designed, "reference" => v.reference), f in KEPT
    isfile(joinpath(y.folder, f)) || continue
    mkpath(joinpath(kept, name))
    cp(joinpath(y.folder, f), joinpath(kept, name, f); force=true)
  end
  mkpath(dirname(abspath(file)))
  write(file, page * "\n## Files\n\nThe folder `$(basename(kept))` beside this page has three files for each house: `house.epJSON` is the model that EnergyPlus got, `eplustbl.htm` is EnergyPlus's own report, and `eplusout.err` is its log.\n")
  v
end

export report
