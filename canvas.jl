@use "github.com/jkroso/Prospects.jl" @def
@use "github.com/jkroso/MiniFB.jl" KeyPress KeyRelease MouseMove Keys onkey onmouse onscroll
@use "github.com/jkroso/MiniFB.jl/skia" sk_color measure_text
@use "github.com/jkroso/UI.jl" Box SemanticUI ConcreteRect GrowType width height px describe draw focus handled window_of ishovered cursor with_clip image_source skia_font onpinch MouseScroll Pinch
@use Skia
@use SHA: sha256
@use Colors: @colorant_str, RGBA
@use "./model" RoomInfo WallInfo OpeningInfo FurnitureInfo PlanResult
@use "./source_edit" can_resize_room rewrite_room_dimension snap_mm format_dim
@use "./host" palette surface_back sans_font rasterize_svg forget_svg!

svg_cache_dir() = joinpath(tempdir(), "archlang_ladder_svg")
const SVG_BUCKETS = (1000, 1600, 2400, 3200)
const MAX_SVG_CACHE = 8
const FIT_PADDING = 16.0
const MIN_ZOOM = 0.25
const MAX_ZOOM = 12.0
const HANDLE_HIT_PX = 9.0
const HANDLE_RADIUS_PX = 5.0
const OPENING_HIT_PX = 14.0
const WALL_HIT_PX = 8.0
const DOUBLE_CLICK_SEC = 0.35
const DRAG_PREVIEW_INTERVAL = 0.04

const LINEAR_SAMPLING = Skia.sk_sampling_options_t(
  0, false, Skia.sk_cubic_resampler_t(0f0, 0f0),
  Skia.SK_FILTER_MODE_LINEAR, Skia.SK_MIPMAP_MODE_NONE,
)

px_val(v) = Float64(convert(px, v).value)
px_val(v::Real) = Float64(v)

@def struct RoomHandle
  room_id::String = ""
  edge::Symbol = :east
  axis::Symbol = :w
  x::Float64 = 0.0
  y::Float64 = 0.0
end

@def mutable struct EdgeDrag
  room::RoomInfo = RoomInfo()
  orig_source::String = ""
  edge::Symbol = :east
  axis::Symbol = :w
  orig_mm::Float64 = 0.0
  current_mm::Float64 = 0.0
  start_screen::NTuple{2,Float64} = (0.0, 0.0)
  transform::NTuple{3,Float64} = (1.0, 0.0, 0.0)
  preview_box::NTuple{4,Float64} = (0.0, 0.0, 0.0, 0.0)
  last_preview_at::Float64 = 0.0
  last_preview_src::String = ""
  last_fine::Bool = false
  changed::Bool = false
end

@def mutable struct ArchCanvas <: SemanticUI
  result::Union{Nothing,PlanResult} = nothing
  source::String = ""
  plan_stale::Bool = false
  block_mode::Bool = false
  full::Bool = false
  pan_x::Float64 = 0.0
  pan_y::Float64 = 0.0
  zoom::Float64 = 1.0
  fit::Bool = true
  last_box::NTuple{4,Float64} = (0.0, 0.0, 0.0, 0.0)
  # How much of the view the panels over it cover, from its top, right, bottom and left: the 3D model fits in what's left
  insets::NTuple{4,Float64} = (0.0, 0.0, 0.0, 0.0)
  selected_id::String = ""
  selected_kind::Union{Nothing,Symbol} = nothing
  hover_item::Any = nothing
  hover_handle::Union{Nothing,RoomHandle} = nothing
  mouse_screen::NTuple{2,Float64} = (0.0, 0.0)
  drag::Union{Nothing,EdgeDrag} = nothing
  panning::Any = nothing
  last_click::NTuple{3,Float64} = (0.0, 0.0, 0.0)
  svg_file_hash::String = ""
  svg_file_path::String = ""
  svg_files::Vector{String} = String[]
  svg_keys::Vector{String} = String[]
  on_select::Any = nothing
  on_jump_source::Any = nothing
  on_drag_preview::Any = nothing
  on_drag_commit::Any = nothing
  on_interact::Any = nothing
end

# --- SVG rasterization cache -------------------------------------------------------------

bucket_side(req_px::Real) = begin
  r = Float64(req_px)
  for b in SVG_BUCKETS
    r <= b && return b
  end
  SVG_BUCKETS[end]
end

touch_lru!(list::Vector{String}, item::String, max_size::Int, on_evict) = begin
  idx = findfirst(==(item), list)
  idx !== nothing && deleteat!(list, idx)
  push!(list, item)
  while length(list) > max_size
    old = popfirst!(list)
    on_evict(old)
  end
  item
end

