#=
The year's heating and cooling of a plan, for the sums of its page.

EnergyPlus takes several seconds for a year. So a year runs in the background, one at a time,
and its loads go in a file. A page then has them at once the next time that it opens.
=#
@use "github.com/jkroso/Prospects.jl" @def
@use "github.com/jkroso/JSON.jl" json parse_json
@use SHA: sha256
@use "./model" PlanResult
@use "./energyplus" Fabric Year energyplus kind
@use "./reference" verify

"""
A year's loads, in MJ: the heating and the cooling of each room, in the plan's order, and the
m² of floor that the house heats and cools. The reference house's two loads are NaN when there
is no reference house. `error` says why the year didn't run, and is "" when it did.
"""
@def struct Loads
  heating::Vector{Float64} = Float64[]
  cooling::Vector{Float64} = Float64[]
  heated::Float64 = 0.0
  reference_heating::Float64 = NaN
  reference_cooling::Float64 = NaN
  error::String = ""
end

"The climate zone that has a reference house in reference.jl"
const WITH_REFERENCE = 7

const STAMPS = Dict{String,Tuple{Float64,Int,String}}()
"""
A name for what a weather file holds, so that the same weather at another path, or in a newer
copy, is the same weather. A file that isn't there has its path as its name.
"""
stamp(weather::AbstractString) = begin
  isfile(weather) || return "none at " * weather
  at, size = mtime(weather), filesize(weather)
  had = get(STAMPS, weather, nothing)
  had !== nothing && had[1] == at && had[2] == size && return had[3]
  s = bytes2hex(open(sha256, weather))
  length(STAMPS) > 64 && empty!(STAMPS)
  STAMPS[weather] = (at, size, s)
  s
end

"A name for the year of this plan's text, weather, climate zone and fabric"
key(source::AbstractString, weather::AbstractString, zone::Integer, fabric::Fabric) =
  bytes2hex(sha256(join((source, stamp(weather), zone, (getfield(fabric, k) for k in fieldnames(Fabric))...), '\0')))[1:24]

folder() = joinpath(tempdir(), "archlang_ladder_loads")
const KNOWN = Dict{String,Loads}()
const LOCK = ReentrantLock()
"The key of the year that runs now, or \"\""
const RUNNING = Ref("")

"""
Run the year of a compiled plan, and wait for it. `zone` is the code's climate zone, or 0 when
the page gives none. Climate zone 7 runs the reference house too.
"""
loads(plan::PlanResult, weather::AbstractString, zone::Integer, fabric::Fabric; settings...) = begin
  from(y::Year) = (heating=y.heating, cooling=y.cooling, heated=sum(y.floor[y.kinds .!= :service]; init=0.0))
  if zone == WITH_REFERENCE
    v = verify(plan, weather; fabric=fabric, climate_zone=zone, settings...)
    Loads(; from(v.designed)..., reference_heating=sum(v.reference.heating), reference_cooling=sum(v.reference.cooling))
  else
    Loads(; from(energyplus(plan, weather; fabric=fabric, climate_zone=zone == 0 ? 6 : zone, settings...))...)
  end
end

"The loads of the year named `key`, from this session or from its file. Nothing when the year hasn't run"
known(key::AbstractString) = lock(LOCK) do
  haskey(KNOWN, key) && return KNOWN[key]
  file = joinpath(folder(), key * ".json")
  isfile(file) || return nothing
  try
    d = parse_json(read(file, String))
    ref = get(d, "reference", nothing)
    KNOWN[key] = Loads(heating=Float64.(d["heating"]), cooling=Float64.(d["cooling"]), heated=Float64(d["heated"]),
                       reference_heating=ref === nothing ? NaN : Float64(ref[1]), reference_cooling=ref === nothing ? NaN : Float64(ref[2]))
  catch
    nothing
  end
end

"Keep the loads of the year named `key`. A year that ran goes in a file too"
keep!(key::AbstractString, l::Loads) = lock(LOCK) do
  KNOWN[key] = l
  isempty(l.error) || return l
  d = Dict{String,Any}("heating" => l.heating, "cooling" => l.cooling, "heated" => l.heated)
  isnan(l.reference_heating) || (d["reference"] = [l.reference_heating, l.reference_cooling])
  try
    mkpath(folder())
    write(joinpath(folder(), key * ".json"), json(d))
  catch
  end
  l
end

running() = !isempty(RUNNING[])

"""
Start the year named `key` in the background, unless a year runs already. True when it started.
`known(key)` has its loads when it is done. A year that fails has loads with an `error`.
"""
start!(key::AbstractString, plan::PlanResult, weather::AbstractString, zone::Integer, fabric::Fabric; settings...) = begin
  lock(LOCK) do
    running() && return false
    RUNNING[] = String(key)
    true
  end || return false
  Threads.@spawn try
    keep!(key, loads(plan, weather, zone, fabric; settings...))
  catch err
    keep!(key, Loads(error=err isa ErrorException ? err.msg : sprint(showerror, err)))
  finally
    RUNNING[] = ""
  end
  true
end

export Loads, key, known, keep!, start!, running, loads, WITH_REFERENCE
