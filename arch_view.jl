@use "github.com/jkroso/Prospects.jl" @def
@use "github.com/jkroso/MiniFB.jl" KeyPress KeyRelease MouseMove Keys onkey onmouse
@use "github.com/jkroso/UI.jl" Box Stack Column Row Scroll Text Icon SemanticUI GrowType Alignment WrapMode width height padding background border radius shadow px describe focus handled hittest window_of rect ishovered cursor redraw_in! reuse! scroll_into_view! click_starts! click_ends! STLViewer show!
@use SHA: sha256
@use Colors: @colorant_str, RGBA
@use "./model" RoomInfo LintIssue PlanResult
@use "./engine" compile_sync export_file_sync request_compile! request_glb! install_deps_async! deps_installed find_js_runtime
@use "./canvas" ArchCanvas fit_view! set_canvas_result! format_dim_human
@use "./host" has_ladder ladder palette dark_theme surface_back sans_font mono_font ui_label host_editor notify_news! notify_toast! choose_save_path make_code_editor sync_code_editor! next_buffer_version! save_host_page! is_window_command toggle_fullscreen! export_png_fallback

const COMPILE_DEBOUNCE_SEC = 0.15
const EXPORT_FORMATS = ((:svg, "SVG Vector"), (:dxf, "DXF CAD"), (:pdf, "PDF Drawing"), (:png, "PNG Image"), (:glb, "GLB 3D Model"))
const DRAWER_W = 264px
const TOOLBAR_H = 36px
const BLOCK_ROUND = 8px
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
  split_sub::Symbol = :plan2d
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
  glb_hash::String = ""
  glb_requested_hash::String = ""
  glb_bytes::Union{Nothing,Vector{UInt8}} = nothing
  glb_loading::Bool = false
  glb_error::String = ""
  show_roof::Bool = false
  code_sub::Any = nothing
  code_sync_ver::Int = -1
  code_took::Bool = false
  export_open::Bool = false
  installing_deps::Bool = false
  deps_error::String = ""
  runtime_ok::Union{Nothing,Bool} = nothing
  deps_ok::Union{Nothing,Bool} = nothing
  on_commit_source::Any = nothing
  on_jump_line::Any = nothing
  parts::Dict{Any,Any} = Dict{Any,Any}()
  wired::Bool = false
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

@def mutable struct ArchCodePane <: SemanticUI
  of::Any = nothing
end

# --- State helpers & lifecycle -----------------------------------------------------------

part!(make, v::ArchView, key) = begin
  node = get!(make, v.parts, key)
  node.parent === nothing && setfield!(node, :parent, v)
  node
end

wire_canvas!(v::ArchView) = begin
  c = v.canvas
  c.block_mode = v.block_mode
  c.full = v.full
  v.wired && return v
  setfield!(c, :parent, v)
  c.on_jump_source = line -> jump_to_line!(v, line)
  c.on_drag_preview = new_src -> apply_canvas_source!(v, new_src; commit=false)
  c.on_drag_commit = new_src -> apply_canvas_source!(v, new_src; commit=true)
  c.on_interact = () -> (v.export_open = false; nothing)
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

needs_3d(v::ArchView) = v.mode === :plan3d || (v.mode === :split && v.split_sub === :plan3d)

edited(v::ArchView) = v.source != v.saved_source

summary_text(v::ArchView) = begin
  res = active_result(v)
  (res === nothing || !res.ok) && return ""
  area = round(res.total_area_m2; digits=1)
  n = res.room_count
  "$(area) m² · $(n) $(n == 1 ? "room" : "rooms")"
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
    v.glb_bytes = nothing
    v.glb_hash = ""
    v.glb_requested_hash = ""
    v.glb_error = ""
    v.glb_loading = false
    set_canvas_result!(v.canvas, nothing; stale=false)
    return v
  end
  rt_ok, deps_ok = env_status(v)
  (rt_ok && deps_ok) || return v
  h = source_hash_hex(src)
  v.compiling = true
  request_compile!(objectid(v), src) do res, err
    lock(v.pending_lock) do
      v.pending_result[] = (h, res, err)
    end
  end
  v