ensure_svg_file!(c::ArchCanvas, res::PlanResult) = begin
  isempty(res.svg) && return ""
  h = isempty(res.source_hash) ? bytes2hex(sha256(res.svg)) : res.source_hash
  c.svg_file_hash == h && isfile(c.svg_file_path) && return c.svg_file_path
  dir = svg_cache_dir()
  mkpath(dir)
  tag = first(h, min(16, length(h)))
  path = joinpath(dir, "plan_$(string(objectid(c), base=16))_$(tag).svg")
  if !isfile(path)
    tmp = path * ".tmp.$(getpid())"
    write(tmp, res.svg)
    mv(tmp, path; force=true)
  end
  touch_lru!(c.svg_files, path, MAX_SVG_CACHE, old -> rm(old; force=true))
  c.svg_file_hash = h
  c.svg_file_path = path
  path
end

svg_image_key(c::ArchCanvas, res::PlanResult, w_px::Real, h_px::Real) = begin
  path = ensure_svg_file!(c, res)
  isempty(path) && return nothing
  z = c.fit ? 1.0 : c.zoom
  side = bucket_side(max(Float64(w_px), Float64(h_px)) * z * 2.0)
  key = rasterize_svg(path, side)
  key === nothing && return nothing
  touch_lru!(c.svg_keys, String(key), MAX_SVG_CACHE, forget_svg!)
  key
end

set_canvas_result!(c::ArchCanvas, res::Union{Nothing,PlanResult}; stale::Bool=false) = begin
  if c.result !== res
    c.result = res
    c.hover_item = nothing
    c.hover_handle = nothing
  end
  c.plan_stale = stale
  c
end

# --- Camera & coordinate transforms ------------------------------------------------------

effective_view_box(res::Union{Nothing,PlanResult}) = begin
  res === nothing && return (0.0, 0.0, 1000.0, 1000.0)
  vx, vy, vw, vh = res.view_box
  (vw > 0.0 && vh > 0.0) && return (vx, vy, vw, vh)
  bx, by, bw, bh = res.bounds
  (bw > 0.0 && bh > 0.0) && return (bx, by, bw, bh)
  (0.0, 0.0, 1000.0, 1000.0)
end

"""
Compute `(scale, ox, oy)` centring SVG `view_box = (vx, vy, vw, vh)` inside `(rw, rh)` with padding.
With `shorter`, it fits along the shorter side of `(rw, rh)`: in a wide view the paper is as tall as the view.
Then the paper can go past the longer side's edges, where it doesn't show.
"""
fit_transform(vb::NTuple{4,Float64}, rw::Real, rh::Real; pad::Real=FIT_PADDING, shorter::Bool=false) = begin
  vx, vy, vw, vh = vb
  w = max(1.0, Float64(rw))
  h = max(1.0, Float64(rh))
  avail_w = max(1.0, w - 2.0 * Float64(pad))
  avail_h = max(1.0, h - 2.0 * Float64(pad))
  scale = !(vw > 0.0 && vh > 0.0) ? 1.0 :
          shorter ? (w >= h ? avail_h / vh : avail_w / vw) :
          min(avail_w / vw, avail_h / vh)
  ox = (w - vw * scale) / 2.0 - vx * scale
  oy = (h - vh * scale) / 2.0 - vy * scale
  (scale, ox, oy)
end

canvas_transform(c::ArchCanvas) = begin
  bx, by, bw, bh = c.last_box
  bw = bw > 0.0 ? bw : 800.0
  bh = bh > 0.0 ? bh : 600.0
  # The paper fits along the view's shorter side, and the panels lie over it
  rx, ry, w, h = bx, by, bw, bh
  vb = effective_view_box(c.result)
  base_scale, base_ox, base_oy = fit_transform(vb, w, h; pad=0.0, shorter=true)
  z = c.fit ? 1.0 : clamp(c.zoom, MIN_ZOOM, MAX_ZOOM)
  px0 = c.fit ? 0.0 : c.pan_x
  py0 = c.fit ? 0.0 : c.pan_y
  s = base_scale * z
  tx = rx + base_ox * z + (w / 2.0) * (1.0 - z) + px0
  ty = ry + base_oy * z + (h / 2.0) * (1.0 - z) + py0
  (s, tx, ty)
end

plan_to_screen(c::ArchCanvas, x_mm::Real, y_mm::Real) = begin
  s, tx, ty = canvas_transform(c)
  (tx + Float64(x_mm) * s, ty + Float64(y_mm) * s)
end

screen_to_plan(c::ArchCanvas, sx::Real, sy::Real) = begin
  s, tx, ty = canvas_transform(c)
  ((Float64(sx) - tx) / s, (Float64(sy) - ty) / s)
end

fit_view!(c::ArchCanvas) = begin
  c.fit = true
  c.zoom = 1.0
  c.pan_x = 0.0
  c.pan_y = 0.0
  c
end

zoom_at!(c::ArchCanvas, factor::Real, sx::Real, sy::Real) = begin
  f = Float64(factor)
  (isfinite(f) && f > 0.0) || return c
  px_mm, py_mm = screen_to_plan(c, sx, sy)
  new_zoom = clamp((c.fit ? 1.0 : c.zoom) * f, MIN_ZOOM, MAX_ZOOM)
  c.zoom = new_zoom
  c.fit = false
  c.pan_x = 0.0
  c.pan_y = 0.0
  s, tx0, ty0 = canvas_transform(c)
  c.pan_x = Float64(sx) - (tx0 + px_mm * s)
  c.pan_y = Float64(sy) - (ty0 + py_mm * s)
  c
