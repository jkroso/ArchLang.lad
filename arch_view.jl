@use "github.com/jkroso/Prospects.jl" @def
@use "github.com/jkroso/MiniFB.jl" KeyPress KeyRelease Keys onkey
@use "github.com/jkroso/UI.jl" Box Stack Column Row Scroll Text Icon SemanticUI GrowType Alignment WrapMode width height padding background border radius shadow px describe handled window_of focus ishovered cursor redraw_in! rect STLViewer show! fit_model!
@use SHA: sha256
@use Colors: @colorant_str, RGBA
@use "./model" RoomInfo LintIssue GlbData PlanResult
@use "./engine" compile_sync export_file_sync finish_sync request_compile! request_glb_data! install_deps_async! deps_installed find_js_runtime
@use "./canvas" ArchCanvas fit_view! zoom_at! set_canvas_result! format_dim_human humanize_name
@use "./pick3d" Arch3DStage
@use "./inspector" INSPECTOR_W find_selected_object apply_property_edit build_properties_drawer prop_btn!
@use "./params" FromPage Move given_source moved_back param_rows sheet_edit
@use "./panels" RIBBON_ROW faded mixed panel_colour panel_look Press Card Grip icon_look tab_look tool_look word_look divider menu!
@use "./host" LADDER palette dark_theme surface_back sans_font ui_label host_editor notify_news! notify_toast! notify_untoast! choose_save_path save_host_page! toggle_fullscreen! export_png_fallback sheet_input input_rows set_input_rows! input_row input_wide

const COMPILE_DEBOUNCE_SEC = 0.15
const EXPORT_FORMATS = ((:svg, "SVG Vector"), (:dxf, "DXF CAD"), (:pdf, "PDF Drawing"), (:png, "PNG Image"), (:glb, "GLB 3D Model"))
"The icon and the short name of each kind of file that a plan exports to, for the toolbar"
const EXPORT_BUTTONS = ((:svg, "filetype-svg", "SVG"), (:pdf, "filetype-pdf", "PDF"), (:dxf, "file-earmark-ruled", "DXF"),
                        (:png, "filetype-png", "PNG"), (:glb, "box", "GLB"))
const BLOCK_ROUND = 8px
"How wide the list of the plan's parts at the left is"
const BROWSER_W = 244px
"How tall a line of that list is"
const ROW_H = 26px
"The folders of the list that are closed when a plan is first shown"
const FIRST_CLOSED = ("Walls", "Doors", "Windows", "Openings", "Furniture")
"How many changes Undo can take back"
const UNDO_MOST = 200
const GROW = GrowType.Grow
const CLEAR = RGBA(0.0, 0.0, 0.0, 0.0)

fixed_w(w) = width(preferred=w, grow=GrowType.None)
source_hash_hex(s::AbstractString) = bytes2hex(sha256(String(s)))

@def mutable struct ArchView <: SemanticUI
  path::String = ""
  block_mode::Bool = false
  n::Int = 0
  first::Int = 0
  last::Int = 0
  lines::Vector{String} = String[]
  full::Bool = false
  tall::px = 420px
  pinned::px = 0px
  mode::Symbol = :plan2d
  drawer::Symbol = :none
  source::String = ""
  saved_source::String = ""
  dirty::Bool = false
  result::Union{Nothing,PlanResult} = nothing
  last_good::Union{Nothing,PlanResult} = nothing
  result_version::UInt = UInt(0)
  compiling::Bool = false
  error_msg::String = ""
  pending_compile_at::Float64 = 0.0
  pending_lock::ReentrantLock = ReentrantLock()
  pending_result::Ref{Any} = Ref{Any}(nothing)
  pending_glb::Ref{Any} = Ref{Any}(nothing)
  pending_deps::Ref{Any} = Ref{Any}(nothing)
  pending_exports::Vector{Any} = Any[]
  exporting::Int = 0
  last_export::Any = nothing
  canvas::ArchCanvas = ArchCanvas()
  viewer3d::Any = nothing
  stage3d::Any = nothing
  glb_hash::String = ""
  glb_requested_hash::String = ""
  glb_data::Union{Nothing,GlbData} = nothing
  glb_bytes::Union{Nothing,Vector{UInt8}} = nothing
  glb_loading::Bool = false
  glb_error::String = ""
  show_roof::Bool = false
  browsing::Union{Nothing,Bool} = nothing   # the list at the left is open; nothing until it's opened or closed, see `browsing`
  closed::Set{String} = Set{String}(FIRST_CLOSED)   # the folders of that list that are closed
  told::Set{String} = Set{String}()   # the checks that fail and that a toast has told of, see `tell_checks!`
  undo::Vector{String} = String[]           # the plan's file as it was before each change, for Undo: see `remember!`
  redo::Vector{String} = String[]
  kept::String = ""                         # the plan's file after the last change that Undo can take back
  installing_deps::Bool = false
  deps_error::String = ""
  runtime_ok::Union{Nothing,Bool} = nothing
  deps_ok::Union{Nothing,Bool} = nothing
  on_commit_source::Any = nothing
  on_jump_line::Any = nothing
  parts::Dict{Any,Any} = Dict{Any,Any}()
  wired::Bool = false
  preview_dirty::Bool = false
  given::Dict{String,String} = Dict{String,String}()   # the page's value of each parameter that the page gives one, as the plan's code: see params.jl
  from_page::Vector{FromPage} = FromPage[]              # what the page gives each parameter that it names, and why the plan doesn't use a value: see `tell_page!`
end

@def mutable struct ArchButton <: SemanticUI
  of::Any = nothing
  action::Any = :none
  icon::String = ""
  words::String = ""
  on::Bool = false
  off::Bool = false
  accent::Bool = false
  badge_color::Any = nothing
end

@def mutable struct ArchDrawerRow <: SemanticUI
  of::Any = nothing
  kind::Symbol = :lint
  line::Int = 0
  item_id::String = ""
  title::String = ""
  subtitle::String = ""
  dot_color::Any = nothing
end

# --- State helpers & lifecycle -----------------------------------------------------------

part!(make, v::ArchView, key) = begin
  node = get!(make, v.parts, key)
  node.parent === nothing && setfield!(node, :parent, v)
  node
end

has_selection(v::ArchView) =
  v.canvas.selected_kind !== nothing && v.canvas.selected_kind !== :none && !isempty(v.canvas.selected_id)

select_object!(v::ArchView, kind::Union{Nothing,Symbol}, id::AbstractString="") = begin
  if kind === nothing || kind === :none || isempty(id)
    v.canvas.selected_kind = nothing
    v.canvas.selected_id = ""
    v.drawer === :properties && (v.drawer = :none)
  else
    v.canvas.selected_kind = kind
    v.canvas.selected_id = String(id)
    v.drawer = :properties
  end
  v
end

"The kinds of part that have a line in the list and show in 3D"
const SHOWN_KINDS = (:room, :door, :window, :opening, :furniture, :wall)

"""
The part whose line in the list the mouse is over, as `(kind, id)`, or nothing.
The roof's line gives `(:roof, "")`.
"""
pointed(v::ArchView) = begin
  for (key, node) in v.parts
    (key isa Tuple && length(key) == 2 && key[1] === :press && key[2] isa Tuple && key[2][1] === :row) || continue
    ishovered(node) || continue
    part = key[2][2]
    part === :roof && return (:roof, "")
    part isa Tuple && part[1] in SHOWN_KINDS && return (part[1], String(part[2]))
  end
  nothing
end

"The kind and the id of the part of the plan that a node of the 3D model's glTF file is made for, as its extras say"
made_for(node) = begin
  extras = node isa AbstractDict ? get(node, "extras", nothing) : nothing
  about = extras isa AbstractDict ? get(extras, "archlang", nothing) : nothing
  about isa AbstractDict ? (string(get(about, "kind", "")), string(get(about, "id", ""))) : ("", "")
end

"What the 3D model calls a kind of part. A room is its floor there."
glb_kind(kind::Symbol) = kind === :room ? "floor" : String(kind)

"Light the part whose line in the list the mouse is over in the 3D model, so you can see which part it is"
light_pointed!(v::ArchView) = begin
  v.viewer3d === nothing && return v
  p = pointed(v)
  v.viewer3d.lit = p === nothing ? nothing : begin
    kind, id = glb_kind(p[1]), p[2]
    node -> (made = made_for(node); made[1] == kind && (p[1] === :roof || made[2] == id))
  end
  v
end

wire_canvas!(v::ArchView) = begin
  c = v.canvas
  c.block_mode = v.block_mode
  c.full = v.full
  v.wired && return v
  setfield!(c, :parent, v)
  c.on_select = (kind, elem) -> begin
    select_object!(v, kind, elem === nothing ? "" : elem.id)
    nothing
  end
  c.on_jump_source = line -> jump_to_line!(v, line)
  c.on_drag_preview = new_src -> apply_canvas_source!(v, new_src; commit=false)
  c.on_drag_commit = new_src -> apply_canvas_source!(v, new_src; commit=true)
  c.on_interact = () -> nothing
  v.wired = true
  v