end

glb_key(v::ArchView, src::AbstractString=v.source) = source_hash_hex(src) * (v.show_roof ? ":roof" : ":open")

dispatch_glb!(v::ArchView, h::String) = begin
  rt_ok, deps_ok = env_status(v)
  (rt_ok && deps_ok) || return v
  src = v.source
  roof = v.show_roof
  v.glb_loading = true
  v.glb_requested_hash = h
  v.glb_error = ""
  request_glb!(objectid(v), src; roof=roof) do bytes, err
    lock(v.pending_lock) do
      v.pending_glb[] = (h, bytes, err)
    end
  end
  v
end

ensure_viewer3d!(v::ArchView) = begin
  fill_mode = !v.block_mode || v.full
  if v.viewer3d === nothing
    p = isempty(v.path) ? "plan.glb" : v.path
    v.viewer3d = STLViewer(path=p, fill=fill_mode, foot=false)
    setfield!(v.viewer3d, :parent, v)
  else
    v.viewer3d.fill = fill_mode
  end
  fill_mode || (v.viewer3d.height = max(120px, v.tall - TOOLBAR_H))
  v.viewer3d
end

ensure_code_sub!(v::ArchView) = begin
  if v.code_sub === nothing && has_ladder()
    pane = part!(() -> ArchCodePane(of=v), v, :code_pane)
    lines = split_source_lines(v.source)
    sub = make_code_editor(v, lines; parent=pane)
    if sub !== nothing
      v.code_sub = sub
      v.code_sync_ver = sub.buf.version
    end
  end
  v.code_sub
end

split_source_lines(src::AbstractString) = begin
  ls = String.(split(String(src), '\n'))
  isempty(ls) ? [""] : ls
end

sync_code_buffer!(v::ArchView) = begin
  sub = v.code_sub
  sub === nothing && return v
  b = sub.buf
  new_lines = split_source_lines(v.source)
  b.lines == new_lines && return v
  b.lines = new_lines
  max_line = length(new_lines)
  cl = clamp(b.caret[1], 1, max_line)
  cc = clamp(b.caret[2], 0, length(new_lines[cl]))
  al = clamp(b.anchor[1], 1, max_line)
  ac = clamp(b.anchor[2], 0, length(new_lines[al]))
  b.caret = (cl, cc)
  b.anchor = (al, ac)
  hasproperty(b, :undo) && empty!(b.undo)
  hasproperty(b, :redo) && empty!(b.redo)
  hasproperty(b, :others) && empty!(b.others)
  hasproperty(b, :kinds_at) && (b.kinds_at = -1)
  next_buffer_version!(b)
  v.code_sync_ver = b.version
  v
end

apply_canvas_source!(v::ArchView, new_src::AbstractString; commit::Bool=false) = begin
  s = String(new_src)
  changed = (s != v.source)
  v.source = s
  v.dirty = (v.source != v.saved_source)
  v.canvas.source = s
  sync_code_buffer!(v)
  if changed
    v.pending_compile_at = 0.0
    dispatch_compile!(v)
  end
  if commit && v.on_commit_source !== nothing
    v.on_commit_source(s)
  end
  v
end

set_source!(v::ArchView, src::AbstractString; immediate::Bool=false, from_disk::Bool=false) = begin
  wire_canvas!(v)
  s = String(src)
  v.source = s
  v.canvas.source = s
  if from_disk
    v.saved_source = s
    v.dirty = false
  else
    v.dirty = (v.source != v.saved_source)
  end
  sync_code_buffer!(v)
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
  pull_code_sub!(v)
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

pull_code_sub!(v::ArchView) = begin
  sub = v.code_sub
  sub === nothing && return false
  b = sub.buf
  b.version == v.code_sync_ver && return false
  v.code_sync_ver = b.version
  new_src = join(b.lines, "\n")
  new_src == v.source && return false
  v.source = new_src
  v.dirty = (v.source != v.saved_source)
  v.canvas.source = new_src
  v.pending_compile_at = time() + COMPILE_DEBOUNCE_SEC
  v.on_commit_source !== nothing && v.on_commit_source(new_src)
  true