end

# --- Pure hit-testing & handle geometry --------------------------------------------------

"Return the east (`:w`) and south (`:h`) midpoint resize handles matching ArchLang's top-left anchor + `size WxH`."
room_handles(room::RoomInfo) = RoomHandle[
  RoomHandle(room_id=room.id, edge=:east,  axis=:w, x=room.x + room.w,       y=room.y + room.h / 2.0),
  RoomHandle(room_id=room.id, edge=:south, axis=:h, x=room.x + room.w / 2.0, y=room.y + room.h),
]

"Return resize handles for `room` when `can_resize_room(source, room)` is true, else empty."
room_handles(room::RoomInfo, source::AbstractString) =
  can_resize_room(source, room) ? room_handles(room) : RoomHandle[]

selected_room(c::ArchCanvas) = begin
  (c.result === nothing || c.selected_kind !== :room || isempty(c.selected_id)) && return nothing
  for r in c.result.rooms
    r.id == c.selected_id && return r
  end
  nothing
end

hit_handle(c::ArchCanvas, sx::Real, sy::Real) = begin
  room = selected_room(c)
  room === nothing && return nothing
  hs = room_handles(room, c.source)
  isempty(hs) && return nothing
  best = nothing
  best_d = HANDLE_HIT_PX
  for h in hs
    hx, hy = plan_to_screen(c, h.x, h.y)
    d = hypot(Float64(sx) - hx, Float64(sy) - hy)
    if d <= best_d
      best_d = d
      best = h
    end
  end
  best
end

point_segment_dist(px0::Float64, py0::Float64, ax::Float64, ay::Float64, bx::Float64, by::Float64) = begin
  dx, dy = bx - ax, by - ay
  len2 = dx * dx + dy * dy
  len2 <= 1e-12 && return hypot(px0 - ax, py0 - ay)
  t = clamp(((px0 - ax) * dx + (py0 - ay) * dy) / len2, 0.0, 1.0)
  hypot(px0 - (ax + t * dx), py0 - (ay + t * dy))
end

wall_screen_dist(c::ArchCanvas, wall::WallInfo, sx::Float64, sy::Float64) = begin
  pts = wall.points
  n = length(pts)
  n == 0 && return Inf
  if n == 1
    wx, wy = plan_to_screen(c, pts[1][1], pts[1][2])
    return hypot(sx - wx, sy - wy)
  end
  best = Inf
  for i in 1:(n - 1)
    ax, ay = plan_to_screen(c, pts[i][1], pts[i][2])
    bx, by = plan_to_screen(c, pts[i + 1][1], pts[i + 1][2])
    d = point_segment_dist(sx, sy, ax, ay, bx, by)
    d < best && (best = d)
  end
  if wall.closed && n >= 3
    ax, ay = plan_to_screen(c, pts[end][1], pts[end][2])
    bx, by = plan_to_screen(c, pts[1][1], pts[1][2])
    d = point_segment_dist(sx, sy, ax, ay, bx, by)
    d < best && (best = d)
  end
  best
end

opening_kind_symbol(o::OpeningInfo) = begin
  k = lowercase(strip(o.kind))
  k == "window" ? :window : k == "door" ? :door : :opening
end

humanize_name(s::AbstractString) = begin
  t = strip(replace(String(s), '_' => ' ', '-' => ' '))
  isempty(t) ? "" : uppercasefirst(t)
end

"Hit-test openings (highest priority), then furniture, then rooms (smallest area first), then walls."
hit_element(c::ArchCanvas, sx::Real, sy::Real) = begin
  res = c.result
  res === nothing && return nothing
  fx, fy = Float64(sx), Float64(sy)
  s, _, _ = canvas_transform(c)

  # 1. Openings first (doors, windows, openings)
  best_open = nothing
  best_open_d = OPENING_HIT_PX
  for o in res.openings
    ox, oy = plan_to_screen(c, o.x, o.y)
    d = hypot(fx - ox, fy - oy)
    if d <= best_open_d
      best_open_d = d
      best_open = o
    end
  end
  best_open !== nothing && return (opening_kind_symbol(best_open), best_open)

  # 2. Furniture (smallest area wins when overlapping)
  px_mm, py_mm = screen_to_plan(c, fx, fy)
  best_furn = nothing
  best_furn_area = Inf
  for f in res.furniture
    if f.x <= px_mm <= f.x + f.w && f.y <= py_mm <= f.y + f.h
      area = f.w * f.h
      if area < best_furn_area
        best_furn_area = area
        best_furn = f
      end
    end
  end
  best_furn !== nothing && return (:furniture, best_furn)

  # 3. Rooms (smallest area wins for nested rooms)
  best_room = nothing
  best_area = Inf
  for r in res.rooms
    if r.x <= px_mm <= r.x + r.w && r.y <= py_mm <= r.y + r.h
      area = r.w * r.h
      if area < best_area
        best_area = area
        best_room = r
      end
    end
  end
  best_room !== nothing && return (:room, best_room)

  # 4. Walls
  best_wall = nothing
  best_wall_d = Inf
  for w in res.walls
    thresh = max(WALL_HIT_PX, 0.5 * w.thickness * s + 3.0)
    d = wall_screen_dist(c, w, fx, fy)
    if d <= thresh && d < best_wall_d
      best_wall_d = d
      best_wall = w
    end
  end
  best_wall !== nothing && return (:wall, best_wall)

  nothing