end

refresh_env!(v::ArchView) = begin
  v.runtime_ok = (find_js_runtime() !== nothing)
  v.deps_ok = deps_installed()
  (v.runtime_ok, v.deps_ok)
end

env_status(v::ArchView) =
  (v.runtime_ok === nothing || v.deps_ok === nothing) ? refresh_env!(v) : (v.runtime_ok::Bool, v.deps_ok::Bool)

"Active `PlanResult` shown on the 2D canvas: latest successful result, falling back to `last_good`."
active_result(v::ArchView) =
  (v.result !== nothing && v.result.ok) ? v.result :
  v.last_good !== nothing ? v.last_good :
  v.result

needs_3d(v::ArchView) = v.mode === :plan3d

edited(v::ArchView) = v.source != v.saved_source

summary_text(v::ArchView) = begin
  res = active_result(v)
  (res === nothing || !res.ok) && return ""
  area = round(res.total_area_m2; digits=1)
  n = res.room_count
  "$(area) m² · $(n) $(n == 1 ? "room" : "rooms")"
end

"A check that fails, as `tell_checks!` knows it from one compile to the next"
check_key(d) = "$(d.code)|$(d.message)"

"The toast about the check that `key` names, in the plan's window"
check_toast(v::ArchView, key) = (:archlang_check, objectid(v), key)

"Tell of the check `d` that fails in a toast. Its title says what's wrong and its words say how to fix it."
show_check!(v::ArchView, d) = begin
  push!(v.told, check_key(d))
  notify_toast!(check_toast(v, check_key(d)), d.message, d.hint; kind=:error, in_window=host_editor(v))
end

"""
Tell of each check of the plan `res` that fails, in a toast of its own, once.
A check that still fails after its toast is closed says nothing more, until it
passes and fails anew. A toast goes when its check passes. A plan that doesn't
compile has no checks, and its toasts stay as they are.
"""
tell_checks!(v::ArchView, res) = begin
  (res === nothing || !res.ok) && return v
  failing = filter(d -> d.severity in (:error, :warning), res.diagnostics)
  now = Set(check_key(d) for d in failing)
  for key in collect(v.told)
    key in now && continue
    delete!(v.told, key)
    notify_untoast!(check_toast(v, key); in_window=host_editor(v))
  end
  for d in failing
    check_key(d) in v.told || show_check!(v, d)
  end
  v
end

lint_counts(v::ArchView) = begin
  res = v.result
  res === nothing && return (errors=0, warnings=0, total=0)
  errs = count(d -> d.severity === :error, res.diagnostics)
  warns = length(res.diagnostics) - errs
  (errors=errs, warnings=warns, total=length(res.diagnostics))
end

dispatch_compile!(v::ArchView) = begin
  wire_canvas!(v)
  src = v.source
  if isempty(strip(src))
    v.compiling = false
    v.result = nothing
    v.last_good = nothing
    v.error_msg = ""
    v.glb_data = nothing
    v.glb_bytes = nothing
    v.glb_hash = ""
    v.glb_requested_hash = ""
    v.glb_error = ""
    v.glb_loading = false
    select_object!(v, nothing, "")
    set_canvas_result!(v.canvas, nothing; stale=false)
    return v
  end
  rt_ok, deps_ok = env_status(v)
  (rt_ok && deps_ok) || return v
  text, moves = compiled(v)
  h = source_hash_hex(text)
  v.compiling = true
  request_compile!(objectid(v), text) do res, err
    lock(v.pending_lock) do
      v.pending_result[] = (h, res, err, moves)
    end
  end
  v
end

"""
The text that the compiler reads for the plan of `v`: the plan's own, with
the page's value of each parameter that the page gives one. With it, where
those values are in it: see `given_source`.
"""
compiled(v::ArchView) = begin
  had = get(v.parts, :compiled, nothing)
  had !== nothing && had[1] == v.source && had[2] == v.given && return had[3]
  out = given_source(v.source, v.given)
  v.parts[:compiled] = (v.source, copy(v.given), out)
  out
end

"""
Give the parameters of the plan of `v` the values `given`, as the plan's
code by each one's name, and what the page says of them. The plan is
compiled again when the values have changed.
"""
give!(v::ArchView, given::AbstractDict, notes) = begin
  v.from_page = notes
  tell_page!(v, notes)
  given == v.given && return v
  v.given = Dict{String,String}(given)
  isempty(strip(v.source)) || (v.pending_compile_at = time())
  v
end

"The toast about a value of the page that the plan of `v` doesn't use"
page_toast(v::ArchView, key) = (:archlang_page, objectid(v), key)

"""
Tell of each value of the page that the plan doesn't use, in a toast of its
own, once, as `tell_checks!` tells of a check. Its title names the parameter
and its words say why. A toast goes when the plan can use the value, or the
page no longer gives one.
"""
tell_page!(v::ArchView, notes) = begin
  told = get!(() -> Set{String}(), v.parts, :page_told)::Set{String}
  refused = filter(f -> !isempty(f.why), notes)
  now = Set(f.name * "|" * f.why for f in refused)
  for key in collect(told)
    key in now && continue
    delete!(told, key)
    notify_untoast!(page_toast(v, key); in_window=host_editor(v))
  end
  for f in refused
    key = f.name * "|" * f.why
    key in told && continue
    push!(told, key)
    notify_toast!(page_toast(v, key), "The plan doesn't use the page's $(f.name)", f.why; kind=:error, in_window=host_editor(v))
  end
  v
end

glb_key(v::ArchView, src::AbstractString=compiled(v)[1]) = source_hash_hex(src) * (v.show_roof ? ":roof" : ":open")

dispatch_glb!(v::ArchView, h::String) = begin
  rt_ok, deps_ok = env_status(v)
  (rt_ok && deps_ok) || return v
  src = compiled(v)[1]
  roof = v.show_roof
  v.glb_loading = true
  v.glb_requested_hash = h
  v.glb_error = ""
  request_glb_data!(objectid(v), src; roof=roof) do gdata, err
    lock(v.pending_lock) do
      v.pending_glb[] = (h, gdata, err)
    end
  end
  v
end

# The model fills the view, under the panels, as the 2D plan does
"""
The viewer of the 3D model, which fills the view, under the panels. In a
block of a page that doesn't fill the window, it doesn't "fill": then a
scroll with no key held scrolls the page, and only ⌘ and a scroll zoom, as
in the 2D plan. Its own round border is then the block's.
"""
ensure_viewer3d!(v::ArchView) = begin
  fills = !v.block_mode || v.full
  if v.viewer3d === nothing
    p = isempty(v.path) ? "plan.glb" : v.path
    v.viewer3d = STLViewer(path=p, fill=fills, foot=false)
    setfield!(v.viewer3d, :parent, v.stage3d === nothing ? v : v.stage3d)
  else
    v.viewer3d.fill = fills
  end
  fills || (v.viewer3d.height = v.tall)
  v.viewer3d
end

ensure_stage3d!(v::ArchView) = begin
  viewer = ensure_viewer3d!(v)
  if v.stage3d === nothing
    stage = Arch3DStage(viewer=viewer, of=v)
    stage.on_pick = hit -> begin
      if hit === nothing
        select_object!(v, nothing, "")
      else
        select_object!(v, hit[1], hit[2])
      end
      nothing
    end
    setfield!(stage, :parent, v)
    setfield!(viewer, :parent, stage)
    v.stage3d = stage
  else
    v.stage3d.viewer = viewer
    v.stage3d.of = v
    setfield!(viewer, :parent, v.stage3d)
  end
  v.stage3d
end

apply_inspector_edit!(v::ArchView, prop::Symbol, val) = begin
  res = v.result
  (res !== nothing && res.ok && res.source_hash == source_hash_hex(compiled(v)[1])) || return v
  kind = v.canvas.selected_kind
  id = v.canvas.selected_id
  (kind === nothing || kind === :none || isempty(id)) && return v
  new_src = apply_property_edit(v.source, res, kind, id, prop, val)
  (new_src === nothing || new_src == v.source) && return v
  prop === :delete && select_object!(v, nothing, "")
  apply_canvas_source!(v, new_src; commit=true)
  v
end

"""
Keep the plan's file as it was before a change, so Undo can take the change
back. Only a plan in a file of its own keeps them: a plan in a page is part of
the page's text, and the page's own Undo takes back its changes.
"""
remember!(v::ArchView, s::AbstractString) = begin
  (v.block_mode || s == v.kept) && return v
  push!(v.undo, v.kept)
  length(v.undo) > UNDO_MOST && popfirst!(v.undo)
  empty!(v.redo)
  v.kept = String(s)
  v
end

apply_canvas_source!(v::ArchView, new_src::AbstractString; commit::Bool=false) = begin
  s = String(new_src)
  changed = (s != v.source)
  commit && remember!(v, s)
  v.source = s
  v.dirty = (v.source != v.saved_source)
  v.canvas.source = s
  if changed
    v.pending_compile_at = 0.0
    v.preview_dirty = !commit
    dispatch_compile!(v)
  end
  if commit && (changed || v.preview_dirty) && v.on_commit_source !== nothing
    v.preview_dirty = false
    v.on_commit_source(s)
  elseif commit
    v.preview_dirty = false
  end
  v