end

reload_file!(v::ArchView) = begin
  isempty(v.path) && error("ArchView has no file path to reload")
  isfile(v.path) || error("File not found: $(v.path)")
  set_source!(v, read(v.path, String); immediate=true, from_disk=true)
end

set_mode!(v::ArchView, mode::Symbol) = begin
  mode in (:plan2d, :plan3d, :split) || error("Invalid ArchView mode: $mode")
  v.mode = mode
  mode === :split && ensure_code_sub!(v)
  v
end

jump_to_line!(v::ArchView, line::Int) = begin
  line > 0 || return v
  if v.on_jump_line !== nothing && v.on_jump_line(line) === true
    return v
  end
  v.mode === :split || set_mode!(v, :split)
  sub = ensure_code_sub!(v)
  if sub !== nothing
    b = sub.buf
    target = clamp(line, 1, max(1, length(b.lines)))
    b.caret = b.anchor = (target, 0)
    hasproperty(sub, :reveal) && (sub.reveal = true)
    window_of(v) !== nothing && focus(sub)
  end
  v
end

export_plan!(v::ArchView, format::Symbol, outpath::AbstractString; in_window=nothing) = begin
  fmt = Symbol(lowercase(String(format)))
  src = v.source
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

  # 1. Drain compiled 2D result (discard late results when source cleared or superseded)
  got_res = lock(v.pending_lock) do
    x = v.pending_result[]
    v.pending_result[] = nothing
    x
  end
  if got_res !== nothing
    src_hash, res, err = got_res
    if isempty(strip(v.source))
      v.compiling = false
    elseif src_hash == source_hash_hex(v.source)
      v.compiling = false
      v.result = res
      if res !== nothing && res.ok
        v.last_good = res
        v.error_msg = ""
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
    g_key, bytes, err = got_glb
    if isempty(strip(v.source))
      v.glb_loading = false
    elseif g_key == glb_key(v)
      v.glb_loading = false
      if bytes isa Vector{UInt8} && !isempty(bytes)
        v.glb_hash = g_key
        v.glb_bytes = bytes
        v.glb_error = ""
        viewer = ensure_viewer3d!(v)
        show!(viewer, bytes)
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

  # 4. Poll embedded Split editor changes
  v.mode === :split && pull_code_sub!(v)

  # 5. Fire debounced compile when due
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

# --- Actions & sub-widget events ---------------------------------------------------------

act!(v::ArchView, action, w=nothing) = begin
  action === :toggle_export || (v.export_open = false)
  if action === :fit
    if needs_3d(v) && v.viewer3d !== nothing
      v.viewer3d.zoom = 1.0
      v.viewer3d.shift = (0.0, 0.0)
    else
      fit_view!(v.canvas)
    end
  elseif action === :toggle_export
    v.export_open = !v.export_open
  elseif action === :toggle_lint
    v.drawer = (v.drawer === :lint ? :none : :lint)
  elseif action === :toggle_rooms
    v.drawer = (v.drawer === :rooms ? :none : :rooms)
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
  elseif action isa Tuple && action[1] === :mode
    set_mode!(v, action[2])
  elseif action isa Tuple && action[1] === :split_sub
    v.split_sub = action[2]
  elseif action isa Tuple && action[1] === :export
    fmt = action[2]
    v.export_open = false
    base = isempty(v.path) ? "plan" : first(splitext(basename(v.path)))
    dir = isempty(v.path) ? "" : dirname(v.path)
    out = choose_save_path(w, "$(base).$(fmt)"; dir=dir)
    if out !== nothing
      export_plan!(v, fmt, out; in_window=host_editor(v))
    end
  end
  handled
end