end

# --- Formatting & drag helpers -----------------------------------------------------------

format_dim_human(mm::Real) = begin
  v = Float64(mm)
  abs(v) < 1000.0 ? "$(round(Int, v))mm" : format_dim(v, "m")
end

hover_badge_text(kind::Symbol, elem) = begin
  if kind === :room
    name = isempty(elem.label) ? elem.id : elem.label
    area = round(elem.area_m2; digits=1)
    "$(name) · $(format_dim_human(elem.w)) × $(format_dim_human(elem.h)) · $(area) m²"
  elseif kind in (:window, :door, :opening)
    lbl = uppercasefirst(isempty(elem.kind) ? String(kind) : elem.kind)
    "$(lbl) · $(format_dim_human(elem.width))"
  elseif kind === :furniture
    lbl = humanize_name(isempty(elem.category) ? elem.id : elem.category)
    "$(lbl) · $(format_dim_human(elem.w)) × $(format_dim_human(elem.h))"
  elseif kind === :wall
    cat = uppercasefirst(isempty(elem.category) ? "wall" : elem.category)
    "$(cat) wall · $(format_dim_human(elem.thickness))"
  else
    ""
  end
end

drag_preview_box(room::RoomInfo, edge::Symbol, dim_mm::Float64) =
  edge === :east  ? (room.x, room.y, dim_mm, room.h) :
  edge === :west  ? (room.x + room.w - dim_mm, room.y, dim_mm, room.h) :
  edge === :south ? (room.x, room.y, room.w, dim_mm) :
                    (room.x, room.y + room.h - dim_mm, room.w, dim_mm)

drag_raw_mm(room::RoomInfo, edge::Symbol, px_mm::Float64, py_mm::Float64) =
  edge === :east  ? px_mm - room.x :
  edge === :west  ? (room.x + room.w) - px_mm :
  edge === :south ? py_mm - room.y :
                    (room.y + room.h) - py_mm

screen_to_plan_with(tr::NTuple{3,Float64}, sx::Real, sy::Real) =
  ((Float64(sx) - tr[2]) / tr[1], (Float64(sy) - tr[3]) / tr[1])

begin_drag!(c::ArchCanvas, h::RoomHandle, sx::Real, sy::Real) = begin
  room = selected_room(c)
  room === nothing && return nothing
  orig = h.axis === :w ? room.w : room.h
  c.drag = EdgeDrag(
    room = room,
    orig_source = c.source,
    edge = h.edge,
    axis = h.axis,
    orig_mm = orig,
    current_mm = orig,
    start_screen = (Float64(sx), Float64(sy)),
    transform = canvas_transform(c),
    preview_box = (room.x, room.y, room.w, room.h),
    last_preview_at = 0.0,
    last_preview_src = c.source,
    last_fine = false,
    changed = false,
  )
end

update_drag!(c::ArchCanvas, sx::Real, sy::Real; fine::Bool=false, now::Float64=time()) = begin
  d = c.drag
  d === nothing && return nothing
  px_mm, py_mm = screen_to_plan_with(d.transform, sx, sy)
  raw = drag_raw_mm(d.room, d.edge, px_mm, py_mm)
  snapped = snap_mm(raw; fine=fine)
  d.current_mm = snapped
  d.last_fine = fine
  d.preview_box = drag_preview_box(d.room, d.edge, snapped)
  d.changed = abs(snapped - d.orig_mm) >= 1.0
  new_src = d.changed ? rewrite_room_dimension(d.orig_source, d.room, d.axis, snapped; fine=fine) : d.orig_source
  if new_src !== nothing && new_src != d.last_preview_src
    if now - d.last_preview_at >= DRAG_PREVIEW_INTERVAL || d.last_preview_at == 0.0
      d.last_preview_at = now
      d.last_preview_src = new_src
      c.on_drag_preview !== nothing && c.on_drag_preview(new_src)
    end
  end
  new_src
end

finish_drag!(c::ArchCanvas; fine::Bool=false) = begin
  d = c.drag
  c.drag = nothing
  d === nothing && return nothing
  if !d.changed
    if d.last_preview_src != d.orig_source && c.on_drag_preview !== nothing
      c.on_drag_preview(d.orig_source)
    end
    return nothing
  end
  eff_fine = fine || d.last_fine
  new_src = rewrite_room_dimension(d.orig_source, d.room, d.axis, d.current_mm; fine=eff_fine)
  if new_src !== nothing && new_src != d.orig_source
    c.on_drag_commit !== nothing && c.on_drag_commit(new_src)
  end
  new_src