end

set_source!(v::ArchView, src::AbstractString; immediate::Bool=false, from_disk::Bool=false) = begin
  wire_canvas!(v)
  s = String(src)
  v.source = s
  v.canvas.source = s
  v.preview_dirty = false
  if from_disk
    v.saved_source = s
    v.dirty = false
    v.kept = s
    empty!(v.undo)
    empty!(v.redo)
  else
    remember!(v, s)
    v.dirty = (v.source != v.saved_source)
  end
  if immediate
    v.pending_compile_at = 0.0
    dispatch_compile!(v)
  else
    v.pending_compile_at = time() + COMPILE_DEBOUNCE_SEC
  end
  v
end

save_file!(v::ArchView) = begin
  isempty(v.path) && error("ArchView has no file path to save")
  write(v.path, v.source)
  v.saved_source = v.source
  v.dirty = false
  v
end

save_arch!(v::ArchView) = begin
  if v.block_mode
    v.on_commit_source !== nothing && v.on_commit_source(v.source)
    save_host_page!(v)
  elseif !isempty(v.path)
    try
      save_file!(v)
      notify_news!(:archlang_save, "Saved", basename(v.path); in_window=host_editor(v))
    catch err
      notify_toast!(:arch_save, "Couldn't save floor plan", sprint(showerror, err); kind=:error, in_window=host_editor(v))
    end
  end
  v
end

reload_file!(v::ArchView) = begin
  isempty(v.path) && error("ArchView has no file path to reload")
  isfile(v.path) || error("File not found: $(v.path)")
  set_source!(v, read(v.path, String); immediate=true, from_disk=true)
end

set_mode!(v::ArchView, mode::Symbol) = begin
  mode in (:plan2d, :plan3d) || error("Invalid ArchView mode: $mode")
  v.mode = mode
  v
end

jump_to_line!(v::ArchView, line::Int) = begin
  line > 0 || return v
  v.on_jump_line !== nothing && v.on_jump_line(line)
  v
end

export_plan!(v::ArchView, format::Symbol, outpath::AbstractString; in_window=nothing) = begin
  fmt = Symbol(lowercase(String(format)))
  # The file is the plan as it's shown, with the page's values of its parameters
  src = compiled(v)[1]
  src_h = source_hash_hex(src)
  roof = v.show_roof
  dest = abspath(String(outpath))
  active = active_result(v)
  v.exporting += 1
  Threads.@spawn begin
    item = try
      try
        export_file_sync(src, dest, fmt; roof=roof)
        (kind=:ok, fmt=fmt, path=dest, svg="", in_window=in_window, err="")
      catch err
        if fmt === :png
          svg_text = if active !== nothing && active.ok && !isempty(active.svg) && active.source_hash == src_h
            active.svg
          else
            fresh = compile_sync(src)
            fresh.ok || error(isempty(fresh.diagnostics) ? "Plan has compilation errors" : fresh.diagnostics[1].message)
            fresh.svg
          end
          isempty(svg_text) && rethrow(err)
          (kind=:png_fallback, fmt=fmt, path=dest, svg=svg_text, in_window=in_window, err="")
        else
          rethrow(err)
        end
      end
    catch err
      (kind=:error, fmt=fmt, path=dest, svg="", in_window=in_window, err=sprint(showerror, err))
    end
    lock(v.pending_lock) do
      push!(v.pending_exports, item)
    end
    item
  end
end

start_install_deps!(v::ArchView) = begin
  v.installing_deps && return v
  v.installing_deps = true
  v.deps_error = ""
  install_deps_async!() do ok, msg
    lock(v.pending_lock) do
      v.pending_deps[] = (ok, msg)
    end
  end
  v
end

"Drain worker thread handoffs on UI thread 1, fire debounced compiles, sync split edits, and trigger lazy 3D GLB."
tick!(v::ArchView, e=nothing) = begin
  wire_canvas!(v)
  left_row!(v)

  # 1. Drain compiled 2D result (discard late results when source cleared or superseded)
  got_res = lock(v.pending_lock) do
    x = v.pending_result[]
    v.pending_result[] = nothing
    x
  end
  if got_res !== nothing
    src_hash, res, err = got_res
    # A result has no places to move when the compiler read the plan's own text
    moves = length(got_res) >= 4 ? got_res[4] : Move[]
    if isempty(strip(v.source))
      v.compiling = false
    elseif src_hash == source_hash_hex(compiled(v)[1])
      v.compiling = false
      # The places of the parts are in the plan's own text, which the panels change
      res === nothing || (res = moved_back(res, moves))
      v.result = res
      if res !== nothing && res.ok
        v.last_good = res
        v.error_msg = ""
        tell_checks!(v, res)
        if has_selection(v) && find_selected_object(res, v.canvas.selected_kind, v.canvas.selected_id) === nothing
          select_object!(v, nothing, "")
        end
        set_canvas_result!(v.canvas, res; stale=false)
      else
        err_diag = res === nothing ? nothing : findfirst(d -> d.severity === :error, res.diagnostics)
        v.error_msg = err_diag !== nothing ? res.diagnostics[err_diag].message :
                      err !== nothing ? sprint(showerror, err) : "Compilation failed"
        set_canvas_result!(v.canvas, active_result(v); stale=(v.last_good !== nothing))
      end
      v.canvas.source = v.source
      v.result_version += UInt(1)
    end
  end

  # 2. Drain compiled 3D GLB (discard late results when source cleared or superseded)
  got_glb = lock(v.pending_lock) do
    x = v.pending_glb[]
    v.pending_glb[] = nothing
    x
  end
  if got_glb !== nothing
    g_key, payload, err = got_glb
    if isempty(strip(v.source))
      v.glb_loading = false
    elseif g_key == glb_key(v)
      v.glb_loading = false
      gdata = payload isa GlbData ? payload : nothing
      bytes = payload isa GlbData ? payload.bytes : payload isa Vector{UInt8} ? payload : UInt8[]
      if !isempty(bytes)
        first_model = v.glb_bytes === nothing
        v.glb_hash = g_key
        v.glb_data = gdata
        v.glb_bytes = bytes
        v.glb_error = ""
        viewer = ensure_viewer3d!(v)
        show!(viewer, bytes)
        # The first model shows whole in the room that the panels leave. Later ones keep how it's seen.
        first_model && fit_3d!(v)
      else
        v.glb_error = err === nothing ? "Could not generate 3D model" : sprint(showerror, err)
      end
    elseif g_key == v.glb_requested_hash
      v.glb_loading = false
    end
  end

  # 3. Drain dependency install completion
  got_deps = lock(v.pending_lock) do
    x = v.pending_deps[]
    v.pending_deps[] = nothing
    x
  end
  if got_deps !== nothing
    ok, msg = got_deps
    v.installing_deps = false
    v.deps_error = ok ? "" : String(msg)
    refresh_env!(v)
    if ok && !isempty(strip(v.source))
      dispatch_compile!(v)
    end
  end

  # 3b. Drain completed exports on UI thread 1 (AppKit/Skia PNG fallback & toasts stay on thread 1)
  got_exports = lock(v.pending_lock) do
    isempty(v.pending_exports) && return Any[]
    out = copy(v.pending_exports)
    empty!(v.pending_exports)
    out
  end
  for item in got_exports
    v.exporting = max(0, v.exporting - 1)
    if item.kind === :ok
      v.last_export = (ok=true, format=item.fmt, path=item.path, error="")
      notify_news!(:archlang_export, "Exported $(uppercase(String(item.fmt)))", basename(item.path); in_window=item.in_window)
    elseif item.kind === :png_fallback
      tmp_svg = joinpath(tempdir(), "archlang_export_$(getpid())_$(time_ns()).svg")
      try
        write(tmp_svg, item.svg)
        export_png_fallback(tmp_svg, item.path)
        v.last_export = (ok=true, format=item.fmt, path=item.path, error="")
        notify_news!(:archlang_export, "Exported PNG", basename(item.path); in_window=item.in_window)
      catch err
        msg = sprint(showerror, err)
        v.last_export = (ok=false, format=item.fmt, path=item.path, error=msg)
        notify_toast!(:archlang_export, "Export failed", msg; kind=:error, in_window=item.in_window)
      finally
        rm(tmp_svg; force=true)
      end
    else
      v.last_export = (ok=false, format=item.fmt, path=item.path, error=item.err)
      notify_toast!(:archlang_export, "Export failed", item.err; kind=:error, in_window=item.in_window)
    end
  end

  # 4. Fire debounced compile when due
  now = time()
  if v.pending_compile_at > 0.0 && now >= v.pending_compile_at
    v.pending_compile_at = 0.0
    dispatch_compile!(v)
  end

  # 6. Lazy 3D GLB compilation only when 3D view is actually visible
  if needs_3d(v) && !isempty(strip(v.source)) && !v.glb_loading
    h = glb_key(v)
    if v.glb_hash != h && v.glb_requested_hash != h
      if v.result === nothing || v.result.ok
        dispatch_glb!(v, h)
      end
    end
  end

  # 7. Request timely UI redraw while async work or debounce is active
  if v.compiling || v.glb_loading || v.installing_deps || v.exporting > 0 || v.pending_compile_at > 0.0
    target = e !== nothing ? e : v
    window_of(target) !== nothing && redraw_in!(target, 0.05)
  end
  v