arch_btn!(v::ArchView, key, action; icon="", words="", on=false, off=false, accent=false, badge_color=nothing) = begin
  b = part!(() -> ArchButton(of=v), v, (:btn, key))
  b.action = action
  b.icon = icon
  b.words = words
  b.on = on
  b.off = off
  b.accent = accent
  b.badge_color = badge_color
  b
end

describe(b::ArchButton) = begin
  pal = palette()
  filled = b.accent && !b.off
  fg = b.off ? pal.faint : filled ? pal.bg : b.badge_color !== nothing ? b.badge_color : b.on ? pal.accent : pal.ink
  ic = b.off ? pal.faint : filled ? pal.bg : b.badge_color !== nothing ? b.badge_color : b.on ? pal.accent : pal.dim
  bg = filled ? (ishovered(b) ? RGBA(pal.accent, 0.85) : pal.accent) :
       b.on ? pal.active :
       ishovered(b) && !b.off ? pal.hover : CLEAR
  Box(height(24px), padding(filled ? 10px : 7px, 0px), radius(5px), Alignment.Center, background(bg),
    Row(Alignment.Center, child_gap=4px,
      (isempty(b.icon) ? () : (Icon(b.icon, size=13px, color=ic),))...,
      (isempty(b.words) ? () : (ui_label(b.words, 12px; color=fg, weight=(filled || b.on) ? "Semibold" : ""),))...))
end

cursor(b::ArchButton) = b.off ? :arrow : :hand
onkey(b::ArchButton, ev::KeyPress{Keys.mouse_left}) = (click_starts!(b, ev); handled)
onkey(b::ArchButton, ev::KeyRelease{Keys.mouse_left}) = click_ends!(b, ev) do
  b.off ? handled : act!(b.of, b.action, ev.window)
end

describe(r::ArchDrawerRow) = begin
  pal = palette()
  bg = ishovered(r) ? pal.hover : CLEAR
  Column(width(grow=GROW), padding(10px, 7px), child_gap=2px, Alignment.Start, background(bg),
    Row(width(grow=GROW), child_gap=6px, Alignment.Center,
      (r.dot_color === nothing ? () : (Box(fixed_w(7px), height(7px), radius(4px), background(r.dot_color)),))...,
      Box(width(grow=GROW), clip=true, ui_label(r.title, 12px; color=pal.ink, weight="Semibold")),
      (r.line > 0 ? (ui_label("L$(r.line)", 11px; color=pal.dim),) : ())...),
    (isempty(r.subtitle) ? () :
      (Box(width(grow=GROW), clip=true,
           Text(r.subtitle, size=11px, family=sans_font(), color=pal.dim, wrap=WrapMode.words)),))...)
end

cursor(::ArchDrawerRow) = :hand
onkey(r::ArchDrawerRow, ev::KeyPress{Keys.mouse_left}) = (click_starts!(r, ev); handled)
onkey(r::ArchDrawerRow, ev::KeyRelease{Keys.mouse_left}) = click_ends!(r, ev) do
  v = r.of::ArchView
  if r.kind === :room && !isempty(r.item_id)
    v.canvas.selected_kind = :room
    v.canvas.selected_id = r.item_id
  end
  r.line > 0 && jump_to_line!(v, r.line)
  handled
end

# --- Embedded Split code pane & key routing ----------------------------------------------

"Owner key hook for Ladder's embedded `small_editor` (`Ladder.owner_key!(v::ArchView, e, w, K, command, select)`)."
handle_code_key!(v::ArchView, e, w, K::Keys, command::Union{Nothing,Symbol}, select::Bool=false) = begin
  if K == Keys.escape
    v.code_took = false
    if v.export_open
      v.export_open = false
      return handled
    end
    if e !== nothing && hasproperty(e, :buf) && e.buf.anchor != e.buf.caret
      e.buf.anchor = e.buf.caret
      return handled
    end
    target = (v.split_sub === :plan3d && v.viewer3d !== nothing) ? v.viewer3d : v.canvas
    window_of(v) !== nothing && focus(target)
    return handled
  end
  if command === :save
    v.code_took = false
    save_arch!(v)
    return handled
  end
  if command === nothing
    v.code_took = true
    return :text
  end
  if is_window_command(command)
    v.code_took = false
    return nothing
  end
  v.code_took = true
  :text
