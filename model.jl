@use "github.com/jkroso/Prospects.jl" @def

"""
Resolved room geometry and source location.
`span_start`/`span_end` and `size_span_start`/`size_span_end` are 0-based
half-open `[start, end)` UTF-8 byte offsets into the source string (`0, 0` when
absent), so `String(codeunits(source)[start+1:end])` extracts the exact slice.
"""
@def struct RoomInfo
  id::String = ""
  label::String = ""
  x::Float64 = 0.0
  y::Float64 = 0.0
  w::Float64 = 0.0
  h::Float64 = 0.0
  area_m2::Float64 = 0.0
  net_area_m2::Float64 = 0.0
  doors::Int = 0
  windows::Int = 0
  adjacent::Vector{String} = String[]
  line::Int = 0
  span_start::Int = 0
  span_end::Int = 0
  size_span_start::Int = 0
  size_span_end::Int = 0
end

"""
Resolved wall polyline and source location.
`span_start`/`span_end` are 0-based half-open `[start, end)` UTF-8 byte offsets
into the source string (`0, 0` when absent).
"""
@def struct WallInfo
  id::String = ""
  category::String = ""
  thickness::Float64 = 0.0
  closed::Bool = false
  points::Vector{NTuple{2,Float64}} = NTuple{2,Float64}[]
  line::Int = 0
  span_start::Int = 0
  span_end::Int = 0
end

"""
Resolved door, window, or opening on a wall.
`span_start`/`span_end` are 0-based half-open `[start, end)` UTF-8 byte offsets
into the source string (`0, 0` when absent).
"""
@def struct OpeningInfo
  id::String = ""
  kind::String = ""
  x::Float64 = 0.0
  y::Float64 = 0.0
  width::Float64 = 0.0
  room_or_between::String = ""
  line::Int = 0
  span_start::Int = 0
  span_end::Int = 0
end

"""
Compile or lint diagnostic.
`span_start`/`span_end` are 0-based half-open `[start, end)` UTF-8 byte offsets
into the source string (`0, 0` when absent); `line` and `col` are 1-indexed.
"""
@def struct LintIssue
  severity::Symbol = :warning
  code::String = ""
  message::String = ""
  line::Int = 0
  col::Int = 0
  span_start::Int = 0
  span_end::Int = 0
  hint::String = ""
  fix::String = ""
end

@def struct PlanResult
  ok::Bool = false
  title::String = ""
  svg::String = ""
  view_box::NTuple{4,Float64} = (0.0, 0.0, 0.0, 0.0)
  bounds::NTuple{4,Float64} = (0.0, 0.0, 0.0, 0.0)
  rooms::Vector{RoomInfo} = RoomInfo[]
  walls::Vector{WallInfo} = WallInfo[]
  openings::Vector{OpeningInfo} = OpeningInfo[]
  diagnostics::Vector{LintIssue} = LintIssue[]
  total_area_m2::Float64 = 0.0
  net_area_m2::Float64 = 0.0
  room_count::Int = 0
  door_count::Int = 0
  window_count::Int = 0
  source_hash::String = ""
end

as_float(v, default=0.0) = v isa Real && !(v isa Bool) && isfinite(Float64(v)) ? Float64(v) : default
as_int(v, default=0) = v isa Real && !(v isa Bool) && isfinite(Float64(v)) ? round(Int, Float64(v)) : default
as_str(v, default="") = v === nothing ? default : string(v)
as_bool(v, default=false) = v isa Bool ? v : default
as_vec(v) = v isa AbstractVector ? v : Any[]

as_tuple4(v) = v isa AbstractVector && length(v) == 4 ?
  (as_float(v[1]), as_float(v[2]), as_float(v[3]), as_float(v[4])) :
  (0.0, 0.0, 0.0, 0.0)

as_severity(v) = begin
  s = lowercase(as_str(v, "warning"))
  s == "error" ? :error : s == "info" ? :info : :warning
end

