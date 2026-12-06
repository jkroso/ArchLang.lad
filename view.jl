@use "github.com/jkroso/URI.jl/FS" => FS
@use "github.com/jkroso/UI.jl" Box Column px Alignment radius border background padding redraw_in! window_of focus
@use SHA: sha256
@use "./model" PlanResult
@use "./engine" => Engine
@use "./source_edit" slugify_room starter_plan
@use "./syntax" archlang_language
@use "./host" LADDER set_ladder! has_ladder ladder palette surface_back ui_label host_editor rasterize_svg forget_svg! notify_news! notify_toast! notify_untoast! values_of_page touch_lru!
@use "./canvas" svg_cache_dir format_dim_human
@use "./params" plan_params page_given FromPage
@use "./arch_view" ArchView active_result edited set_source! save_file! reload_file! reread_file! history history! export_plan! tick! show_checks! give! compiled source_hash_hex
@use "./energyplus" Fabric
@use "./loads" => Yearly
@use "./agent" => Agent

const ArchFile = Union{FS.File{:arch}, FS.File{:ARCH}}

struct ArchExportFormat
  format::Symbol
  label::String
  about::String
end

const ARCH_EXPORT_FORMATS = (
  ArchExportFormat(:svg, "SVG", "2D architectural vector drawing"),
  ArchExportFormat(:dxf, "DXF", "CAD exchange file"),
  ArchExportFormat(:pdf, "PDF", "Printable architectural drawing"),
  ArchExportFormat(:png, "PNG", "Raster image"),
  ArchExportFormat(:glb, "GLB", "3D glTF model"),
)

const METHODS_LADDER = Ref{Any}(nothing)
const PREVIEW_SVG_FILES = String[]
const PREVIEW_SVG_KEYS = String[]
const MAX_PREVIEW_CACHE = 8
const PREVIEW_LOCK = ReentrantLock()
const PREVIEW_JOBS = Dict{Tuple{String,String},Any}()
const PREVIEW_JOB_ORDER = Tuple{String,String}[]
const MAX_PREVIEW_JOBS = 64
const CMD_DEPS_LOCK = ReentrantLock()
const CMD_DEPS_PENDING = Ref{Any}(nothing)
const CMD_DEPS_ACTIVE = Ref{Bool}(false)

# --- Formatting & data helpers -----------------------------------------------------------

format_metric(x::Real; digits::Int=2) = begin
  r = round(Float64(x); digits=digits)
  isinteger(r) ? string(round(Int, r)) : string(r)
end