end

# Save on ⌘S when ArchView (canvas / 3D / toolbar) has focus outside `code_sub`.
onkey(v::ArchView, ev::KeyPress{Keys.s}) = begin
  if v.code_took
    v.code_took = false
    return handled
  end
  w = ev.window
  cmd_only = w !== nothing && (Keys.cmd in w.keys) &&
             !(Keys.shft in w.keys) && !(Keys.opt in w.keys) && !(Keys.ctrl in w.keys)
  cmd_only || return nothing
  save_arch!(v)
  handled
end

# Dismiss open Export menu on Escape when focus is outside `code_sub`.
onkey(v::ArchView, ::KeyPress{Keys.escape}) = begin
  v.export_open || return nothing
  v.export_open = false
  handled
end

# Stop keys already handled by `code_sub` from bubbling to the host Editor (e.g. ⌘Z).
onkey(v::ArchView, ::KeyPress) = v.code_took ? (v.code_took = false; handled) : nothing

describe(p::ArchCodePane) = begin
  v = p.of::ArchView
  pal = palette()
  if has_ladder()
    sub = ensure_code_sub!(v)
    if sub !== nothing
      L = ladder()
      host = host_editor(v)
      host !== nothing && sync_code_editor!(sub, host)
      g = L.gutter(sub)
      r = rect(p)
      room = r !== nothing && r.width > 40px ? max(r.width - g - 20px, 120px) : 320px
      L.layout!(sub, room)
      if hasproperty(sub, :reveal) && sub.reveal && !isempty(sub.layout)
        b = sub.buf
        it = L.item(sub, clamp(b.caret[1], 1, length(b.lines)))
        top, bottom = it.top, it.top + it.tall
        if isdefined(L, :Flow) && it.content isa L.Flow
          k, x = L.spot(it.content, b.caret[2])
          top = it.top + L.line_top(it.content, k)
          bottom = top + it.content.lines[k].high
          if isdefined(L, :wraps) && !L.wraps(sub)
            pad_x = 24px
            x < b.across + pad_x && (b.across = x - pad_x)
            x > b.across + sub.width - pad_x && (b.across = x - sub.width + pad_x)
            isdefined(L, :scroll_sideways!) && L.scroll_sideways!(sub, 0px)
          end
        end
        scroll_into_view!(sub.scroll, 8px + top, 8px + bottom + 24px)
        sub.reveal = false
      end
      page = Row(width(grow=GROW), Alignment.Start,
                 padding(8px, 8px, 24px, g + 12px), clip_x=true,
                 Box(Alignment.Start, offset_x=-L.sideways(sub), L.node!(L.Document, sub, :document)))
      return Box(width(grow=GROW), height(grow=GROW), background(pal.bg), border(1px, :solid, pal.line)[:right],
                 reuse!(sub.scroll, page))
    end
  end
  scroll = part!(() -> Scroll(width(grow=GROW), height(grow=GROW)), v, :code_scroll)
  Box(width(grow=GROW), height(grow=GROW), padding(10px, 8px), background(pal.bg),
      border(1px, :solid, pal.line)[:right],
      reuse!(scroll, Text(v.source, size=12px, family=mono_font(), color=pal.ink, wrap=WrapMode.none)))
end

cursor(::ArchCodePane) = :ibeam
focus(p::ArchCodePane) = (p.of.code_sub !== nothing && focus(p.of.code_sub); nothing)
onkey(p::ArchCodePane, ev::KeyPress{Keys.mouse_left}) = begin
  v = p.of::ArchView
  v.export_open = false
  if has_ladder() && v.code_sub !== nothing && hittest(ev.window) === p
    focus(v.code_sub)
    try ladder().press!(v.code_sub, ev.window.mouse) catch end
  end
  handled