end

# --- Pointer state machine (shared by UI events and headless unit tests) -----------------

pointer_down!(c::ArchCanvas, sx::Real, sy::Real; now::Float64=time()) = begin
  fx, fy = Float64(sx), Float64(sy)
  c.mouse_screen = (fx, fy)
  c.on_interact !== nothing && c.on_interact()
  h = hit_handle(c, fx, fy)
  if h !== nothing
    begin_drag!(c, h, fx, fy)
    return :drag
  end
  hit = hit_element(c, fx, fy)
  if hit !== nothing
    kind, elem = hit
    c.selected_kind = kind
    c.selected_id = elem.id
    c.on_select !== nothing && c.on_select(kind, elem)
    at, lx, ly = c.last_click
    if now - at < DOUBLE_CLICK_SEC && hypot(fx - lx, fy - ly) < 6.0 && elem.line > 0
      c.last_click = (0.0, 0.0, 0.0)
      c.on_jump_source !== nothing && c.on_jump_source(elem.line)
      return :double_click
    end
    c.last_click = (now, fx, fy)
    return :select
  end
  c.last_click = (now, fx, fy)
  c.panning = (fx, fy, c.fit ? 0.0 : c.pan_x, c.fit ? 0.0 : c.pan_y, 0.0)
  :pan
end

pointer_move!(c::ArchCanvas, sx::Real, sy::Real; left_held::Bool=false, fine::Bool=false, now::Float64=time()) = begin
  fx, fy = Float64(sx), Float64(sy)
  c.mouse_screen = (fx, fy)
  if c.drag !== nothing
    if !left_held
      finish_drag!(c; fine=fine)
      return true
    end
    update_drag!(c, fx, fy; fine=fine, now=now)
    return true
  end
  if c.panning !== nothing
    if !left_held
      c.panning = nothing
      return true
    end
    x0, y0, px0, py0, max_d = c.panning
    dist = hypot(fx - x0, fy - y0)
    new_max = max(max_d, dist)
    c.panning = (x0, y0, px0, py0, new_max)
    if new_max >= 4.0
      c.pan_x = px0 + (fx - x0)
      c.pan_y = py0 + (fy - y0)
      c.fit = false
    end
    return true
  end
  c.hover_handle = hit_handle(c, fx, fy)
  c.hover_item = c.hover_handle === nothing ? hit_element(c, fx, fy) : nothing
  false
end

pointer_up!(c::ArchCanvas; fine::Bool=false) = begin
  pan = c.panning
  c.panning = nothing
  if pan !== nothing && pan[5] < 4.0
    c.selected_kind = nothing
    c.selected_id = ""
    c.on_select !== nothing && c.on_select(nothing, nothing)
  end
  finish_drag!(c; fine=fine)
end

# --- Skia drawing helpers ----------------------------------------------------------------

sk_paint(colour, wide::Real=0.0) = begin
  p = Skia.sk_paint_new()
  Skia.sk_paint_set_antialias(p, true)
  Skia.sk_paint_set_color(p, sk_color(colour))
  Skia.sk_paint_set_style(p, wide > 0 ? Skia.SK_PAINT_STYLE_STROKE : Skia.SK_PAINT_STYLE_FILL)
  if wide > 0
    Skia.sk_paint_set_stroke_width(p, Float32(wide))
    Skia.sk_paint_set_stroke_join(p, Skia.SK_STROKE_JOIN_ROUND)
    Skia.sk_paint_set_stroke_cap(p, Skia.SK_STROKE_CAP_ROUND)
  end
  p
end

draw_round_rect(ctx, x, y, w, h, r; fill=nothing, stroke=nothing, wide=1.0, dashed=false) = begin
  path = Skia.sk_path_new()
  rect = Ref(Skia.sk_rect_t(Float32(x), Float32(y), Float32(x + w), Float32(y + h)))
  Skia.sk_path_add_rounded_rect(path, rect, Float32(r), Float32(r), Skia.SK_PATH_DIRECTION_CW)
  if fill !== nothing
    p = sk_paint(fill)
    Skia.sk_canvas_draw_path(ctx, path, p)
    Skia.sk_paint_delete(p)
  end
  if stroke !== nothing
    p = sk_paint(stroke, wide)
    if dashed
      dashes = Float32[6, 4]
      eff = Skia.sk_path_effect_create_dash(dashes, Cint(2), 0f0)
      Skia.sk_paint_set_path_effect(p, eff)
      Skia.sk_path_effect_unref(eff)
    end
    Skia.sk_canvas_draw_path(ctx, path, p)
    Skia.sk_paint_delete(p)
  end
  Skia.sk_path_delete(path)
end