end

# --- The panels' places -----------------------------------------------------------------
#
# The plan, in 2D or 3D, fills the view. Panels lie over it, as SolidCraft's lie over a design: the toolbar at the top,
# the list of the plan's parts at the left, the properties of what's selected at the right, and the buttons that
# choose how it's seen at the bottom. A plan in its own file goes up to the top of the window, with the file's path in
# its toolbar, as Ladder's SolidCraft, PDF and video editors do: see `crumb_editor`.

"True when the plan is a block of a page that doesn't fill the window: its toolbar then has only its top row"
compact(v::ArchView) = v.block_mode && !v.full

"""
Is the list of the plan's parts open? It's open until it's closed, except in a
block that doesn't fill the window, where it's closed until it's opened.
"""
browsing(v::ArchView) = something(v.browsing, !compact(v))

"Open the list of the plan's parts, with its folder of checks open"
show_checks!(v::ArchView) = (v.browsing = true; delete!(v.closed, "Checks"); v)

"Ask Ladder `f(L)`, or give `default` outside Ladder or when Ladder hasn't got what's asked for"
ask_ladder(f, default) = (L = LADDER[]; L === nothing ? default : try f(L) catch; default end)

"""
The editor of the window, when the plan is a file of its own that runs up to
the window's top, with the file's path in its toolbar, or nothing. Ladder's
top bar then has only its left end, with its buttons, over the toolbar's left
end while the sidebar is closed.
"""
crumb_editor(v::ArchView) = begin
  v.block_mode && return nothing
  e = host_editor(v)
  e === nothing && return nothing
  ask_ladder(L -> L.crumb_in_page(e) ? e : nothing, nothing)
end

"How far down from the view's top the middle of the window's own buttons is, when they're beside the toolbar's top row"
button_line(v::ArchView) = (e = crumb_editor(v); e === nothing ? nothing : ask_ladder(L -> L.under_bar(e) == 0px ? L.TOPBAR_H / 2 : nothing, nothing))

"How round the corners that the view fills are, `(top left, top right, bottom right, bottom left)`, when its panels go into them"
edge_rounds(v::ArchView) = begin
  e = crumb_editor(v)
  e === nothing && return nothing
  ask_ladder(nothing) do L
    L.agent_shows(e) && return ((l, r) = L.page_card_round(e); (l, r, r, l))
    e.full_screen ? nothing : ntuple(_ -> L.WINDOW_ROUND, 4)
  end
end

"How far from the view's left edge the window's own buttons reach over the toolbar's top row"
corner_room(v::ArchView) = (e = crumb_editor(v); e === nothing ? 0px : ask_ladder(L -> L.bar_corner(e), 0px))

"The snake or the ladder of Ladder's top bar, which goes to the file's other levels, for the end of the toolbar's top row"
levels_button(v::ArchView) = (e = crumb_editor(v); e === nothing ? nothing : ask_ladder(L -> L.page_levels(e, RIBBON_ROW), nothing))

"How far apart the panels are, and how far from the view's edges: 8px, or 5px beside the window's buttons or in its round corners"
panel_gap(v::ArchView) = button_line(v) === nothing && edge_rounds(v) === nothing ? 8px : 5px
"How round a panel's corner is that's in the corner `i` of the view, 1 the top left and on round to 4: its middle is the view's corner's"
corner_round(v::ArchView, i) = (r = edge_rounds(v); r === nothing ? 9px : max(r[i] - panel_gap(v), 0px))
"How round the other corners of the panels are"
panel_round(v::ArchView) = edge_rounds(v) === nothing ? 9px : maximum(i -> corner_round(v, i), 1:4)
"How far the toolbar's buttons are from its border"
tab_room(v::ArchView) = panel_gap(v) == 5px ? 3px : 8px
"How far the toolbar's first button is from the view's left edge"
ribbon_inset(v::ArchView) = panel_gap(v) + 1px + tab_room(v)

pxf(x) = Float64(convert(px, x).value)

"Where the panel `key` was last drawn, or nothing"
card_rect(v::ArchView, key) = (c = get(v.parts, (:card, key), nothing); c === nothing ? nothing : rect(c))

"""
How much of the view the panels cover, as they were last drawn, from its top,
right, bottom and left: the plan fits in what's left. The properties at the
right don't count, so the plan doesn't move when something is selected.
"""
panel_insets(v::ArchView) = begin
  box = rect(v)
  box === nothing && return (0.0, 0.0, 0.0, 0.0)
  gap = pxf(panel_gap(v))
  r = card_rect(v, :ribbon)
  top = r === nothing ? 0.0 : pxf(r.top + r.height - box.top) + gap
  r = card_rect(v, :views)
  bottom = r === nothing ? 0.0 : pxf(box.top + box.height - r.top) + gap
  r = browsing(v) ? card_rect(v, :browser) : nothing
  left = r === nothing ? 0.0 : pxf(r.left + r.width - box.left) + gap
  (max(top, 0.0), 0.0, max(bottom, 0.0), max(left, 0.0))
end

# --- Undo, finish and the 3D views -------------------------------------------------------

"The text `s` with a line feed alone at the end of each line"
plain(s::AbstractString) = replace(s, "\r\n" => "\n")

"""
The steps that Undo and Redo take in the plan of a file, as `(text, undo,
redo)`, for the file's text: see Ladder's `file_view_history`.
"""
history(v::ArchView) = (plain(v.kept), map(plain, v.undo), map(plain, v.redo))

"""
Take the steps that ⌘Z takes in the file's text, which is `text` now, so that
Undo in the plan takes back a change to the text.
"""
history!(v::ArchView, text, undo, redo) = begin
  v.kept = String(text)
  v.undo, v.redo = String[String(s) for s in undo], String[String(s) for s in redo]
  length(v.undo) > UNDO_MOST && deleteat!(v.undo, 1:length(v.undo)-UNDO_MOST)
  v
end

"""
Read the file of the plan again when its page comes back from the file's
text or its bytes. The steps that Undo takes stay. A change that the plan
doesn't know, like one to the file's bytes, is one more step.
"""
reread_file!(v::ArchView) = begin
  was, undo, redo = v.kept, copy(v.undo), copy(v.redo)
  reload_file!(v)
  v.undo, v.redo = undo, redo
  plain(was) == plain(v.kept) || (push!(v.undo, was); empty!(v.redo))
  v
end

can_undo(v::ArchView) = v.block_mode ? (e = host_editor(v); e !== nothing && hasproperty(e, :buf) && !isempty(e.buf.undo)) : !isempty(v.undo)
can_redo(v::ArchView) = v.block_mode ? (e = host_editor(v); e !== nothing && hasproperty(e, :buf) && !isempty(e.buf.redo)) : !isempty(v.redo)

"""
Take back the last change to the plan, or with `:redo` make it again. A plan in
a page is part of the page's text, so the page's own Undo does it.
"""
step!(v::ArchView, w, which::Symbol) = begin
  if v.block_mode
    e = host_editor(v)
    (e === nothing || w === nothing) && return v
    ask_ladder(L -> L.run!(e, w, which), nothing)
    return v
  end
  from, to = which === :undo ? (v.undo, v.redo) : (v.redo, v.undo)
  isempty(from) && return v
  push!(to, v.kept)
  s = pop!(from)
  v.kept = s
  v.source = s
  v.canvas.source = s
  v.dirty = s != v.saved_source
  v.preview_dirty = false
  v.pending_compile_at = 0.0
  dispatch_compile!(v)
  v
end

"Let ArchLang finish the plan: it adds what the plan leaves out, and says how many changes it made"
finish_plan!(v::ArchView) = begin
  src = v.source
  isempty(strip(src)) && return v
  where_ = host_editor(v)
  res = try
    finish_sync(src)
  catch err
    notify_toast!(:archlang_finish, "Couldn't finish the floor plan", sprint(showerror, err); kind=:error, in_window=where_)
    return v
  end
  new = v.block_mode ? String(rstrip(res.source, '\n')) : String(res.source)
  if res.changed && new != src
    apply_canvas_source!(v, new; commit=true)
    n = res.changes_count
    notify_news!(:archlang_finish, "Finished floor plan", "Applied $(n) $(n == 1 ? "fix" : "fixes")."; in_window=where_)
  else
    notify_news!(:archlang_finish, "Finished floor plan", "No automatic changes needed."; in_window=where_)
  end
  v
end

"The turn and tilt of the 3D model when it's first shown, and from each named side"
const HOME_3D = (35.0, 22.0)
const SIDES_3D = (("Top", 0.0, 90.0), ("Front", 0.0, 0.0), ("Right", 90.0, 0.0))