end
# Absorb pointer drag & release so interactions inside Split code never bubble to host Markdown Document.
onkey(::ArchCodePane, ::KeyRelease{Keys.mouse_left}) = handled
onmouse(::ArchCodePane, ::MouseMove) = handled

# --- Toolbar, drawers, 3D pane & main describe -------------------------------------------

deps_notice_bar(v::ArchView) = begin
  rt_ok, ok_deps = env_status(v)
  (rt_ok && ok_deps && !v.installing_deps) && return ()
  pal = palette()
  warn_bg = dark_theme() ? RGBA(0.32, 0.24, 0.08, 0.9) : colorant"rgb(254,249,231)"
  warn_fg = dark_theme() ? colorant"rgb(251,191,36)" : colorant"rgb(146,64,14)"
  if !rt_ok
    msg = "Node.js or Bun is required to compile ArchLang floor plans."
    return (Row(width(grow=GROW), height(32px), padding(10px, 0px), child_gap=8px, Alignment.Center,
                background(warn_bg), border(1px, :solid, pal.line)[:bottom],
                ui_label(msg, 12px; color=warn_fg)),)
  end
  msg = v.installing_deps ? "Installing ArchLang compiler…" :
        isempty(v.deps_error) ? "ArchLang compiler dependencies are not installed." :
        "Install failed: $(first(v.deps_error, 80))"
  (Row(width(grow=GROW), height(34px), padding(10px, 0px), child_gap=8px, Alignment.Center,
       background(warn_bg), border(1px, :solid, pal.line)[:bottom],
       Box(width(grow=GROW), clip=true, ui_label(msg, 12px; color=warn_fg)),
       arch_btn!(v, :install_deps, :install_deps; words="Install ArchLang Compiler", accent=true, off=v.installing_deps)),)
end

arch_toolbar(v::ArchView) = begin
  pal = palette()
  lc = lint_counts(v)
  lint_words, lint_col = if lc.errors > 0
    ("✕ $(lc.errors)", pal.removed)
  elseif lc.warnings > 0
    ("⚠ $(lc.warnings)", dark_theme() ? colorant"rgb(245,158,11)" : colorant"rgb(180,83,9)")
  else
    ("✓", pal.added)
  end
  summary = summary_text(v)
  split_toggle = v.mode === :split ? (
    Box(fixed_w(1px), height(16px), background(pal.line)),
    arch_btn!(v, :split_2d, (:split_sub, :plan2d); words="2D", on=v.split_sub === :plan2d),
    arch_btn!(v, :split_3d, (:split_sub, :plan3d); words="3D", on=v.split_sub === :plan3d),
  ) : ()
  roof_btn = needs_3d(v) ? (
    arch_btn!(v, :roof, :toggle_roof; words="Roof", on=v.show_roof),
  ) : ()
  full_btn = v.block_mode ? (
    arch_btn!(v, :full, :toggle_full; icon=v.full ? "fullscreen-exit" : "arrows-fullscreen"),
  ) : ()
  Row(width(grow=GROW), height(TOOLBAR_H), padding(8px, 0px), child_gap=4px, Alignment.Center,
      background(pal.block), border(1px, :solid, pal.line)[:bottom],
      arch_btn!(v, :mode_2d, (:mode, :plan2d); words="2D", on=v.mode === :plan2d),
      arch_btn!(v, :mode_3d, (:mode, :plan3d); words="3D", on=v.mode === :plan3d),
      arch_btn!(v, :mode_split, (:mode, :split); words="Split", on=v.mode === :split),
      split_toggle...,
      roof_btn...,
      Box(fixed_w(6px)),
      (isempty(summary) ? () : (ui_label(summary, 12px; color=pal.dim),))...,
      (v.compiling ? (ui_label("Compiling…", 11px; color=pal.faint),) : ())...,
      Box(width(grow=GROW)),
      arch_btn!(v, :lint, :toggle_lint; words=lint_words, on=v.drawer === :lint, badge_color=lint_col),
      arch_btn!(v, :rooms, :toggle_rooms; words="Rooms", on=v.drawer === :rooms),
      Box(fixed_w(1px), height(16px), background(pal.line)),
      arch_btn!(v, :fit, :fit; words="Fit"),
      arch_btn!(v, :export, :toggle_export; words="Export…", on=v.export_open),
      full_btn...)