draw_circle(ctx, x, y, r; fill=nothing, stroke=nothing, wide=1.5) = begin
  if fill !== nothing
    p = sk_paint(fill)
    Skia.sk_canvas_draw_circle(ctx, Float32(x), Float32(y), Float32(r), p)
    Skia.sk_paint_delete(p)
  end
  if stroke !== nothing
    p = sk_paint(stroke, wide)
    Skia.sk_canvas_draw_circle(ctx, Float32(x), Float32(y), Float32(r), p)
    Skia.sk_paint_delete(p)
  end
end

draw_polyline(ctx, pts::Vector{NTuple{2,Float64}}, colour, wide; closed::Bool=false) = begin
  length(pts) < 2 && return
  path = Skia.sk_path_new()
  Skia.sk_path_move_to(path, Float32(pts[1][1]), Float32(pts[1][2]))
  for i in 2:length(pts)
    Skia.sk_path_line_to(path, Float32(pts[i][1]), Float32(pts[i][2]))
  end
  closed && Skia.sk_path_close(path)
  p = sk_paint(colour, wide)
  Skia.sk_canvas_draw_path(ctx, path, p)
  Skia.sk_paint_delete(p)
  Skia.sk_path_delete(path)
end

draw_pill_badge(ctx, text::AbstractString, ax::Real, ay::Real, bounds::NTuple{4,Float64};
                bg=RGBA(0.11, 0.12, 0.14, 0.90), fg=colorant"white", font_size::Real=11.0) = begin
  isempty(text) && return
  sf = skia_font(sans_font(), px(font_size), "Semibold")
  tw = Float64(measure_text(sf, text)[1])
  pw = tw + 14.0
  ph = 22.0
  bx = clamp(Float64(ax) + 12.0, bounds[1] + 6.0, max(bounds[1] + 6.0, bounds[1] + bounds[3] - pw - 6.0))
  by = clamp(Float64(ay) - ph - 8.0, bounds[2] + 6.0, max(bounds[2] + 6.0, bounds[2] + bounds[4] - ph - 6.0))
  draw_round_rect(ctx, bx, by, pw, ph, 5.0; fill=bg)
  paint = sk_paint(fg)
  blob = Skia.sk_textblob_make_from_string(text, sf.raw, Skia.SK_TEXT_ENCODING_UTF8)
  if blob != C_NULL
    Skia.sk_canvas_draw_text_blob(ctx, blob, Float32(bx + 7.0), Float32(by + 14.5), paint)
    Skia.sk_textblob_unref(blob)
  end
  Skia.sk_paint_delete(paint)
end

draw_svg_image(ctx, img, src_w, src_h, dx, dy, dw, dh; alpha::UInt8=0xff) = begin
  paint = Skia.sk_paint_new()
  Skia.sk_paint_set_antialias(paint, true)
  # Skia draws an image as opaque as the paint's colour, and its binding has no sk_paint_set_alpha
  alpha < 0xff && Skia.sk_paint_set_color(paint, UInt32(alpha) << 24)
  a = Ref(Skia.sk_rect_t(0f0, 0f0, Float32(src_w), Float32(src_h)))
  b = Ref(Skia.sk_rect_t(Float32(dx), Float32(dy), Float32(dx + dw), Float32(dy + dh)))
  Skia.sk_canvas_draw_image_rect(ctx, img, a, b, Ref(LINEAR_SAMPLING), paint, Skia.SRC_RECT_CONSTRAINT_FAST)
  Skia.sk_paint_delete(paint)
end

draw_fallback_plan(ctx, c::ArchCanvas, res::PlanResult) = begin
  pal = palette()
  for r in res.rooms
    x1, y1 = plan_to_screen(c, r.x, r.y)
    x2, y2 = plan_to_screen(c, r.x + r.w, r.y + r.h)
    draw_round_rect(ctx, x1, y1, x2 - x1, y2 - y1, 2.0; fill=RGBA(pal.stripe, 0.9), stroke=pal.ink, wide=1.5)
  end
end

draw_element_overlay(ctx, c::ArchCanvas, kind::Symbol, elem; selected::Bool=false) = begin
  pal = palette()
  acc = pal.accent
  if kind === :room
    x1, y1 = plan_to_screen(c, elem.x, elem.y)
    x2, y2 = plan_to_screen(c, elem.x + elem.w, elem.y + elem.h)
    draw_round_rect(ctx, x1, y1, x2 - x1, y2 - y1, 2.0;
                    fill=RGBA(acc, selected ? 0.08 : 0.12),
                    stroke=RGBA(acc, selected ? 0.95 : 0.65),
                    wide=selected ? 2.0 : 1.5)
  elseif kind === :furniture
    x1, y1 = plan_to_screen(c, elem.x, elem.y)
    x2, y2 = plan_to_screen(c, elem.x + elem.w, elem.y + elem.h)
    draw_round_rect(ctx, x1, y1, x2 - x1, y2 - y1, 3.0;
                    fill=RGBA(acc, selected ? 0.18 : 0.12),
                    stroke=RGBA(acc, selected ? 0.95 : 0.70),
                    wide=selected ? 2.2 : 1.5)
  elseif kind in (:window, :door, :opening)
    ox, oy = plan_to_screen(c, elem.x, elem.y)
    draw_circle(ctx, ox, oy, selected ? 9.0 : 7.0;
                fill=RGBA(acc, selected ? 0.25 : 0.18),
                stroke=RGBA(acc, selected ? 0.95 : 0.75),
                wide=selected ? 2.2 : 1.5)
  elseif kind === :wall
    pts = [plan_to_screen(c, p[1], p[2]) for p in elem.points]
    draw_polyline(ctx, pts, RGBA(acc, selected ? 0.95 : 0.65), selected ? 3.5 : 2.5; closed=elem.closed)
  end