"Show all of the 3D model in the room that the panels leave"
fit_3d!(v::ArchView) = begin
  s = v.viewer3d
  # As big as the view, and the panels' places, when it was last drawn
  w, h = get(v.parts, :size, (0.0, 0.0))
  (s === nothing || w <= 0.0 || h <= 0.0) && return v
  fit_model!(s, w, h; insets=v.canvas.insets)
  v
end

"See the 3D model from the side with `turn` and `tilt`, whole"
look_3d!(v::ArchView, turn, tilt) = begin
  s = v.viewer3d
  s === nothing && return v
  s.turn, s.tilt = Float64(turn), Float64(tilt)
  fit_3d!(v)
end

"Make the 2D plan bigger or smaller by `f`, round the middle of the view"
zoom_plan!(v::ArchView, f) = begin
  c = v.canvas
  bx, by, bw, bh = c.last_box
  zoom_at!(c, f, bx + bw / 2, by + bh / 2)
end

# --- Actions -----------------------------------------------------------------------------

act!(v::ArchView, action, w=nothing) = begin
  if action === :fit
    needs_3d(v) && v.viewer3d !== nothing ? look_3d!(v, v.viewer3d.turn, v.viewer3d.tilt) : fit_view!(v.canvas)
  elseif action === :home
    look_3d!(v, HOME_3D...)
  elseif action === :zoom_in
    zoom_plan!(v, 1.25)
  elseif action === :zoom_out
    zoom_plan!(v, 0.8)
  elseif action === :toggle_browser
    v.browsing = !browsing(v)
  elseif action === :show_checks
    show_checks!(v)
  elseif action === :undo || action === :redo
    step!(v, w, action)
  elseif action === :save
    save_arch!(v)
  elseif action === :finish
    finish_plan!(v)
  elseif action === :toggle_properties
    v.drawer = (v.drawer === :properties ? :none : :properties)
  elseif action === :close_properties
    select_object!(v, nothing, "")
  elseif action === :parameters
    v.drawer = v.drawer === :parameters ? :none : :parameters
    v.drawer === :parameters || left_row!(v)
  elseif action === :toggle_full
    toggle_fullscreen!(v, !v.full)
    v.canvas.full = v.full
  elseif action === :install_deps
    start_install_deps!(v)
  elseif action === :toggle_roof
    v.show_roof = !v.show_roof
    v.glb_requested_hash = ""
    v.glb_error = ""
    if needs_3d(v) && !isempty(strip(v.source))
      dispatch_glb!(v, glb_key(v))
    end
  elseif action === :retry_3d
    v.glb_requested_hash = ""
    v.glb_error = ""
    isempty(strip(v.source)) || dispatch_glb!(v, glb_key(v))
  elseif action isa Tuple && action[1] === :fold
    name = String(action[2])
    name in v.closed ? delete!(v.closed, name) : push!(v.closed, name)
  elseif action isa Tuple && action[1] === :look
    look_3d!(v, action[2], action[3])
  elseif action isa Tuple && action[1] === :select
    select_object!(v, action[2], action[3])
  elseif action isa Tuple && action[1] === :mode
    set_mode!(v, action[2])
  elseif action isa Tuple && action[1] === :jump_line
    jump_to_line!(v, Int(action[2]))
  elseif action isa Tuple && length(action) >= 2 && action[1] === :prop
    apply_inspector_edit!(v, action[2]::Symbol, length(action) >= 3 ? action[3] : nothing)
  elseif action isa Tuple && action[1] === :export
    fmt = action[2]
    base = isempty(v.path) ? "plan" : first(splitext(basename(v.path)))
    dir = isempty(v.path) ? "" : dirname(v.path)
    out = choose_save_path(w, "$(base).$(fmt)"; dir=dir)
    if out !== nothing
      export_plan!(v, fmt, out; in_window=host_editor(v))
    end
  end
  handled
end

"The menu of the kinds of file that the plan exports to, under the toolbar's Export button"
export_menu!(v::ArchView, w) = begin
  w === nothing && return v
  icon_of(fmt) = (i = findfirst(b -> b[1] == fmt, EXPORT_BUTTONS); i === nothing ? "" : EXPORT_BUTTONS[i][2])
  menu!(w, [icon_of(fmt) => about for (fmt, about) in EXPORT_FORMATS], i -> act!(v, (:export, EXPORT_FORMATS[i][1]), w);
        anchor=get(v.parts, (:press, (:tool, :export_menu)), w.mouse), wide=190px)
  v
end

# --- Key shortcuts on ArchView -----------------------------------------------------------

cmd_only(w) = w !== nothing && (Keys.cmd in w.keys) && !(Keys.opt in w.keys) && !(Keys.ctrl in w.keys)

# Save on ⌘S when ArchView (canvas / 3D / toolbar) has focus.
onkey(v::ArchView, ev::KeyPress{Keys.s}) = begin
  w = ev.window
  (cmd_only(w) && !(Keys.shft in w.keys)) || return nothing
  save_arch!(v)
  handled
end

# ⌘Z and ⇧⌘Z in a plan of its own file. A plan in a page leaves them to the page.
onkey(v::ArchView, ev::KeyPress{Keys.z}) = begin
  w = ev.window
  (!v.block_mode && cmd_only(w)) || return nothing
  step!(v, w, Keys.shft in w.keys ? :redo : :undo)
  handled
end

# Close the properties, or the parameters, on Escape.
onkey(v::ArchView, ::KeyPress{Keys.escape}) = begin
  v.drawer === :parameters && (act!(v, :parameters); return handled)
  v.drawer === :properties || return nothing
  select_object!(v, nothing, "")
  handled
end

# --- Parts of the panels -----------------------------------------------------------------

"Something to click, kept under `key`. `look(hovered)` gives how it shows now."
press!(look, v::ArchView, key; act=nothing, twice=nothing, tip="", off=false) = begin
  p = part!(Press, v, (:press, key))
  p.look, p.act, p.twice, p.tip, p.off = look, act, twice, tip, off
  p
end

"A panel over the plan, kept under `key`"
card!(look, v::ArchView, key) = (c = part!(Card, v, (:card, key)); c.look = look; c)

"A button that does `action`"
doing(v::ArchView, action) = e -> act!(v, action, e.window)

icon_button(v::ArchView, key, icon, tip; act, on=false, off=false, size=16px, color=nothing) =
  press!(v, key; act=act, tip=tip, off=off) do hovered
    icon_look(icon; hovered=hovered, on=on, off=off, size=size, color=color)
  end

"A button of the toolbar with an icon and its name. In a block with little room it has only its icon."
tool_button(v::ArchView, key, icon, name, tip; act, on=false, off=false, color=nothing, note="", menu=false) =
  press!(v, (:tool, key); act=act, tip=tip, off=off) do hovered
    compact(v) ? icon_look(icon; hovered=hovered, on=on, off=off, color=color) :
      tool_look(icon, name; hovered=hovered, on=on, off=off, color=color, note=note, menu=menu)
  end

amber() = dark_theme() ? colorant"rgb(245,158,11)" : colorant"rgb(180,83,9)"

"How the plan's checks look: an icon, its colour, and what its tip says"
checks_look(v::ArchView) = begin
  pal = palette()
  lc = lint_counts(v)
  lc.errors > 0 ? ("x-circle", pal.removed, "$(lc.errors) $(lc.errors == 1 ? "error" : "errors")") :
  lc.warnings > 0 ? ("exclamation-triangle", amber(), "$(lc.warnings) $(lc.warnings == 1 ? "warning" : "warnings")") :
  ("check2-circle", pal.added, "No problems")
end

# --- The toolbar -------------------------------------------------------------------------

"""
What the toolbar shows in the middle of its top row: the file's path, where
the plan runs up to the window's top, or else nothing. Ladder's top bar or the
page already names the plan.
"""
file_part(v::ArchView, room, ground) = begin
  e = crumb_editor(v)
  crumb = e === nothing ? nothing : ask_ladder(L -> L.page_crumb(e, room, ground), nothing)
  something(crumb, Box())
end

"The middle of the toolbar's top row, which moves the window where the plan runs up to the window's top"
grip!(v::ArchView) = begin
  g = part!(Grip, v, :grip)
  r = rect(g)
  g.drags = crumb_editor(v) !== nothing
  g.inside = file_part(v, r === nothing ? 10_000px : max(r.width - 12px, 0px), panel_colour())
  g
end

"A tab of the bar under the plan, which shows the plan in 2D or in 3D"
tab(v::ArchView, name, mode) =
  press!(v, (:tab, mode); act=doing(v, (:mode, mode))) do hovered
    tab_look(name; hovered=hovered, on=v.mode === mode)
  end