escape_html(s::AbstractString) =
  replace(String(s), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;")

parse_export_format(text::AbstractString) = begin
  q = lowercase(strip(String(text)))
  isempty(q) && return nothing
  for f in ARCH_EXPORT_FORMATS
    (q == String(f.format) || q == lowercase(f.label)) && return f
  end
  nothing
end

starter_block_lines() =
  String["```archlang"; String.(split(rstrip(starter_plan("Studio"), '\n'), '\n')); "```"; ""]

starter_block_caret() = (length(starter_block_lines()), 0)

plan_title_from_lines(lines::Vector{String}, i::Int, close::Int) = begin
  for k in (i + 1):(close - 1)
    1 <= k <= length(lines) || continue
    m = match(r"^\s*plan\s+\"([^\"]+)\"", lines[k])
    m !== nothing && !isempty(strip(m.captures[1])) && return String(strip(m.captures[1]))
  end
  ""
end

cached_plan_for_source(src::AbstractString) = begin
  s = String(src)
  isempty(strip(s)) && return nothing
  Engine.cache_get(Engine.COMPILE_CACHE, Engine.source_hash(s))
end

plan_var_name(res::PlanResult) = begin
  t = strip(res.title)
  isempty(t) && return "plan"
  s = slugify_room(t)
  s == "room" && !occursin(r"room"i, t) ? "plan" : s
end

"""
Build a single structured Ladder sheet/inline-sum `(name, expr)` NamedTuple binding from a compiled `PlanResult`.
With the loads of the plan's year, the plan and each room also have `heating` and `cooling`, in MJ for the year,
and the plan has `heated_area`, and `reference` when the year has a reference house: see `take_year!`.
"""
plan_block_names(res::Union{Nothing,PlanResult}, year::Union{Nothing,Yearly.Loads}=nothing) = begin
  (res === nothing || !res.ok) && return Tuple{String,String}[]
  loads = year !== nothing && isempty(year.error) && length(year.heating) == length(res.rooms) ? year : nothing
  mj(x) = format_metric(x; digits=0) * "MJ"
  used = Dict{String,Int}()
  room_entries = String[]
  for (k, r) in enumerate(res.rooms)
    base = slugify_room(isempty(r.label) ? r.id : r.label)
    cnt = get(used, base, 0) + 1
    used[base] = cnt
    slug = cnt == 1 ? base : "$(base)_$(cnt)"
    entry = "$(slug) = (area = $(format_metric(r.area_m2))m^2, net_area = $(format_metric(r.net_area_m2))m^2, width = $(format_metric(r.w / 1000.0; digits=3))m, depth = $(format_metric(r.h / 1000.0; digits=3))m, doors = $(r.doors), windows = $(r.windows)" *
            (loads === nothing ? "" : ", heating = $(mj(loads.heating[k])), cooling = $(mj(loads.cooling[k]))") * ")"
    push!(room_entries, entry)
  end
  rooms_expr = isempty(room_entries) ? "NamedTuple()" : "(" * join(room_entries, ", ") * ",)"
  expr = "(area = $(format_metric(res.total_area_m2))m^2, net_area = $(format_metric(res.net_area_m2))m^2, doors = $(res.door_count), windows = $(res.window_count), rooms = $(rooms_expr)" *
         (loads === nothing ? "" : ", heating = $(mj(sum(loads.heating))), cooling = $(mj(sum(loads.cooling))), heated_area = $(format_metric(loads.heated))m^2" *
            (isnan(loads.reference_heating) ? "" : ", reference = (heating = $(mj(loads.reference_heating)), cooling = $(mj(loads.reference_cooling)))")) * ")"
  Tuple{String,String}[(plan_var_name(res), expr)]
end

"Build a headed room schedule table `Vector{Vector{String}}` from a compiled `PlanResult`."
room_schedule_rows(res::Union{Nothing,PlanResult}) = begin
  (res === nothing || !res.ok || isempty(res.rooms)) && return Vector{String}[]
  rows = Vector{String}[["Room", "Width", "Depth", "Area", "Doors", "Windows"]]
  for r in res.rooms
    name = isempty(r.label) ? r.id : r.label
    push!(rows, String[
      name,
      format_dim_human(r.w),
      format_dim_human(r.h),
      "$(format_metric(r.area_m2)) m²",
      string(r.doors),
      string(r.windows),
    ])
  end
  rows
end

# --- Block protocol implementation -------------------------------------------------------

arch_block_lang(e, v::ArchView) = begin
  if e !== nothing
    reg = get(e.nodes, :block_registry, nothing)
    if reg !== nothing
      for (lang, _, node) in reg
        node === v && return String(lang)
      end
    end
    if 1 <= v.first <= length(e.buf.lines)
      m = match(r"^\s*`{3,}\s*([A-Za-z0-9_-]+)", e.buf.lines[v.first])
      if m !== nothing
        lang = lowercase(String(m.captures[1]))
        (lang == "archlang" || lang == "arch") && return lang
      end
    end
  end
  "archlang"
end

wire_block_commit!(v::ArchView) = begin
  if v.on_commit_source === nothing
    v.on_commit_source = new_src -> begin
      has_ladder() || return nothing
      e = host_editor(v)
      e === nothing && return nothing
      lang = arch_block_lang(e, v)
      cleaned = String(rstrip(String(new_src), '\n'))
      new_lines = isempty(cleaned) ? String[] : String.(split(cleaned, '\n'))
      ladder().write_block!(v, lang, new_lines; reread=false)
      nothing
    end
  end
  if v.on_jump_line === nothing
    v.on_jump_line = line -> jump_to_block_line!(v, line)
  end
  v
end

jump_to_block_line!(v::ArchView, line::Int) = begin
  has_ladder() || return false
  e = host_editor(v)
  e === nothing && return false
  L = ladder()
  v.full && L.full!(v, false)
  b = e.buf
  target = clamp(v.first + line, 1, max(1, length(b.lines)))
  b.caret = b.anchor = (target, 0)
  if hasproperty(e, :plain) && !e.plain && isdefined(L, :page_level!)
    L.page_level!(e)
  end
  isdefined(L, :hold!) && L.hold!(e, target, 0px)
  window_of(e) !== nothing && focus(e)
  true
end

arch_reread!(v::ArchView, lines) = begin
  v.block_mode = true
  wire_block_commit!(v)
  vec_lines = lines isa Vector{String} ? lines : String.(lines)
  v.lines = vec_lines
  src = join(vec_lines, "\n")
  if src != v.source || (v.result === nothing && !v.compiling && !isempty(strip(src)))
    set_source!(v, src; immediate=true, from_disk=true)
  else
    v.saved_source = src
    v.dirty = false
  end
  v
end

arch_block_tick!(v::ArchView) = begin
  prev_ver = v.result_version
  e = host_editor(v)
  e === nothing || take_page!(v, e)
  tick!(v, e)
  e === nothing || try take_year!(v, e) catch err; @warn "ArchLang: the plan's year failed" exception=(err, catch_backtrace()) maxlog=3 end
  if v.result_version != prev_ver && has_ladder()
    L = ladder()
    if isdefined(L, :table_reads)
      L.table_reads[] += 1
    end
    e !== nothing && window_of(e) !== nothing && redraw_in!(e, 0)
  end
  v
end

"""
Give the parameters of the plan of the block `v` the values that its page,
the page of the editor `e`, gives them: see params.jl. A value that uses the
numbers that the plan gives the page isn't one of them.
"""
take_page!(v::ArchView, e) = begin
  had = get(v.parts, :params, nothing)
  params = had !== nothing && had[1] == v.source ? had[2] : plan_params(v.source)
  v.parts[:params] = (v.source, params)
  if isempty(params)
    give!(v, Dict{String,String}(), FromPage[])
    return v
  end
  res = active_result(v)
  lines = String.(split(v.source, '\n'))
  title = res !== nothing ? res.title : plan_title_from_lines(lines, 0, length(lines) + 1)
  page = values_of_page(e; besides=(plan_var_name(PlanResult(title=title)),))
  page === nothing && return v
  given, notes = page_given(params, page...)
  give!(v, given, notes)
end

"How long a plan must stay the same before its year starts, in seconds: a year takes several"
const YEAR_SETTLE_SEC = 0.8
"The loads of the last year of each plan block, by the block's own text, for a page that is read with no view of the block"
const YEARS = Dict{String,Yearly.Loads}()

"The loads of the year that the block `v` last got, or nothing"
year_of(v::ArchView) = (y = get(v.parts, :year, nothing); y === nothing ? nothing : y[2])

"True when the file at `path` is a weather file in EnergyPlus's EPW format, by how it starts"
isweather(path::AbstractString) = isfile(path) && open(io -> String(read(io, 9)), path) == "LOCATION,"

"""
The weather file that the page of the editor `e` loads from the web, or "". It is the copy that
Ladder keeps of what the page's first `load` block with a weather file's address got. The block's
`from` is the address of a file in EnergyPlus's EPW format.
"""
loaded_weather(e) = begin
  has_ladder() || return ""
  L = ladder()
  (isdefined(L, :FilterView) && isdefined(L, :load_url) && isdefined(L, :load_copy)) || return ""
  blocks = sort!([n for n in values(e.nodes) if n isa L.FilterView && !isempty(L.load_url(n))]; by=n -> n.n)
  for b in blocks
    copy = L.load_copy(L.load_url(b))
    isweather(copy) && return String(copy)
  end
  ""
end

"""
Get the year's heating and cooling of the plan of the block `v`, for the sums of its page,
the page of the editor `e`. The page says where the house is. Its weather is a file in
EnergyPlus's EPW format: the row `Weather file` of a sheet names its path, from the page's
folder, or else a `load` block gets it from a web address. `Climate zone` is the building
code's climate zone. With no weather, the plan has no year. The year runs in the background,
and the plan keeps the loads that it had until the new ones are there.
"""
take_year!(v::ArchView, e) = begin
  res = active_result(v)
  (res === nothing || !res.ok) && return v
  page = values_of_page(e; besides=(plan_var_name(res),))
  page === nothing && return v
  file = get(page[1], "weather_file", nothing)
  named = file isa AbstractString && !isempty(strip(file))
  loaded = named ? "" : loaded_weather(e)
  if !named && isempty(loaded)
    haskey(v.parts, :year) && (delete!(v.parts, :year); delete!(YEARS, v.source); v.result_version += UInt(1))
    delete!(v.parts, :year_wanted)
    notify_untoast!((:archlang_year, objectid(v)))
    return v
  end
  text = compiled(v)[1]
  res.source_hash == source_hash_hex(text) || return v # the plan is still on its way through the compiler
  zone = get(page[1], "climate_zone", 0)
  zone = zone isa Real && isfinite(zone) && 1 <= zone <= 8 ? round(Int, zone) : 0
  weather = named ? expanduser(String(strip(file))) : loaded
  isabspath(weather) || (weather = normpath(joinpath(dirname(e.buf.path), weather)))
  fabric = Fabric(page[1]; base=Fabric(text), skip=page[2])
  key = Yearly.key(text, weather, zone, fabric)
  had = get(v.parts, :year, nothing)
  had !== nothing && had[1] == key && return v
  got = isfile(weather) ? Yearly.known(key) : Yearly.Loads(error="There is no weather file at $weather")
  if got !== nothing
    v.parts[:year] = (key, got)
    delete!(v.parts, :year_wanted)
    if isempty(got.error)
      length(YEARS) > 64 && empty!(YEARS)
      YEARS[v.source] = got
      notify_untoast!((:archlang_year, objectid(v)))
    else
      notify_toast!((:archlang_year, objectid(v)), "The year's heating and cooling did not run", got.error)
    end
    v.result_version += UInt(1)
    return v
  end
  wanted = get(v.parts, :year_wanted, nothing)
  (wanted !== nothing && wanted[1] == key) || (wanted = v.parts[:year_wanted] = (key, time()))
  time() - wanted[2] >= YEAR_SETTLE_SEC && Yearly.start!(key, res, weather, zone, fabric)
  window_of(e) !== nothing && redraw_in!(e, 0.3)
  v
end

arch_before_save!(v::ArchView) = begin
  if v.block_mode && edited(v)
    wire_block_commit!(v)
    v.on_commit_source !== nothing && v.on_commit_source(v.source)
    v.saved_source = v.source
    v.dirty = false
  end
  v
end

arch_keyboard_part(v::ArchView) =
  (v.mode === :plan3d && v.viewer3d !== nothing) ? v.viewer3d : v.canvas

arch_block_outline(lines::Vector{String}, i::Int, close::Int) = begin
  L = ladder()
  title = plan_title_from_lines(lines, i, close)
  label = isempty(title) ? "Floor Plan" : title
  L.Entry(i, 7, label, "grid-1x2", min(close + 1, length(lines)))
end

arch_block_views_at(e, n::Int) = begin
  p = e.buf.path
  found = ArchView[]
  for lang in ("archlang", "arch")
    v = get(e.nodes, (:block, lang, p, n), nothing)
    v isa ArchView && push!(found, v)
  end
  found
end

arch_block_names_version(e, n::Int) = begin
  vs = arch_block_views_at(e, n)
  isempty(vs) && return UInt(0)
  length(vs) == 1 && return vs[1].result_version
  h = UInt(0)
  for v in vs
    h = hash(v.result_version, h)
  end
  h
end

arch_block_names_lines(lines) = begin
  src = join(lines, "\n")
  plan_block_names(cached_plan_for_source(src), get(YEARS, src, nothing))
end

arch_block_names(e, lines, n::Int) = begin
  src = join(lines, "\n")
  vs = arch_block_views_at(e, n)
  for v in vs
    if v.source == src
      res = active_result(v)
      res !== nothing && res.ok && return plan_block_names(res, year_of(v))
    end
  end
  cached = cached_plan_for_source(src)
  cached !== nothing && cached.ok && return plan_block_names(cached, get(YEARS, src, nothing))
  for v in vs
    (length(vs) == 1 || v.lines == lines) || continue
    res = active_result(v)
    res !== nothing && res.ok && return plan_block_names(res, year_of(v))
  end
  Tuple{String,String}[]
end

arch_block_tables!(e, i::Int, t::Int, under::AbstractString, out) = begin
  src = join(e.buf.lines[i+1:t-1], "\n")
  res = cached_plan_for_source(src)
  if res === nothing
    reg = get(e.nodes, :block_registry, nothing)
    if reg !== nothing
      p = e.buf.path
      for (lang, bpath, node) in reg
        if bpath == p && (lang == "archlang" || lang == "arch") && node isa ArchView &&
           (node.first == i || node.source == src)
          res = active_result(node)
          res !== nothing && res.ok && break
        end
      end
    end
  end
  rows = room_schedule_rows(res)
  length(rows) > 1 && push!(out, (first=i, last=t, under=String(under), rows=rows, headed=true, ranged=false))
  nothing
end

arch_block_html(e, v::ArchView) = begin
  res = active_result(v)
  if (res === nothing || !res.ok || isempty(res.svg)) && !isempty(strip(v.source))
    res = cached_plan_for_source(v.source)
    if res === nothing && Engine.deps_installed() && Engine.find_js_runtime() !== nothing
      res = try Engine.compile_sync(v.source) catch; nothing end
    end
  end
  if res !== nothing && res.ok && !isempty(res.svg)
    return "<div class=\"archlang-plan\">$(res.svg)</div>"
  end
  "<pre><code class=\"language-archlang\">$(escape_html(v.source))</code></pre>"
end

# --- `.arch` file view & preview hooks ---------------------------------------------------

jump_to_file_line!(e, v::ArchView, line::Int) = begin
  L = ladder()
  e.buf.view == :file && L.file_level!(e, :text)
  b = e.buf
  target = clamp(line, 1, max(1, length(b.lines)))
  b.caret = b.anchor = (target, 0)
  isdefined(L, :hold!) && L.hold!(e, target, 0px)
  window_of(e) !== nothing && focus(e)
  true
end

register_file_view!(e, v::ArchView) = begin
  list = get!(() -> ArchView[], e.nodes, :arch_file_views)::Vector{ArchView}
  any(x -> x === v, list) || push!(list, v)
  v
end

in_arch_node(node, v::ArchView) = begin
  cur = node
  while cur !== nothing
    cur === v && return true
    cur = hasfield(typeof(cur), :parent) ? getfield(cur, :parent) : nothing
  end
  false
end

sync_file_focus!(e, v::ArchView) = begin
  w = window_of(e)
  w === nothing && return nothing
  popup = hasproperty(e, :popup) ? e.popup : :none
  if popup == :none
    (w.focus === e || w.focus === nothing) && focus(v)
  elseif in_arch_node(w.focus, v)
    focus(e)
  end
  nothing
end

arch_file_view(e, path::AbstractString) = begin
  p = String(path)
  key = (:arch_file, p)
  v = get(e.nodes, key, nothing)
  if !(v isa ArchView)
    v = ArchView(path=p, block_mode=false)
    v.on_jump_line = line -> jump_to_file_line!(e, v, line)
    e.nodes[key] = v
    register_file_view!(e, v)
    if isfile(p)
      set_source!(v, read(p, String); immediate=true, from_disk=true)
    end
  else
    v.path = p
    v.block_mode = false
    v.on_jump_line === nothing && (v.on_jump_line = line -> jump_to_file_line!(e, v, line))
    register_file_view!(e, v)
  end
  L = ladder()
  L.own!(L.node!(L.Document, e, :document), v)
  e.buf.view == :file && sync_file_focus!(e, v)
  v
end

arch_file_edited(e, path::AbstractString) = begin
  v = get(e.nodes, (:arch_file, String(path)), nothing)
  v isa ArchView && edited(v)
end

arch_leave_file!(e, path::AbstractString) = begin
  v = get(e.nodes, (:arch_file, String(path)), nothing)
  if v isa ArchView && edited(v)
    try
      save_file!(v)
    catch err
      notify_toast!(:arch_save, "Couldn't save floor plan", sprint(showerror, err); kind=:error, in_window=e)
    end
  end
  nothing
end

arch_reload_file!(e, path::AbstractString) = begin
  p = String(path)
  v = get(e.nodes, (:arch_file, p), nothing)
  if v isa ArchView && isfile(p)
    reread_file!(v)
  end
  nothing
end

"The steps that Undo takes in the plan of the file at `path`, for the file's text: see Ladder's `file_view_history`"
arch_file_history(e, path::AbstractString) = history(arch_file_view(e, path))

"Take the steps that ⌘Z takes in the text of the file at `path`: see Ladder's `file_view_history!`"
arch_file_history!(e, path::AbstractString, text, undo, redo) = (history!(arch_file_view(e, path), text, undo, redo); nothing)

preview_svg_key(res::PlanResult) = begin
  isempty(res.svg) && return nothing
  h = isempty(res.source_hash) ? bytes2hex(sha256(res.svg)) : res.source_hash
  dir = svg_cache_dir()
  mkpath(dir)
  tag = first(h, min(16, length(h)))
  path = joinpath(dir, "preview_$(tag).svg")
  if !isfile(path)
    tmp = path * ".tmp.$(getpid())"
    write(tmp, res.svg)
    mv(tmp, path; force=true)
  end
  touch_lru!(PREVIEW_SVG_FILES, path, MAX_PREVIEW_CACHE, old -> rm(old; force=true))
  key = rasterize_svg(path, 840)
  key === nothing && return nothing
  touch_lru!(PREVIEW_SVG_KEYS, String(key), MAX_PREVIEW_CACHE, forget_svg!)
  key
end

set_preview_job!(key::Tuple{String,String}, val) = lock(PREVIEW_LOCK) do
  if !haskey(PREVIEW_JOBS, key)
    push!(PREVIEW_JOB_ORDER, key)
    while length(PREVIEW_JOB_ORDER) > MAX_PREVIEW_JOBS
      delete!(PREVIEW_JOBS, popfirst!(PREVIEW_JOB_ORDER))
    end
  end
  PREVIEW_JOBS[key] = val
end

get_preview_job(key::Tuple{String,String}) = lock(PREVIEW_LOCK) do
  get(PREVIEW_JOBS, key, nothing)
end

clear_preview_jobs!() = lock(PREVIEW_LOCK) do
  empty!(PREVIEW_JOBS)
  empty!(PREVIEW_JOB_ORDER)
  nothing
end

preview_notice_box(msg::AbstractString) =
  Box(padding(12px, 10px), radius(4px), background(surface_back()),
      border(1px, :solid, palette().line),
      ui_label(msg, 12px; color=palette().dim))

arch_file_preview(l, o::ArchFile, note) = begin
  path = string(o.path)
  isfile(path) || return nothing
  src = try read(path, String) catch; return nothing end
  isempty(strip(src)) && return nothing
  h = Engine.source_hash(src)
  job_key = (path, h)
  res = cached_plan_for_source(src)
  if res === nothing
    (Engine.deps_installed() && Engine.find_js_runtime() !== nothing) || return nothing
    status = get_preview_job(job_key)
    if window_of(l) !== nothing
      if status isa Tuple && status[1] === :error
        note("Preview unavailable")
        return preview_notice_box("Floor plan preview unavailable")
      elseif status !== :pending
        set_preview_job!(job_key, :pending)
        Engine.request_compile!((:arch_preview, path, h), src) do r, err
          if err !== nothing
            set_preview_job!(job_key, (:error, sprint(showerror, err)))
          elseif r === nothing || !r.ok
            msg = (r !== nothing && !isempty(r.diagnostics)) ? r.diagnostics[1].message : "Compilation failed"
            set_preview_job!(job_key, (:error, msg))
          else
            set_preview_job!(job_key, :done)
          end
          L = LADDER[]
          wake = (L !== nothing && isdefined(L, :STARTUP_WAKE)) ? L.STARTUP_WAKE[] : C_NULL
          wake != C_NULL && ccall(wake, Cvoid, ())
          nothing
        end
      end
      redraw_in!(l, 0.05)
      note("Rendering floor plan…")
      return preview_notice_box("Rendering floor plan…")
    else
      status isa Tuple && status[1] === :error && return nothing
      res = try
        Engine.compile_sync(src)
      catch err
        set_preview_job!(job_key, (:error, sprint(showerror, err)))
        return nothing
      end
      if res === nothing || !res.ok
        msg = (res !== nothing && !isempty(res.diagnostics)) ? res.diagnostics[1].message : "Compilation failed"
        set_preview_job!(job_key, (:error, msg))
        return nothing
      end
      set_preview_job!(job_key, :done)
    end
  end
  if !res.ok
    msg = isempty(res.diagnostics) ? "Compilation failed" : res.diagnostics[1].message
    set_preview_job!(job_key, (:error, msg))
    window_of(l) === nothing && return nothing
    note("Preview unavailable")
    return preview_notice_box("Floor plan preview unavailable")
  end
  area = round(res.total_area_m2; digits=1)
  n = res.room_count
  note("$(area) m² · $(n) $(n == 1 ? "room" : "rooms")")
  key = preview_svg_key(res)
  if key !== nothing && has_ladder()
    return ladder().framed(key, 260px; page=true)
  end
  title = isempty(res.title) ? basename(path) : res.title
  Box(padding(12px, 10px), radius(4px), background(surface_back()),
      border(1px, :solid, palette().line),
      Column(Alignment.Start, child_gap=4px,
             ui_label(title, 13px; color=palette().ink, weight="Semibold"),
             ui_label("$(area) m² · $(n) $(n == 1 ? "room" : "rooms")", 12px; color=palette().dim)))
end

# --- Frame tick & lifecycle --------------------------------------------------------------

refresh_installed_view!(v::ArchView) = begin
  v.deps_ok = nothing
  v.runtime_ok = nothing
  isempty(strip(v.source)) || set_source!(v, v.source; immediate=true, from_disk=!edited(v))
  v
end

drain_cmd_deps_install!(e) = begin
  got = lock(CMD_DEPS_LOCK) do
    x = CMD_DEPS_PENDING[]
    CMD_DEPS_PENDING[] = nothing
    x
  end
  got === nothing && return nothing
  ok, msg = got
  CMD_DEPS_ACTIVE[] = false
  if ok
    notify_news!(:archlang_deps, "ArchLang compiler installed", "Ready to render .arch plans."; in_window=e)
    seen = Set{UInt}()
    views = get(e.nodes, :arch_file_views, nothing)
    if views isa Vector{ArchView}
      for v in views
        oid = objectid(v)
        oid in seen && continue
        push!(seen, oid)
        refresh_installed_view!(v)
      end
    end
    reg = get(e.nodes, :block_registry, nothing)
    if reg !== nothing
      for (_, _, node) in reg
        node isa ArchView || continue
        oid = objectid(node)
        oid in seen && continue
        push!(seen, oid)
        refresh_installed_view!(node)
      end
    end
  else
    notify_toast!(:archlang_deps, "ArchLang install failed", first(String(msg), 120); kind=:error, in_window=e)
  end
  window_of(e) !== nothing && redraw_in!(e, 0)
  nothing
end

archlang_tick!(e) = begin
  views = get(e.nodes, :arch_file_views, nothing)
  if views isa Vector{ArchView} && !isempty(views)
    p = hasproperty(e, :buf) ? e.buf.path : ""
    for v in views
      if v.path == p || v.compiling || v.glb_loading || v.installing_deps ||
         v.exporting > 0 || v.pending_compile_at > 0.0
        tick!(v, e)
      end
    end
  end
  drain_cmd_deps_install!(e)
  CMD_DEPS_ACTIVE[] && window_of(e) !== nothing && redraw_in!(e, 0.1)
  nothing
end

# --- Active view discovery & palette commands --------------------------------------------

has_active_arch(e) = begin
  L = ladder()
  b = e.buf
  !isempty(b.path) && lowercase(splitext(b.path)[2]) == ".arch" && b.view in (:file, :text) && return true
  L.full_block(e) isa ArchView && return true
  if b.view == :markdown
    ks = L.kinds(b)
    for k in ks
      k.kind == L.Kind.fence && k.level == 0 && (k.lang == "archlang" || k.lang == "arch") && return true
    end
  end
  false
end

active_arch_view(e) = begin
  L = ladder()
  b = e.buf
  p = b.path
  if !isempty(p) && lowercase(splitext(p)[2]) == ".arch"
    b.view in (:file, :text) || return nothing
    v = get(e.nodes, (:arch_file, p), nothing)
    v isa ArchView && return v
    isfile(p) && return arch_file_view(e, p)
  end
  full = L.full_block(e)
  full isa ArchView && return full
  w = window_of(e)
  node = w === nothing ? nothing : w.focus
  while node !== nothing && node !== e
    node isa ArchView && return node
    node = hasfield(typeof(node), :parent) ? getfield(node, :parent) : nothing
  end
  if b.view == :markdown
    line = b.caret[1]
    ks = L.kinds(b)
    counts = Dict{String,Int}()
    target = nothing
    i = 1
    while i <= length(ks)
      k = ks[i]
      if k.kind == L.Kind.fence && k.level == 0
        t = L.codeblock(b, i)[2]
        if t > i && ks[t].kind == L.Kind.fence && ks[t].level == 1
          if k.lang == "archlang" || k.lang == "arch"
            n = counts[k.lang] = get(counts, k.lang, 0) + 1
            if i <= line <= t
              target = (k.lang, n, i, t)
              break
            elseif target === nothing
              target = (k.lang, n, i, t)
            end
          end
          i = t
        end
      end
      i += 1
    end
    if target !== nothing
      lang, n, i, t = target
      existed = haskey(e.nodes, (:block, lang, b.path, n))
      v = L.block_view(e, lang, n)
      v.first, v.last = i, t
      blk_lines = b.lines[i+1:t-1]
      if !existed || (v.lines != blk_lines && !edited(v))
        arch_reread!(v, blk_lines)
      end
      return v
    end
  end
  nothing
end

"Export the active ArchLang floor plan (SVG, DXF, PDF, PNG, or GLB) beside its file."
export_arch!(e, format::ArchExportFormat) = begin
  v = active_arch_view(e)
  v === nothing && error("No ArchLang floor plan is active.")
  dir, stem = if !isempty(v.path)
    (dirname(v.path), first(splitext(basename(v.path))))
  elseif !isempty(e.buf.path)
    (dirname(e.buf.path), first(splitext(basename(e.buf.path))) * "_plan")
  else
    (isempty(e.folder) ? tempdir() : e.folder, "plan")
  end
  outpath = joinpath(dir, "$(stem).$(format.format)")
  export_plan!(v, format.format, outpath; in_window=e)
  outpath
end

"Show the checks of the active ArchLang floor plan in its list of parts, and compile it again."
lint_arch!(e) = begin
  L = ladder()
  b = e.buf
  if !isempty(b.path) && lowercase(splitext(b.path)[2]) == ".arch" && b.view == :text
    L.file_level!(e, :file)
  end
  v = active_arch_view(e)
  v === nothing && error("No ArchLang floor plan is active.")
  show_checks!(v)
  set_source!(v, v.source; immediate=true, from_disk=!edited(v))
  v
end

"Auto-finish the active ArchLang floor plan using ArchLang's fixer and apply edits cleanly."
finish_arch!(e) = begin
  L = ladder()
  b = e.buf
  v = active_arch_view(e)
  v === nothing && error("No ArchLang floor plan is active.")
  text_file_mode = !v.block_mode && b.view == :text
  if v.block_mode || text_file_mode
    if L.readonly(b) || (hasproperty(b, :fixed) && b.fixed)
      notify_toast!(:archlang_finish, "File is read-only", "Cannot finish a read-only floor plan."; kind=:error, in_window=e)
      return (source=text_file_mode ? join(b.lines, "\n") : v.source, changed=false, changes_count=0)
    end
  end
  src = text_file_mode ? join(b.lines, "\n") : v.source
  res = Engine.finish_sync(src)
  if res.changed && res.source != src
    applied = true
    if v.block_mode
      cleaned = String(rstrip(res.source, '\n'))
      if cleaned != src
        set_source!(v, cleaned; immediate=true, from_disk=false)
        wire_block_commit!(v)
        v.on_commit_source !== nothing && v.on_commit_source(cleaned)
        v.saved_source = cleaned
        v.dirty = false
      else
        applied = false
      end
    elseif text_file_mode
      L.edit!(b, (1, 0), L.line_end(b, length(b.lines)), res.source)
    else
      set_source!(v, res.source; immediate=true, from_disk=false)
      sync_file_focus!(e, v)
    end
    if applied
      n = res.changes_count
      notify_news!(:archlang_finish, "Finished floor plan",
                   "Applied $(n) $(n == 1 ? "fix" : "fixes")."; in_window=e)
    else
      notify_news!(:archlang_finish, "Finished floor plan",
                   "No automatic changes needed."; in_window=e)
    end
  else
    notify_news!(:archlang_finish, "Finished floor plan",
                 "No automatic changes needed."; in_window=e)
  end
  res
end

"Create a new `.arch` floor plan with starter code in the current folder and open it."
new_floor_plan!(e, name::String) = begin
  L = ladder()
  raw = strip(name)
  isempty(raw) && (raw = "Floor Plan")
  stem = endswith(lowercase(raw), ".arch") ? raw[1:end-5] : raw
  isempty(strip(stem)) && (stem = "Floor Plan")
  dir = if !isempty(e.buf.path) && isdir(dirname(e.buf.path))
    dirname(e.buf.path)
  elseif !isempty(e.folder) && isdir(e.folder)
    e.folder
  else
    pwd()
  end
  path = if isdefined(L, :free_path)
    L.free_path(e, dir, stem, ".arch")
  else
    cand = joinpath(dir, stem * ".arch")
    k = 2
    while ispath(cand)
      cand = joinpath(dir, "$(stem) $(k).arch")
      k += 1
    end
    cand
  end
  write(path, starter_plan(stem))
  L.open!(e, path)
  isdefined(L, :list_files!) && L.list_files!(e)
  path
end

"Install or update the ArchLang Node.js compiler dependencies in the background."
install_archlang_compiler!(e) = begin
  if CMD_DEPS_ACTIVE[] || Engine.INSTALLING_DEPS[]
    notify_news!(:archlang_deps, "Installing ArchLang compiler…", "Installation is already in progress."; in_window=e)
    return false
  end
  if Engine.find_js_runtime() === nothing
    notify_toast!(:archlang_deps, "Node.js or Bun required",
                  "Install Node.js or Bun to compile ArchLang floor plans."; kind=:error, in_window=e)
    return false
  end
  CMD_DEPS_ACTIVE[] = true
  notify_news!(:archlang_deps, "Installing ArchLang compiler…", "Running package install in background."; in_window=e)
  Engine.install_deps_async!() do ok, msg
    lock(CMD_DEPS_LOCK) do
      CMD_DEPS_PENDING[] = (ok, msg)
    end
    L = LADDER[]
    wake = (L !== nothing && isdefined(L, :STARTUP_WAKE)) ? L.STARTUP_WAKE[] : C_NULL
    wake != C_NULL && ccall(wake, Cvoid, ())
  end
  window_of(e) !== nothing && redraw_in!(e, 0.1)
  true
end

# --- Registration & precompile-safe initialization ---------------------------------------

install_methods!(L::Module) = begin
  METHODS_LADDER[] === L && return nothing
  Core.eval(@__MODULE__, quote
    $L.entry_icon(::ArchFile) = "grid-1x2"
    $L.page_view(e, o::ArchFile) = arch_file_view(e, string(o.path))
    $L.page_covers(e, ::ArchFile) = true
    $L.page_edited(e, o::ArchFile) = arch_file_edited(e, string(o.path))

    $L.block_name(::Type{ArchView}) = "Floor Plan"
    $L.block_icon(::Type{ArchView}) = "grid-1x2"
    $L.block_make(::Type{ArchView}, n::Int) = ArchView(n=n, block_mode=true)
    $L.block_insert(::Type{ArchView}) = ("Floor Plan", starter_block_lines(), starter_block_caret())
    $L.block_outline(::Type{ArchView}, lines::Vector{String}, i::Int, close::Int) = arch_block_outline(lines, i, close)
    $L.block_table_kind(::Type{ArchView}) = "floor plan"
    $L.block_tables!(::Type{ArchView}, e, i::Int, t::Int, under::AbstractString, out) = arch_block_tables!(e, i, t, under, out)
    $L.block_names(::Type{ArchView}, lines) = arch_block_names_lines(lines)
    $L.block_names(::Type{ArchView}, e, lines, n::Int) = arch_block_names(e, lines, n)
    $L.block_names_version(::Type{ArchView}, e, n::Int) = arch_block_names_version(e, n)
    $L.block_names_whole(::Type{ArchView}) = true
    $L.block_html(e, v::ArchView) = arch_block_html(e, v)
    $L.reread!(v::ArchView, lines) = arch_reread!(v, lines)
    $L.block_tick!(v::ArchView) = arch_block_tick!(v)
    $L.before_save!(v::ArchView) = arch_before_save!(v)
    $L.keyboard_part(v::ArchView) = arch_keyboard_part(v)
    $L.before_fill!(v::ArchView, on::Bool) = (v.canvas.full = on; v)

    $L.choices_for(::Type{ArchExportFormat}, e) = collect(ARCH_EXPORT_FORMATS)
    $L.typed_as(::Type{ArchExportFormat}, text) = parse_export_format(text)
    $L.worded(f::ArchExportFormat) = f.label
    $L.sidenote(f::ArchExportFormat) = f.about
    $L.works_here(e, ::Val{:export_arch}) = has_active_arch(e)
    $L.works_here(e, ::Val{:lint_arch}) = has_active_arch(e)
    $L.works_here(e, ::Val{:finish_arch}) = has_active_arch(e)
  end)
  # The plan runs up to the window's top, with the file's path in its toolbar, as a SolidCraft design does
  isdefined(L, :crumb_in_page) && Core.eval(@__MODULE__, :($L.crumb_in_page(e, ::ArchFile) = true))
  # General FS.File extension hooks (Ladder >= 0.7.1)
  isdefined(L, :has_file_view) && Core.eval(@__MODULE__, :($L.has_file_view(::ArchFile) = true))
  isdefined(L, :file_view_label) && Core.eval(@__MODULE__, :($L.file_view_label(::ArchFile) = "the floor plan for the file"))
  isdefined(L, :leave_file_view!) && Core.eval(@__MODULE__, :($L.leave_file_view!(e, o::ArchFile) = arch_leave_file!(e, string(o.path))))
  isdefined(L, :reload_file_view!) && Core.eval(@__MODULE__, :($L.reload_file_view!(e, o::ArchFile) = arch_reload_file!(e, string(o.path))))
  # One list of the steps that ⌘Z takes goes between the file's text and its view
  isdefined(L, :file_view_history) && Core.eval(@__MODULE__, :($L.file_view_history(e, o::ArchFile) = arch_file_history(e, string(o.path))))
  isdefined(L, :file_view_history!) && Core.eval(@__MODULE__, :($L.file_view_history!(e, o::ArchFile, text, undo, redo) = arch_file_history!(e, string(o.path), text, undo, redo)))
  isdefined(L, :file_preview) && Core.eval(@__MODULE__, :($L.file_preview(l, o::ArchFile, note) = arch_file_preview(l, o, note)))
  # What a plan says to the agent beside it, and the functions that it gives the agent's code: see agent.jl
  isdefined(L, :Offer) && Core.eval(@__MODULE__, quote
    $L.Offer.about(v::ArchView) = Agent.about(v)
    $L.Offer.status(v::ArchView) = Agent.status(v)
    $L.Offer.tools(v::ArchView) = $L.Offer.Tool[$L.Offer.Tool(f, use, does) for (f, use, does) in Agent.TOOLS]
  end)
  METHODS_LADDER[] = L
  nothing
end

register_runtime!(L::Module) = begin
  isdefined(L, :register_language!) && isdefined(L, :Language) &&
    L.register_language!(("arch", "archlang"), archlang_language(L))
  L.BLOCKS["archlang"] = ArchView
  L.BLOCKS["arch"] = ArchView
  isdefined(L, :add_insert!) && L.add_insert!("Floor Plan", starter_block_lines(), starter_block_caret())
  L.EACH_FRAME[:archlang] = archlang_tick!
  L.AT_QUIT[:archlang] = () -> Engine.stop_worker!()

  group = "ArchLang"
  L.add_command!(export_arch!; name=:export_arch, group=group,
                 title="Export the active ArchLang floor plan (SVG, DXF, PDF, PNG, or GLB)")
  L.add_command!(lint_arch!; name=:lint_arch, group=group,
                 title="Run ArchLang lint diagnostics and show them in the plan's list")
  L.add_command!(finish_arch!; name=:finish_arch, group=group,
                 title="Auto-finish the active ArchLang floor plan (walls, doors, windows)")
  L.add_command!(new_floor_plan!; name=:new_floor_plan, group=group,
                 title="Create a new .arch floor plan in the current folder")
  L.add_command!(install_archlang_compiler!; name=:install_archlang_compiler, group=group,
                 title="Install or update the ArchLang Node.js compiler dependencies")
  nothing
end

register!(L::Module) = begin
  set_ladder!(L)
  install_methods!(L)
  register_runtime!(L)
  nothing
end

function __init__()
  has_ladder() && register!(ladder())
  nothing
end

if has_ladder()
  if Base.generating_output()
    install_methods!(ladder())
  else
    register!(ladder())
  end
end

export ArchFile, ArchExportFormat, ARCH_EXPORT_FORMATS,
       plan_block_names, room_schedule_rows, active_arch_view, has_active_arch, arch_block_lang,
       export_arch!, lint_arch!, finish_arch!, new_floor_plan!, install_archlang_compiler!,
       archlang_tick!, clear_preview_jobs!, get_preview_job, register!, take_year!, year_of, loaded_weather, isweather