end

view_3d_pane(v::ArchView) = begin
  pal = palette()
  if v.glb_loading && v.glb_bytes === nothing
    return Column(width(grow=GROW), height(grow=GROW), justify=Alignment.Center, Alignment.Center, background(surface_back()),
      Box(padding(12px, 6px), radius(6px), background(pal.block), border(1px, :solid, pal.line),
          ui_label("Generating 3D model…", 12px; color=pal.dim)))
  end
  if !isempty(v.glb_error) && v.glb_bytes === nothing
    return Column(width(grow=GROW), height(grow=GROW), justify=Alignment.Center, Alignment.Center, child_gap=8px,
      padding(16px, 16px), background(surface_back()),
      ui_label("3D preview unavailable", 13px; color=pal.ink, weight="Semibold"),
      Box(width(preferred=320px), Text(v.glb_error, size=12px, family=sans_font(), color=pal.dim, wrap=WrapMode.words)),
      arch_btn!(v, :retry_3d, :retry_3d; words="Retry 3D"))
  end
  if v.glb_bytes === nothing
    return Column(width(grow=GROW), height(grow=GROW), justify=Alignment.Center, Alignment.Center, background(surface_back()),
      ui_label("Switch to 3D with a valid plan to preview.", 12px; color=pal.dim))
  end
  viewer = ensure_viewer3d!(v)
  isempty(v.glb_error) && return viewer
  warn_bg = dark_theme() ? RGBA(0.32, 0.24, 0.08, 0.9) : colorant"rgb(254,249,231)"
  warn_fg = dark_theme() ? colorant"rgb(251,191,36)" : colorant"rgb(146,64,14)"
  Column(width(grow=GROW), height(grow=GROW), Alignment.Start,
    Row(width(grow=GROW), height(32px), padding(10px, 0px), child_gap=8px, Alignment.Center,
        background(warn_bg), border(1px, :solid, pal.line)[:bottom],
        Box(width(grow=GROW), clip=true, ui_label("3D update failed: $(first(v.glb_error, 80))", 12px; color=warn_fg)),
        arch_btn!(v, :retry_3d, :retry_3d; words="Retry 3D")),
    Box(width(grow=GROW), height(grow=GROW), viewer))
end

drawer_pane(v::ArchView) = begin
  v.drawer === :none && return ()
  pal = palette()
  scroll = part!(() -> Scroll(width(grow=GROW), height(grow=GROW)), v, (:drawer_scroll, v.drawer))
  rows = Any[]
  if v.drawer === :lint
    diags = v.result === nothing ? LintIssue[] : v.result.diagnostics
    if isempty(diags)
      push!(rows, Box(padding(12px, 12px), ui_label("No lint issues.", 12px; color=pal.added)))
    else
      for (i, d) in enumerate(diags)
        col = d.severity === :error ? pal.removed :
              d.severity === :warning ? (dark_theme() ? colorant"rgb(245,158,11)" : colorant"rgb(180,83,9)") :
              pal.accent
        sub = isempty(d.hint) ? d.message : "$(d.message) — $(d.hint)"
        row = part!(() -> ArchDrawerRow(of=v), v, (:lint_row, i))
        row.kind, row.line, row.item_id = :lint, d.line, ""
        row.title = isempty(d.code) ? uppercase(String(d.severity)) : d.code
        row.subtitle = sub
        row.dot_color = col
        push!(rows, row)
      end
    end
  elseif v.drawer === :rooms
    res = active_result(v)
    rooms = res === nothing ? RoomInfo[] : res.rooms
    if isempty(rooms)
      push!(rows, Box(padding(12px, 12px), ui_label("No rooms found.", 12px; color=pal.dim)))
    else
      for (i, r) in enumerate(rooms)
        name = isempty(r.label) ? r.id : r.label
        dims = "$(format_dim_human(r.w)) × $(format_dim_human(r.h)) · $(round(r.area_m2; digits=1)) m²"
        extras = "$(r.doors)d · $(r.windows)w"
        row = part!(() -> ArchDrawerRow(of=v), v, (:room_row, i))
        row.kind, row.line, row.item_id = :room, r.line, r.id
        row.title = name
        row.subtitle = "$(dims) · $(extras)"
        row.dot_color = v.canvas.selected_id == r.id ? pal.accent : pal.marker
        push!(rows, row)
      end
    end
  end
  title = v.drawer === :lint ? "Diagnostics" : "Rooms"
  (Column(fixed_w(DRAWER_W), height(grow=GROW), Alignment.Start, background(pal.panel),
          border(1px, :solid, pal.line)[:left],
          Row(width(grow=GROW), height(30px), padding(10px, 0px), Alignment.Center,
              border(1px, :solid, pal.line)[:bottom],
              ui_label(title, 12px; color=pal.dim, weight="Semibold")),
          reuse!(scroll, Column(width(grow=GROW), Alignment.Start, rows...))),)
