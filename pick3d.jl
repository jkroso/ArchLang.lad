@use "github.com/jkroso/Prospects.jl" @def
@use "github.com/jkroso/MiniFB.jl" KeyRelease Keys onkey
@use "github.com/jkroso/UI.jl" Box SemanticUI GrowType width height px describe rect handled STLViewer
@use "./model" Box3D GlbData

const STL_EYE = 4f0
const STL_FIT = 0.48
const DOUBLE_CLICK_3D_SEC = 0.4

const BOX3D_PRIORITY = Dict{String,Int}(
  "window" => 1,
  "door" => 1,
  "opening" => 1,
  "furniture" => 2,
  "wall" => 3,
  "room" => 4,
)

coord_px(v::Real) = Float64(v)
coord_px(v) = Float64(convert(px, v).value)

box3d_volume(b::Box3D) =
  max(0.0, b.max[1] - b.min[1]) * max(0.0, b.max[2] - b.min[2]) * max(0.0, b.max[3] - b.min[3])

"Pick the highest-priority, smallest-volume `Box3D` containing `p_world` (with `tol` margin), returning `(kind, id)` or `nothing`."
pick_box3d(boxes::Vector{Box3D}, p_world::NTuple{3,Float64}; tol::Float64=0.045) = begin
  best = nothing
  best_prio = typemax(Int)
  best_vol = Inf
  x, y, z = p_world
  for b in boxes
    prio = get(BOX3D_PRIORITY, lowercase(b.kind), 0)
    prio == 0 && continue
    (b.min[1] - tol <= x <= b.max[1] + tol &&
     b.min[2] - tol <= y <= b.max[2] + tol &&
     b.min[3] - tol <= z <= b.max[3] + tol) || continue
    vol = box3d_volume(b)
    if prio < best_prio || (prio == best_prio && vol < best_vol)
      best = b
      best_prio = prio
      best_vol = vol
    end
  end
  best === nothing ? nothing : (Symbol(lowercase(best.kind)), best.id)
end

"Camera right, up, and near unit axes matching `STLViewer.sight`."
stl_sight(turn, tilt) = begin
  s, c = Float32.(sincosd(turn))
  st, ct = Float32.(sincosd(tilt))
  right = (c, -s, 0f0)
  back = (s, c, 0f0)
  up = (0f0, 0f0, 1f0)
  (right, ct .* up .+ st .* back, st .* up .- ct .* back)
end

"Unproject `mouse_pos` through `viewer`'s rendered depth buffer into normalized model coordinates, or `nothing` on empty background."
stl_depth_hit(viewer::STLViewer, mouse_pos)::Union{Nothing,NTuple{3,Float64}} = begin
  r = rect(viewer)
  area = (r === nothing || isempty(r.children)) ? nothing : r.children[1]
  area === nothing && return nothing
  aw = Float64(area.width.value)
  ah = Float64(area.height.value)
  (aw > 0.0 && ah > 0.0) || return nothing

  p = viewer.picture
  (p.of isa Tuple && length(p.of) >= 7) || return nothing
  p.of[2:5] == (viewer.turn, viewer.tilt, viewer.zoom, viewer.shift) || return nothing
  w = Int(p.of[end - 1])
  h = Int(p.of[end])
  (w > 0 && h > 0 && length(p.depth) == w * h) || return nothing

  at_x = coord_px(mouse_pos[1]) - Float64(area.left.value) - aw / 2.0
  at_y = coord_px(mouse_pos[2]) - Float64(area.top.value) - ah / 2.0
  col = floor(Int, (at_x / aw + 0.5) * w)
  row = floor(Int, (at_y / ah + 0.5) * h)
  (0 <= col < w && 0 <= row < h) || return nothing

  inv_d = p.depth[row * w + col + 1]
  inv_d > 0.0f0 || return nothing

  far = 1.0 / Float64(inv_d)
  focal_px = STL_FIT * min(aw, ah) * viewer.zoom * sqrt(STL_EYE^2 - 1)
  focal_px > 0.0 || return nothing
  k = far / focal_px
  right, up, near = stl_sight(viewer.turn, viewer.tilt)
  rx = (at_x - viewer.shift[1]) * k
  ry = (viewer.shift[2] - at_y) * k
  rz = Float64(STL_EYE) - far
  (
    Float64(right[1]) * rx + Float64(up[1]) * ry + Float64(near[1]) * rz,
    Float64(right[2]) * rx + Float64(up[2]) * ry + Float64(near[2]) * rz,
    Float64(right[3]) * rx + Float64(up[3]) * ry + Float64(near[3]) * rz,
  )
end

"Pick the 3D ArchLang object under `mouse_pos` in `viewer`, returning `(kind, id)` or `nothing`."
pick_3d_at(viewer::STLViewer, glb::Union{Nothing,GlbData}, mouse_pos)::Union{Nothing,Tuple{Symbol,String}} = begin
  (glb === nothing || isempty(glb.boxes)) && return nothing
  p_norm = stl_depth_hit(viewer, mouse_pos)
  p_norm === nothing && return nothing
  p_world = (
    p_norm[1] * glb.reach + glb.middle[1],
    p_norm[2] * glb.reach + glb.middle[2],
    p_norm[3] * glb.reach + glb.middle[3],
  )
  pick_box3d(glb.boxes, p_world)
end

@def mutable struct Arch3DStage <: SemanticUI
  viewer::STLViewer = STLViewer(fill=true, foot=false)
  of::Any = nothing
  on_pick::Any = nothing
  last_click_t::Float64 = 0.0
end

describe(s::Arch3DStage) = Box(width(grow=GrowType.Grow), height(grow=GrowType.Grow), s.viewer)

onkey(s::Arch3DStage, ev::KeyRelease{Keys.mouse_left}) = begin
  clicked = s.viewer.clicked
  clicked > 0.0 || return nothing
  if s.last_click_t > 0.0 && (clicked - s.last_click_t) < DOUBLE_CLICK_3D_SEC
    s.last_click_t = clicked
    return handled
  end
  s.last_click_t = clicked
  glb = (s.of !== nothing && hasproperty(s.of, :glb_data)) ? s.of.glb_data : nothing
  hit = pick_3d_at(s.viewer, glb, ev.window.mouse)
  if hit !== nothing
    s.on_pick !== nothing && s.on_pick(hit)
  else
    p = s.viewer.picture
    fresh_depth = p.of isa Tuple && length(p.of) >= 5 &&
                  p.of[2:5] == (s.viewer.turn, s.viewer.tilt, s.viewer.zoom, s.viewer.shift)
    fresh_depth && s.on_pick !== nothing && s.on_pick(nothing)
  end
  handled
end

export BOX3D_PRIORITY, Arch3DStage, pick_box3d, stl_sight, stl_depth_hit, pick_3d_at