parse_room(d::AbstractDict) = RoomInfo(
  id = as_str(get(d, "id", "")),
  label = as_str(get(d, "label", "")),
  x = as_float(get(d, "x", 0.0)),
  y = as_float(get(d, "y", 0.0)),
  w = as_float(get(d, "w", 0.0)),
  h = as_float(get(d, "h", 0.0)),
  area_m2 = as_float(get(d, "area_m2", 0.0)),
  net_area_m2 = as_float(get(d, "net_area_m2", 0.0)),
  doors = as_int(get(d, "doors", 0)),
  windows = as_int(get(d, "windows", 0)),
  adjacent = String[as_str(x) for x in as_vec(get(d, "adjacent", nothing))],
  line = as_int(get(d, "line", 0)),
  span_start = as_int(get(d, "span_start", 0)),
  span_end = as_int(get(d, "span_end", 0)),
  size_span_start = as_int(get(d, "size_span_start", 0)),
  size_span_end = as_int(get(d, "size_span_end", 0)),
)

parse_points(v) = begin
  pts = NTuple{2,Float64}[]
  v isa AbstractVector || return pts
  for p in v
    if p isa AbstractVector && length(p) >= 2
      push!(pts, (as_float(p[1]), as_float(p[2])))
    elseif p isa AbstractDict
      push!(pts, (as_float(get(p, "x", 0.0)), as_float(get(p, "y", 0.0))))
    end
  end
  pts
end

parse_wall(d::AbstractDict) = WallInfo(
  id = as_str(get(d, "id", "")),
  category = as_str(get(d, "category", "")),
  thickness = as_float(get(d, "thickness", 0.0)),
  closed = as_bool(get(d, "closed", false)),
  points = parse_points(get(d, "points", Any[])),
  line = as_int(get(d, "line", 0)),
  span_start = as_int(get(d, "span_start", 0)),
  span_end = as_int(get(d, "span_end", 0)),
)

parse_opening(d::AbstractDict) = OpeningInfo(
  id = as_str(get(d, "id", "")),
  kind = as_str(get(d, "kind", "")),
  x = as_float(get(d, "x", 0.0)),
  y = as_float(get(d, "y", 0.0)),
  width = as_float(get(d, "width", 0.0)),
  room_or_between = as_str(get(d, "room_or_between", "")),
  line = as_int(get(d, "line", 0)),
  span_start = as_int(get(d, "span_start", 0)),
  span_end = as_int(get(d, "span_end", 0)),
)

parse_issue(d::AbstractDict) = LintIssue(
  severity = as_severity(get(d, "severity", "warning")),
  code = as_str(get(d, "code", "")),
  message = as_str(get(d, "message", "")),
  line = as_int(get(d, "line", 0)),
  col = as_int(get(d, "col", 0)),
  span_start = as_int(get(d, "span_start", 0)),
  span_end = as_int(get(d, "span_end", 0)),
  hint = as_str(get(d, "hint", "")),
  fix = as_str(get(d, "fix", "")),
)

parse_plan_result(d::AbstractDict) = PlanResult(
  ok = as_bool(get(d, "ok_compile", get(d, "ok", false))),
  title = as_str(get(d, "title", "")),
  svg = as_str(get(d, "svg", "")),
  view_box = as_tuple4(get(d, "view_box", nothing)),
  bounds = as_tuple4(get(d, "bounds", nothing)),
  rooms = RoomInfo[parse_room(r) for r in as_vec(get(d, "rooms", nothing)) if r isa AbstractDict],
  walls = WallInfo[parse_wall(w) for w in as_vec(get(d, "walls", nothing)) if w isa AbstractDict],
  openings = OpeningInfo[parse_opening(o) for o in as_vec(get(d, "openings", nothing)) if o isa AbstractDict],
  diagnostics = LintIssue[parse_issue(i) for i in as_vec(get(d, "diagnostics", nothing)) if i isa AbstractDict],
  total_area_m2 = as_float(get(d, "total_area_m2", 0.0)),
  net_area_m2 = as_float(get(d, "net_area_m2", 0.0)),
  room_count = as_int(get(d, "room_count", 0)),
  door_count = as_int(get(d, "door_count", 0)),
  window_count = as_int(get(d, "window_count", 0)),
  source_hash = as_str(get(d, "source_hash", "")),
)

export RoomInfo, WallInfo, OpeningInfo, LintIssue, PlanResult, parse_plan_result