end

export_overlay(v::ArchView) = begin
  v.export_open || return ()
  pal = palette()
  items = [arch_btn!(v, (:exp, fmt), (:export, fmt); words=lbl) for (fmt, lbl) in EXPORT_FORMATS]
  (Row(width(grow=GROW), padding(8px, 6px), justify=Alignment.End, Alignment.Start,
       Column(fixed_w(150px), padding(6px, 6px), child_gap=2px, Alignment.Start,
              background(pal.float), radius(7px), border(1px, :solid, pal.line),
              shadow(0, 6, 18, RGBA(0, 0, 0, dark_theme() ? 0.4 : 0.16)),
              items...)),)
end

describe(v::ArchView) = begin
  wire_canvas!(v)
  if v.compiling || v.glb_loading || v.installing_deps || v.exporting > 0 || v.pending_compile_at > 0.0
    window_of(v) !== nothing && redraw_in!(v, 0.05)
  end
  pal = palette()
  main_pane = if v.mode === :plan2d
    v.canvas
  elseif v.mode === :plan3d
    view_3d_pane(v)
  else
    code = part!(() -> ArchCodePane(of=v), v, :code_pane)
    preview = v.split_sub === :plan3d ? view_3d_pane(v) : v.canvas
    Row(width(grow=GROW), height(grow=GROW), Alignment.Start,
        Box(width(percent=0.42, min=180px), height(grow=GROW), code),
        Box(width(grow=GROW), height(grow=GROW), preview))
  end

  body = Stack(width(grow=GROW), height(grow=GROW), Alignment.Start,
    Row(width(grow=GROW), height(grow=GROW), Alignment.Start,
        Box(width(grow=GROW), height(grow=GROW), main_pane),
        drawer_pane(v)...),
    export_overlay(v)...)

  h = (v.block_mode && !v.full) ? height(v.tall) : height(grow=GROW)
  frame_attrs = (v.block_mode && !v.full) ? (radius(BLOCK_ROUND), border(1px, :solid, pal.line)) : ()
  Column(width(grow=GROW), h, Alignment.Start, clip=true, background(surface_back()), frame_attrs...,
         arch_toolbar(v),
         deps_notice_bar(v)...,
         body)
end

export COMPILE_DEBOUNCE_SEC, EXPORT_FORMATS, ArchView, ArchButton, ArchDrawerRow, ArchCodePane,
       wire_canvas!, active_result, needs_3d, edited, summary_text, lint_counts,
       set_source!, save_file!, save_arch!, pull_code_sub!, reload_file!, set_mode!, jump_to_line!,
       export_plan!, sync_code_buffer!, handle_code_key!, start_install_deps!, tick!, act!