"""
The plan's tools: its checks, its parameters, Finish, and Export, which opens
a menu of the kinds of file. The list of its parts opens and closes from its
own title.
"""
tools(v::ArchView) = begin
  icon, colour, said = checks_look(v)
  lc = lint_counts(v)
  Any[
    tool_button(v, :checks, icon, "Checks", "$(said): show them in the list of the plan's parts";
                act=doing(v, :show_checks), color=colour, note=lc.total > 0 ? string(lc.total) : ""),
    tool_button(v, :parameters, "sliders", "Parameters", "The plan's parameters, which the page can give values";
                act=doing(v, :parameters), on=v.drawer === :parameters),
    tool_button(v, :finish, "magic", "Finish", "Let ArchLang add what the plan leaves out";
                act=doing(v, :finish), off=isempty(strip(v.source))),
    tool_button(v, :export_menu, "box-arrow-up", "Export", "Export the plan as a file";
                act=e -> export_menu!(v, e.window), menu=true)]
end

"The buttons at the right end of the toolbar"
top_buttons(v::ArchView) = begin
  out = Any[]
  push!(out, icon_button(v, :undo, "arrow-counterclockwise", "Undo (⌘Z)"; act=doing(v, :undo), off=!can_undo(v)))
  push!(out, icon_button(v, :redo, "arrow-clockwise", "Redo (⇧⌘Z)"; act=doing(v, :redo), off=!can_redo(v)))
  v.block_mode || push!(out, icon_button(v, :save, "save", "Save (⌘S)"; act=doing(v, :save), off=!edited(v)))
  if v.block_mode
    push!(out, divider(), icon_button(v, :full, v.full ? "fullscreen-exit" : "arrows-fullscreen",
                                      v.full ? "Back to the page" : "Fill the window"; act=doing(v, :toggle_full)))
  else
    # It's last, as in Ladder's top bar, so its slider opens out to the left and the ladder stays under the mouse
    l = levels_button(v)
    l === nothing || push!(out, divider(), l)
  end
  out
end

"""
Does the toolbar go along all of the window's top? It does when the plan runs
up to the window's top, as then it holds the file's path and lies beside the
window's own buttons. Otherwise it's only as wide as its buttons, at the top right.
"""
wide_bar(v::ArchView) = crumb_editor(v) !== nothing

"""
The toolbar over the plan, in one row: the plan's tools, then its buttons. At
the top right it's as tall as the bar at the bottom.
"""
ribbon(v::ArchView) = begin
  wide_bar(v) || return card!(v, :ribbon) do
    Row(height(38px), panel_look(panel_round(v))..., padding(5px, 0px), child_gap=2px, Alignment.Center,
      tools(v)..., divider(), top_buttons(v)...)
  end
  # The window's own buttons can lie over the left end of the top row, and then the tabs start after them
  corner = max(corner_room(v) - ribbon_inset(v) - 2px, 0px)
  # Beside the window's buttons, the room over the top row puts the row's middle in line with their middle
  line = button_line(v)
  side = tab_room(v)
  over = line === nothing ? (side == 3px ? 2px : 6px) : max(line - panel_gap(v) - 1px - RIBBON_ROW / 2, 0px)
  top = Row(width(grow=GROW), padding(0px, side, 0px, side), child_gap=2px, Alignment.Center,
    (corner > 0px ? (Box(width(corner), height(RIBBON_ROW)),) : ())...,
    tools(v)...,
    grip!(v),
    top_buttons(v)...)
  card!(v, :ribbon) do
    # Its top corners are in the top corners of the view
    Column(width(grow=GROW), panel_look((corner_round(v, 1), corner_round(v, 2), panel_round(v), panel_round(v)))...,
           padding(over, 0px), Alignment.Start, top)
  end
end

# --- What went wrong, under the toolbar ---------------------------------------------------

"A bar under the toolbar that says what's wrong, in red, or in amber when it's only a warning, with buttons"
said_bar(v::ArchView, key, words; warn=false, buttons=()) = begin
  pal = palette()
  d = dark_theme()
  bg = warn ? (d ? RGBA(0.32, 0.24, 0.08, 0.95) : colorant"rgb(254,249,231)") : (d ? colorant"rgb(92,44,44)" : colorant"rgb(253,232,230)")
  edge = warn ? (d ? colorant"rgb(120,90,30)" : colorant"rgb(240,214,150)") : (d ? colorant"rgb(140,66,66)" : colorant"rgb(240,170,160)")
  bar = card!(v, key) do
    Row(width(grow=GROW), padding(12px, 8px), child_gap=10px, radius(8px), background(bg), border(1px, :solid, edge), Alignment.Center,
      Box(width(grow=GROW), Alignment.Start, Text(String(words), size=12px, family=sans_font(), color=pal.ink, wrap=WrapMode.words)),
      buttons...)
  end
  Row(width(grow=GROW), justify=Alignment.Center, Box(width(max=720px), bar))
end

"The bars that say what's wrong: no compiler, an error in the plan, or a 3D model that couldn't be remade"
notices(v::ArchView) = begin
  out = Any[]
  rt_ok, deps_ok = env_status(v)
  if !rt_ok
    push!(out, said_bar(v, :no_runtime, "Node.js or Bun is needed to compile ArchLang floor plans."; warn=true))
  elseif !deps_ok || v.installing_deps
    words = v.installing_deps ? "Installing the ArchLang compiler…" :
            isempty(v.deps_error) ? "The ArchLang compiler isn't installed." : "The install failed: $(first(v.deps_error, 120))"
    install = press!(v, :install_deps; act=doing(v, :install_deps), off=v.installing_deps) do hovered
      word_look("Install ArchLang Compiler"; hovered=hovered, strong=true, off=v.installing_deps)
    end
    push!(out, said_bar(v, :no_compiler, words; warn=true, buttons=(install,)))
  end
  res = v.result
  if res !== nothing && !res.ok && !isempty(v.error_msg)
    i = findfirst(d -> d.severity === :error, res.diagnostics)
    line = i === nothing ? 0 : res.diagnostics[i].line
    words = line > 0 ? "Line $(line): $(v.error_msg)" : v.error_msg
    go = line > 0 ? (press!(v, :error_line; act=doing(v, (:jump_line, line)), tip="Show line $(line) in the code") do hovered
      word_look("Show"; hovered=hovered)
    end,) : ()
    push!(out, said_bar(v, :plan_error, words; buttons=go))
  end
  if needs_3d(v) && !isempty(v.glb_error) && v.glb_bytes !== nothing
    retry = press!(v, :retry_3d_bar; act=doing(v, :retry_3d)) do hovered
      word_look("Try Again"; hovered=hovered)
    end
    push!(out, said_bar(v, :glb_error, "The 3D model couldn't be updated: $(first(v.glb_error, 120))"; warn=true, buttons=(retry,)))
  end
  out
end

"What the 3D view is waiting for, in a chip under the toolbar, as SolidCraft's section chip"
state_chip(v::ArchView) = begin
  needs_3d(v) && v.glb_bytes === nothing || return ()
  pal = palette()
  words, retry = if v.glb_loading
    ("Making the 3D model…", false)
  elseif !isempty(v.glb_error)
    ("No 3D model: $(first(v.glb_error, 80))", true)
  elseif v.result !== nothing && !v.result.ok
    ("Fix the plan's errors to see it in 3D.", false)
  else
    ("No 3D model yet.", false)
  end
  again = retry ? (press!(v, :retry_3d; act=doing(v, :retry_3d)) do hovered
    word_look("Try Again"; hovered=hovered)
  end,) : ()
  (card!(v, :state_chip) do
    Row(height(36px), padding(0px, retry ? 4px : 14px, 0px, 14px), child_gap=8px, Alignment.Center, panel_look(18px)...,
      Box(ui_label(words, 12px; color=pal.dim)), again...)
  end,)
end

# --- The list of the plan's parts --------------------------------------------------------

"A folder of the list, with how many things it has. A click opens or closes it."
folder(v::ArchView, name, count, icon; color=nothing) =
  press!(v, (:folder, name); act=doing(v, (:fold, name))) do hovered
    pal = palette()
    open = !(name in v.closed)
    Row(width(grow=GROW), height(ROW_H), padding(0px, 8px, 0px, 8px), radius(5px), child_gap=7px, Alignment.Center,
        background(hovered ? pal.hover : CLEAR),
      Icon(open ? "chevron-down" : "chevron-right", size=10px, color=pal.dim),
      Icon(icon, size=14px, color=something(color, pal.dim)),
      Box(ui_label("$(name) ($(count))", 12.5px; color=pal.ink)),
      Box(width(grow=GROW)))
  end

"The eye at the end of a line of the list, which shows and hides what the line names: a click does `action`"
eye(v::ArchView, key, shown, action) =
  press!(v, (:eye, key); act=doing(v, action), tip=shown ? "Hide" : "Show") do hovered
    pal = palette()
    Box(width(22px), height(22px), radius(5px), Alignment.Center, justify=Alignment.Center,
        background(hovered ? pal.active : CLEAR),
      Icon(shown ? "eye" : "eye-slash", size=14px, color=shown ? pal.ink : faded(pal.dim, 0.7)))
  end