end

# --- UI.jl SemanticUI interface ----------------------------------------------------------

describe(::ArchCanvas) = Box(width(grow=GrowType.Grow), height(grow=GrowType.Grow))

draw(ctx, size, ui::ConcreteRect, c::ArchCanvas) = begin
  box = (px_val(ui.left), px_val(ui.top), px_val(ui.width), px_val(ui.height))
  c.last_box = box
  (box[3] > 0.0 && box[4] > 0.0) || return nothing
  pal = palette()

  with_clip(ctx, ui.left, ui.top, ui.width, ui.height) do
    # Canvas paper background
    draw_round_rect(ctx, box[1], box[2], box[3], box[4], 0.0; fill=surface_back())

    res = c.result
    if res === nothing
      sf = skia_font(sans_font(), 13px, "")
      msg = "No floor plan to display"
      tw = Float64(measure_text(sf, msg)[1])
      p = sk_paint(pal.dim)
      blob = Skia.sk_textblob_make_from_string(msg, sf.raw, Skia.SK_TEXT_ENCODING_UTF8)
      if blob != C_NULL
        Skia.sk_canvas_draw_text_blob(ctx, blob, Float32(box[1] + (box[3] - tw) / 2.0), Float32(box[2] + box[4] / 2.0), p)
        Skia.sk_textblob_unref(blob)
      end
      Skia.sk_paint_delete(p)
      return nothing
    end

    vb = effective_view_box(res)
    s, _, _ = canvas_transform(c)
    dx, dy = plan_to_screen(c, vb[1], vb[2])
    dw, dh = vb[3] * s, vb[4] * s

    key = svg_image_key(c, res, box[3], box[4])
    if key !== nothing
      src = image_source(key)
      if src !== nothing && src.raw != C_NULL
        draw_svg_image(ctx, src.raw, src.width, src.height, dx, dy, dw, dh; alpha=c.plan_stale ? UInt8(140) : UInt8(255))
      else
        draw_fallback_plan(ctx, c, res)
      end
    else
      draw_fallback_plan(ctx, c, res)
    end

    hover_active = (window_of(c) === nothing || ishovered(c))

    # Hover highlight
    if hover_active && c.drag === nothing && c.hover_item !== nothing
      draw_element_overlay(ctx, c, c.hover_item[1], c.hover_item[2]; selected=false)
    end

    # Selection highlight + resize handles
    if c.selected_kind !== nothing && !isempty(c.selected_id)
      if c.selected_kind === :room
        rm = selected_room(c)
        if rm !== nothing
          draw_element_overlay(ctx, c, :room, rm; selected=true)
          for h in room_handles(rm, c.source)
            hx, hy = plan_to_screen(c, h.x, h.y)
            hot = (hover_active && c.hover_handle !== nothing && c.hover_handle.edge === h.edge && c.hover_handle.room_id == h.room_id) ||
                  (c.drag !== nothing && c.drag.edge === h.edge)
            draw_circle(ctx, hx, hy, HANDLE_RADIUS_PX;
                        fill=hot ? pal.accent : colorant"white",
                        stroke=pal.accent,
                        wide=1.75)
          end
        end
      elseif c.selected_kind in (:window, :door, :opening)
        for o in res.openings
          o.id == c.selected_id && (draw_element_overlay(ctx, c, c.selected_kind, o; selected=true); break)
        end
      elseif c.selected_kind === :furniture
        for f in res.furniture
          f.id == c.selected_id && (draw_element_overlay(ctx, c, :furniture, f; selected=true); break)
        end
      elseif c.selected_kind === :wall
        for w in res.walls
          w.id == c.selected_id && (draw_element_overlay(ctx, c, :wall, w; selected=true); break)
        end
      end
    end

    # Active rubber-band drag preview + snapped dimension badge
    if c.drag !== nothing
      d = c.drag
      bx, by, bw, bh = d.preview_box
      x1, y1 = plan_to_screen(c, bx, by)
      x2, y2 = plan_to_screen(c, bx + bw, by + bh)
      draw_round_rect(ctx, x1, y1, x2 - x1, y2 - y1, 2.0;
                      fill=RGBA(pal.accent, 0.14),
                      stroke=pal.accent,
                      wide=2.0,
                      dashed=true)
      draw_pill_badge(ctx, format_dim_human(d.current_mm), c.mouse_screen[1], c.mouse_screen[2], box;
                      bg=pal.accent, fg=colorant"white")
    elseif hover_active && c.hover_item !== nothing
      badge = hover_badge_text(c.hover_item[1], c.hover_item[2])
      draw_pill_badge(ctx, badge, c.mouse_screen[1], c.mouse_screen[2], box)
    end
  end
  nothing