"""
A line of the list. A click does `act`, two do `twice`. With `eye`, it has an
eye at its end. A line in a folder (`depth` 1) is a step further in than the
folder's line, and a line of its own (`depth` 0) has its icon under the folders' icons.
"""
part_row(v::ArchView, key, icon, name; note="", on=false, act=nothing, twice=nothing, tip="", color=nothing, dim=false, eye=nothing, depth=1) =
  press!(v, (:row, key); act=act, twice=twice, tip=tip) do hovered
    pal = palette()
    Row(width(grow=GROW), height(ROW_H), padding(0px, eye === nothing ? 8px : 4px, 0px, 25px + 17px * depth), radius(5px), child_gap=7px, Alignment.Center,
        background(on ? pal.active : hovered ? pal.hover : CLEAR),
      Icon(icon, size=14px, color=something(color, dim ? faded(pal.dim, 0.7) : pal.dim)),
      Box(width(grow=GROW), clip_x=true, Alignment.Start, ui_label(name, 12.5px; color=dim ? pal.dim : pal.ink)),
      (isempty(note) ? () : (Box(ui_label(note, 11.5px; color=pal.dim)),))...,
      (eye === nothing ? () : (eye,))...)
  end

"The lines of the list: a folder for each kind of part, and one for the plan's checks"
browser_rows(v::ArchView) = begin
  pal = palette()
  rows = Any[]
  res = active_result(v)
  on(kind, id) = v.canvas.selected_kind === kind && v.canvas.selected_id == id
  pick(kind, id) = doing(v, (:select, kind, id))
  jump(line) = line > 0 ? doing(v, (:jump_line, line)) : nothing
  add(name, icon, items, line_of) = begin
    isempty(items) && return
    push!(rows, folder(v, name, length(items), icon))
    name in v.closed && return
    for it in items
      push!(rows, line_of(it))
    end
  end
  if res !== nothing
    add("Rooms", "bounding-box", res.rooms, r -> part_row(v, (:room, r.id), "square", isempty(r.label) ? r.id : r.label;
      note="$(round(r.area_m2; digits=1)) m²", on=on(:room, r.id), act=pick(:room, r.id), twice=jump(r.line)))
    kind_of(o) = (k = lowercase(o.kind); k == "door" ? :door : k == "window" ? :window : :opening)
    for (name, icon, kind) in (("Doors", "door-open", :door), ("Windows", "window", :window), ("Openings", "border-outer", :opening))
      add(name, icon, filter(o -> kind_of(o) === kind, res.openings), o -> part_row(v, (kind, o.id), icon, humanize_name(o.id);
        note=format_dim_human(o.width), on=on(kind, o.id), act=pick(kind, o.id), twice=jump(o.line)))
    end
    add("Furniture", "lamp", res.furniture, f -> part_row(v, (:furniture, f.id), "lamp", humanize_name(isempty(f.category) ? f.id : f.category);
      note=f.room, on=on(:furniture, f.id), act=pick(:furniture, f.id), twice=jump(f.line)))
    add("Walls", "bricks", res.walls, w -> part_row(v, (:wall, w.id), "bricks", humanize_name(isempty(w.id) ? w.category : w.id);
      note=w.thickness > 0 ? "$(round(Int, w.thickness)) mm" : "", on=on(:wall, w.id), act=pick(:wall, w.id), twice=jump(w.line)))
    # The roof shows only in 3D, and only while its eye is open
    push!(rows, part_row(v, :roof, "house", "Roof"; dim=!v.show_roof, depth=0,
                         tip=needs_3d(v) ? "" : "The roof shows in 3D",
                         eye=eye(v, :roof, v.show_roof, :toggle_roof)))
  end
  diags = v.result === nothing ? LintIssue[] : v.result.diagnostics
  icon, colour, _ = checks_look(v)
  push!(rows, folder(v, "Checks", length(diags), icon; color=colour))
  if !("Checks" in v.closed)
    if isempty(diags)
      push!(rows, part_row(v, (:check, 0), "check2", "No problems"; dim=true))
    else
      for (i, d) in enumerate(diags)
        col = d.severity === :error ? pal.removed : d.severity === :warning ? amber() : pal.accent
        ic = d.severity === :error ? "x-circle" : d.severity === :warning ? "exclamation-triangle" : "info-circle"
        # A click shows its toast again, which says all of it. Two go to its line.
        tip = d.line > 0 ? "Double-click to go to line $(d.line)" : ""
        push!(rows, part_row(v, (:check, i), ic, d.message; note=d.line > 0 ? "L$(d.line)" : "", tip=tip, color=col,
                             act=_ -> (show_check!(v, d); nothing), twice=jump(d.line)))
      end
    end
  end
  rows
end

"""
The list of the plan's parts, at the left, as SolidCraft's browser. Its title
opens and closes it, so a closed list is just its title.
"""
browser(v::ArchView) = begin
  open = browsing(v)
  pal = palette()
  res = active_result(v)
  area = res === nothing || !res.ok ? "" : "$(round(res.total_area_m2; digits=1)) m²"
  title = press!(v, :browser_title; act=doing(v, :toggle_browser), tip=open ? "Hide the list" : "Show the list") do hovered
    Row(width(grow=GROW), height(36px), padding(12px, 0px), child_gap=7px, Alignment.Center,
        (open ? (border(1px, :solid, faded(pal.line, 0.7))[:bottom],) : ())...,
      Icon(open ? "chevron-down" : "chevron-right", size=10px, color=hovered ? pal.ink : pal.dim),
      Box(ui_label("Plan", 13px; color=pal.ink, weight="Semibold")),
      Box(width(grow=GROW)),
      (isempty(area) ? () : (Box(ui_label(area, 11.5px; color=pal.dim)),))...)
  end
  open || return (card!(v, :browser) do
    Column(width(BROWSER_W), panel_look(panel_round(v))..., Alignment.Start, title)
  end,)
  # A long list scrolls in the room over the buttons at the bottom, and under the toolbar when that's along the top
  box = rect(v)
  top, _, bottom, _ = panel_insets(v)
  wide_bar(v) || (top = 0.0)
  room = box === nothing ? 400.0 : max(120.0, pxf(box.height) - top - bottom - 36.0 - 2 * pxf(panel_gap(v)))
  rows = browser_rows(v)
  (card!(v, :browser) do
    Column(width(BROWSER_W), panel_look(panel_round(v))..., clip=true, Alignment.Start, title,
      Scroll(width(grow=GROW), height(max=px(room)), key=:browser_rows,
        Column(width(grow=GROW), padding(4px), Alignment.Start, rows...)))
  end,)
end

# --- The properties at the right, and the buttons at the bottom --------------------------

"The properties of what's selected, or the plan's parameters, in a panel at the right, as SolidCraft's forms"
side(v::ArchView) = begin
  v.drawer === :parameters && return (card!(() -> params_card(v), v, :params),)
  v.drawer === :properties || return ()
  errored = v.result !== nothing && !v.result.ok
  box = rect(v)
  top, _, bottom, _ = panel_insets(v)
  room = box === nothing ? 600.0 : max(160.0, pxf(box.height) - top - bottom - 2 * pxf(panel_gap(v)))
  (card!(v, :side) do
    build_properties_drawer(v, v.source, active_result(v), v.canvas.selected_kind, v.canvas.selected_id,
                            action -> act!(v, action), (make, key) -> part!(make, v, key);
                            errored=errored, corners=panel_round(v), tall=px(room))
  end,)
end

"A button of the bar at the bottom that sees the 3D model from one side"
side_view(v::ArchView, name, turn, tilt) =
  press!(v, (:view, name); act=doing(v, (:look, turn, tilt)), tip="Look from the $(lowercase(name))") do hovered
    pal = palette()
    Box(height(28px), padding(8px, 0px), radius(6px), Alignment.Center, background(hovered ? pal.hover : CLEAR),
      ui_label(name, 11.5px; color=pal.dim))
  end

"The bar under the plan, which chooses how it's seen: in 2D or 3D, and how near and from where"
views(v::ArchView) = card!(v, :views) do
  pal = palette()
  how = needs_3d(v) ? (
    icon_button(v, :home, "house", "The first view"; act=doing(v, :home)),
    Box(width(1px), height(20px), background(pal.line)),
    (side_view(v, name, turn, tilt) for (name, turn, tilt) in SIDES_3D)...,
  ) : (
    icon_button(v, :zoom_out, "zoom-out", "Smaller"; act=doing(v, :zoom_out)),
    icon_button(v, :zoom_in, "zoom-in", "Bigger"; act=doing(v, :zoom_in)),
  )
  Row(height(38px), panel_look(panel_round(v))..., padding(5px, 0px), child_gap=2px, Alignment.Center,
    tab(v, "2D", :plan2d), tab(v, "3D", :plan3d),
    Box(width(1px), height(20px), background(pal.line)),
    icon_button(v, :fit, "fullscreen", needs_3d(v) ? "Show all of the plan" : "Fill the view with the paper"; act=doing(v, :fit)), how...)
end

# --- The parameters of the plan ----------------------------------------------------------
#
# The Parameters panel is a sheet, as SolidCraft's is, with a row for each
# `let` of the plan: see params.jl. A row goes to the plan when the caret
# leaves it, or when the sheet gives up the keyboard. The sheet shows the
# plan's parameters again when they change, but not while a row holds typing
# that hasn't gone to the plan. The panel shows only the plan's own values. A
# value that the page gives a parameter is in the page itself, and a toast
# tells of one that the plan doesn't use: see `tell_page!`.

"The rows of the Parameters panel for the plan of `v`: each parameter's name and code"
rows_of(v::ArchView) = begin
  had = get(v.parts, :param_rows, nothing)
  had !== nothing && had[1] == v.source && return had[2]
  rows = param_rows(v.source)
  v.parts[:param_rows] = (v.source, rows)
  rows
end

"The sheet of the Parameters panel, or nothing when ArchLang runs without Ladder"
param_sheet!(v::ArchView) = begin
  s = get(v.parts, :param_sheet, nothing)
  s === nothing || return s
  rows = rows_of(v)
  s = sheet_input(rows)
  s === nothing && return nothing
  setfield!(s, :parent, v)
  v.parts[:param_sheet] = s
  v.parts[:sheet_base] = rows
  v.parts[:sheet_sent] = input_rows(s)
  s
end

"""
Show the plan's parameters in the sheet `s` when they've changed since it
last showed them. A row that isn't done yet stays where it is: one with no
name or no code, and the empty row that the caret is in.
"""
follow_sheet!(v::ArchView, s) = begin
  rows = rows_of(v)
  rows == get(v.parts, :sheet_base, nothing) && return s
  had = input_rows(s)
  had == get(v.parts, :sheet_sent, had) || return s
  shown = copy(rows)
  typing = input_row(s)
  for (i, (n, c)) in enumerate(had)
    (isempty(n) || isempty(c)) || continue
    (isempty(n) && isempty(c) && i != typing) && continue
    insert!(shown, min(i, length(shown) + 1), (n, c))
  end
  set_input_rows!(s, shown)
  v.parts[:sheet_base] = rows
  v.parts[:sheet_sent] = input_rows(s)
  s
end

"""
Give the plan what was typed in the sheet of its parameters, when the caret
has left the row it was in, or the sheet has given up the keyboard. A sheet
that doesn't show gives the keyboard back to the plan.
"""
left_row!(v::ArchView) = begin
  s = get(v.parts, :param_sheet, nothing)
  s === nothing && return nothing
  row = input_row(s)
  if row != 0 && v.drawer !== :parameters
    focus(v)
    row = 0
  end
  was = get(v.parts, :sheet_row, 0)
  v.parts[:sheet_row] = row
  row != was && was != 0 && send_sheet!(v, s)
  nothing
end

"Give the plan the rows of the sheet `s`, when they've changed since it last did: see `sheet_edit`. A toast says what the plan can't take."
send_sheet!(v::ArchView, s) = begin
  now = input_rows(s)
  now == get(v.parts, :sheet_sent, nothing) && return v
  v.parts[:sheet_sent] = now
  src, said = sheet_edit(v.source, something(get(v.parts, :sheet_base, nothing), rows_of(v)), now)
  foreach(words -> notify_toast!((:archlang_params, words), words; kind=:error, in_window=host_editor(v)), said)
  # The sheet shows the plan's parameters again, as the plan has them now
  v.parts[:sheet_base] = nothing
  src == v.source || apply_canvas_source!(v, src; commit=true)
  v
end

"""
How wide the Parameters panel is: as wide as the properties panel, or as wide
as the sheet `s` needs to show each row whole, but no more than half the view
"""
params_wide(v::ArchView, s) = begin
  s === nothing && return INSPECTOR_W
  box = rect(v)
  most = box === nothing ? 2pxf(INSPECTOR_W) : max(pxf(INSPECTOR_W), pxf(box.width) / 2)
  # The sheet, with the padding of the panel at its sides and its border
  px(clamp(input_wide(s) + 2 * 10 + 2, pxf(INSPECTOR_W), most))
end

"""
The plan's parameters, in a panel at the right, as SolidCraft's: a sheet
with a row for each `let` of the plan, as the plan has it. Without Ladder, it
lists them.
"""
params_card(v::ArchView) = begin
  pal = palette()
  s = param_sheet!(v)
  s === nothing || follow_sheet!(v, s)
  close = prop_btn!((make, key) -> part!(make, v, key), v, action -> act!(v, action), :close_params, :parameters;
                    words="×", compact=true, tip="Close")
  header = Row(width(grow=GROW), height(40px), padding(0px, 6px, 0px, 12px), child_gap=8px, Alignment.Center,
               border(1px, :solid, faded(pal.line, 0.7))[:bottom],
               Icon("sliders", size=16px, color=pal.ink),
               Box(width(grow=GROW), clip_x=true, Alignment.Start, ui_label("Parameters", 13.5px; color=pal.ink, weight="Semibold")),
               close)
  rows = rows_of(v)
  sheet = s !== nothing ? (s,) :
    Tuple(Row(width(grow=GROW), child_gap=8px, Alignment.Center, Box(ui_label(n, 12px; color=pal.ink)), Box(width(grow=GROW)),
              Box(ui_label(c, 12px; color=pal.dim))) for (n, c) in rows)
  about = isempty(rows) ? (Text("Each row is a `let` of the plan, like width = 4.5m. A sum or a sheet's row on the page with the same name gives it its value.",
                                size=12px, family=sans_font(), color=pal.dim, wrap=WrapMode.words),) : ()
  Column(width(params_wide(v, s)), panel_look(panel_round(v))..., clip=true, Alignment.Start,
    header,
    Column(width(grow=GROW), padding(12px, 10px), child_gap=8px, Alignment.Start, sheet..., about...))
end

# --- The view ----------------------------------------------------------------------------

"The 3D model, or an empty view while there's none: the chip under the toolbar says why"
scene_3d(v::ArchView) =
  v.glb_bytes === nothing ? Box(width(grow=GROW), height(grow=GROW), background(surface_back())) : ensure_stage3d!(v)

busy(v::ArchView) = v.compiling || v.glb_loading || v.installing_deps || v.exporting > 0 || v.pending_compile_at > 0.0

describe(v::ArchView) = begin
  wire_canvas!(v)
  light_pointed!(v)
  busy(v) && window_of(v) !== nothing && redraw_in!(v, 0.05)
  pal = palette()
  # The 3D model fits in the room that the panels leave, as they were in the last frame. The 2D paper fills the view.
  v.canvas.insets = panel_insets(v)
  box = rect(v)
  box === nothing || (v.parts[:size] = (pxf(box.width), pxf(box.height)))
  gap = panel_gap(v)
  # A block in a page has a round border. The 3D model's viewer draws its own there.
  framed = v.mode === :plan3d && v.glb_bytes !== nothing
  inside = (v.block_mode && !v.full) ? (height(v.tall), radius(BLOCK_ROUND), (framed ? () : (border(1px, :solid, pal.line),))...) : (height(grow=GROW),)
  bottom = Row(width(grow=GROW), justify=Alignment.Center, views(v))
  panels = if wide_bar(v)
    Column(width(grow=GROW), height(grow=GROW), padding(gap), child_gap=gap, Alignment.Start,
      ribbon(v),
      notices(v)...,
      Row(width(grow=GROW), height(grow=GROW), Alignment.Start, child_gap=gap,
        browser(v)...,
        Row(width(grow=GROW), justify=Alignment.Center, state_chip(v)...),
        side(v)...),
      bottom)
  else
    # The list at the top left, the toolbar at the top right with the properties under it, and what's wrong between
    Column(width(grow=GROW), height(grow=GROW), padding(gap), child_gap=gap, Alignment.Start,
      Row(width(grow=GROW), height(grow=GROW), Alignment.Start, child_gap=gap,
        browser(v)...,
        Column(width(grow=GROW), child_gap=gap, Alignment.Center, notices(v)..., state_chip(v)...),
        Column(child_gap=gap, Alignment.End, ribbon(v), side(v)...)),
      bottom)
  end
  Stack(width(grow=GROW), inside..., Alignment.Start, clip=true, background(surface_back()),
    Box(width(grow=GROW), height(grow=GROW), v.mode === :plan3d ? scene_3d(v) : v.canvas),
    panels)
end

export COMPILE_DEBOUNCE_SEC, EXPORT_FORMATS, EXPORT_BUTTONS, ArchView, compiled, give!, param_sheet!, left_row!,
       wire_canvas!, active_result, needs_3d, edited, env_status, glb_key, source_hash_hex, apply_canvas_source!, summary_text, lint_counts, tell_checks!,
       has_selection, select_object!, apply_inspector_edit!, pointed, made_for,
       set_source!, save_file!, save_arch!, reload_file!, reread_file!, history, history!, set_mode!, jump_to_line!,
       export_plan!, start_install_deps!, tick!, act!,
       compact, browsing, show_checks!, can_undo, can_redo, step!, finish_plan!, panel_insets, crumb_editor