end

const CURSORS_REGISTERED = Ref(false)

ensure_arch_cursors!() = begin
  CURSORS_REGISTERED[] && return nothing
  mod = parentmodule(cursor)
  (isdefined(mod, :cursor_shapes) && isdefined(mod, :GLFW)) || return nothing
  shapes = getfield(mod, :cursor_shapes)
  glfw = getfield(mod, :GLFW)
  if !haskey(shapes, :ew)
    if isdefined(glfw, :RESIZE_EW_CURSOR)
      shapes[:ew] = getfield(glfw, :RESIZE_EW_CURSOR)
    elseif isdefined(glfw, :HRESIZE_CURSOR)
      shapes[:ew] = getfield(glfw, :HRESIZE_CURSOR)
    end
  end
  if !haskey(shapes, :ns)
    if isdefined(glfw, :RESIZE_NS_CURSOR)
      shapes[:ns] = getfield(glfw, :RESIZE_NS_CURSOR)
    elseif isdefined(glfw, :VRESIZE_CURSOR)
      shapes[:ns] = getfield(glfw, :VRESIZE_CURSOR)
    end
  end
  grab_shape = isdefined(glfw, :HAND_CURSOR) ? getfield(glfw, :HAND_CURSOR) :
               isdefined(glfw, :ARROW_CURSOR) ? getfield(glfw, :ARROW_CURSOR) : nothing
  if grab_shape !== nothing
    haskey(shapes, :grab) || (shapes[:grab] = grab_shape)
    haskey(shapes, :grabbing) || (shapes[:grabbing] = grab_shape)
  end
  CURSORS_REGISTERED[] = true
  nothing
end

cursor(c::ArchCanvas) = begin
  ensure_arch_cursors!()
  c.drag !== nothing && return (c.drag.axis === :w ? :ew : :ns)
  c.panning !== nothing && return :grabbing
  h = c.hover_handle
  if h === nothing
    w = window_of(c)
    if w !== nothing
      h = hit_handle(c, px_val(w.mouse[1]), px_val(w.mouse[2]))
    end
  end
  h !== nothing && return (h.axis === :w ? :ew : :ns)
  c.hover_item !== nothing && return :hand
  w = window_of(c)
  (w !== nothing && Keys.space in w.keys) && return :grab
  :arrow
end

onkey(c::ArchCanvas, ev::KeyPress{Keys.mouse_left}) = begin
  focus(c)
  sx, sy = px_val(ev.window.mouse[1]), px_val(ev.window.mouse[2])
  pointer_down!(c, sx, sy)
  handled
end

onkey(c::ArchCanvas, ev::KeyRelease{Keys.mouse_left}) = begin
  fine = Keys.shft in ev.window.keys
  pointer_up!(c; fine=fine)
  handled
end

onmouse(c::ArchCanvas, ev::MouseMove) = begin
  sx, sy = px_val(ev.position[1]), px_val(ev.position[2])
  left_held = Keys.mouse_left in ev.window.keys
  fine = Keys.shft in ev.window.keys
  pointer_move!(c, sx, sy; left_held=left_held, fine=fine) ? handled : nothing
end

onscroll(c::ArchCanvas, ev::MouseScroll) = begin
  w = ev.window
  cmd = Keys.cmd in w.keys
  dx, dy = px_val(ev.delta[1]), px_val(ev.delta[2])
  if cmd
    zoom_at!(c, exp(dy / 10.0), px_val(w.mouse[1]), px_val(w.mouse[2]))
    return handled
  end
  # In inline Markdown block mode, let plain wheel scroll the parent page cleanly
  (c.block_mode && !c.full) && return nothing
  c.pan_x += 30.0 * dx
  c.pan_y += 30.0 * dy
  c.fit = false
  handled
end

onpinch(c::ArchCanvas, ev::Pinch) = begin
  w = ev.window
  zoom_at!(c, ev.scale, px_val(w.mouse[1]), px_val(w.mouse[2]))
  handled
end

export svg_cache_dir, SVG_BUCKETS, MAX_SVG_CACHE, HANDLE_HIT_PX, RoomHandle, EdgeDrag, ArchCanvas,
       bucket_side, ensure_svg_file!, svg_image_key, set_canvas_result!, effective_view_box, fit_transform,
       canvas_transform, plan_to_screen, screen_to_plan, fit_view!, zoom_at!,
       room_handles, hit_handle, hit_element, format_dim_human, humanize_name, hover_badge_text,
       begin_drag!, update_drag!, finish_drag!, pointer_down!, pointer_move!, pointer_up!
