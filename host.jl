@use "github.com/jkroso/UI.jl" Text WrapMode px image_source forget_image! width height GrowType
@use "github.com/jkroso/UI.jl/Interface/objc" libobjc cls sel msg nsstring jstring with_pool
@use "github.com/jkroso/MiniFB.jl" Keys
@use Skia
@use Colors: @colorant_str, RGBA

const LADDER = Ref{Any}(nothing)

set_ladder!(L) = (LADDER[] = L)
has_ladder() = LADDER[] !== nothing
ladder() = (L = LADDER[]; L === nothing ? error("ArchLang.lad not started with Ladder") : L)

# Also compatible with Ladder's ext_cache `host.jl` loader (`host.ladder[] = _LADDER`)
Base.getindex(::typeof(ladder)) = LADDER[]
Base.setindex!(::typeof(ladder), L) = set_ladder!(L)

const FALLBACK_PALETTE = (
  bg = colorant"rgb(255,255,255)",
  ink = colorant"rgb(36,36,36)",
  dim = colorant"rgb(120,120,120)",
  faint = colorant"rgb(178,178,178)",
  marker = colorant"rgb(140,140,140)",
  line = colorant"rgb(224,224,224)",
  chip = colorant"rgb(243,243,243)",
  chip_line = colorant"rgb(226,226,226)",
  block = colorant"rgb(246,246,246)",
  head = colorant"rgb(244,244,244)",
  stripe = colorant"rgb(250,250,250)",
  accent = colorant"rgb(22,100,210)",
  select = RGBA(0.26, 0.52, 0.96, 0.28),
  panel = colorant"rgb(246,246,246)",
  hover = colorant"rgb(236,236,236)",
  active = colorant"rgb(226,226,226)",
  float = colorant"rgb(255,255,255)",
  shade = RGBA(0, 0, 0, 0.16),
  added = colorant"rgb(40,128,56)",
  removed = colorant"rgb(186,52,40)",
)

const DEFAULT_SANS = isfile("/System/Library/Fonts/SFNS.ttf") ? ".SF NS" : "Helvetica"
const DEFAULT_MONO = isfile("/System/Library/Fonts/SFNSMono.ttf") ? ".SF NS Mono" : "Menlo"

palette() = has_ladder() ? ladder().colours : FALLBACK_PALETTE
dark_theme() = has_ladder() ? Bool(ladder().dark_page()) : false
surface_back() = has_ladder() ? ladder().takeoff_back() : FALLBACK_PALETTE.bg
sans_font() = has_ladder() ? ladder().SANS : DEFAULT_SANS
mono_font() = has_ladder() ? ladder().codefont() : DEFAULT_MONO

ui_label(s, size=13px; color=palette().ink, weight="") =
  has_ladder() ?
    ladder().label(String(s), size; color=color, weight=weight) :
    Text(String(s), size=size, family=sans_font(), subfamily=weight, color=color, wrap=WrapMode.none)

host_editor(node) = begin
  has_ladder() || return nothing
  try ladder().editor(node) catch; nothing end
end

rasterize_svg(path::AbstractString, side::Integer) = begin
  (has_ladder() && isfile(path)) || return nothing
  try ladder().picture(String(path), Int(side)) catch; nothing end
end

forget_svg!(key::AbstractString) = begin
  isempty(key) && return nothing
  if has_ladder()
    L = ladder()
    if isdefined(L, :forget_picture)
      try L.forget_picture(String(key)) catch end
      return nothing
    end
  end
  try forget_image!(String(key)) catch end
  nothing
end

notify_news!(key, title::AbstractString, words::AbstractString=""; in_window=nothing) = begin
  has_ladder() || return nothing
  try ladder().news!(key, String(title), String(words); in_window=in_window) catch end
  nothing
end

notify_toast!(key, title::AbstractString, words::AbstractString=""; kind::Symbol=:error, in_window=nothing) = begin
  has_ladder() || return nothing
  try ladder().toast!(key, String(title), String(words); kind=kind, in_window=in_window) catch end
  nothing
end

"Open a macOS `NSSavePanel` with `default_name`; returns `nothing` in headless runs or on cancel."
choose_save_path(w, default_name::AbstractString; dir::AbstractString="") = begin
  (Sys.isapple() && w !== nothing && hasproperty(w, :glfw) && !isempty(w.glfw)) || return nothing
  path = try
    with_pool() do
      panel = msg(cls("NSSavePanel"), "savePanel")
      isempty(default_name) || msg(panel, "setNameFieldStringValue:", nsstring(String(default_name)))
      if !isempty(dir) && isdir(dir)
        msg(panel, "setDirectoryURL:", msg(cls("NSURL"), "fileURLWithPath:", nsstring(abspath(String(dir)))))
      end
      ccall((:objc_msgSend, libobjc), Int, (Ptr{Cvoid}, Ptr{Cvoid}), panel, sel("runModal")) == 1 || return nothing
      jstring(msg(msg(panel, "URL"), "path"))
    end
  catch
    nothing
  end
  if hasproperty(w, :keys) && (Keys.mouse_left in w.keys)
    w.keys ⊻= Keys.mouse_left
  end
  path
end

make_code_editor(owner, lines::Vector{String}; parent=owner) = begin
  has_ladder() || return nothing
  L = ladder()
  buf_lines = isempty(lines) ? [""] : copy(lines)
  buf = L.Buffer(lines=buf_lines, view=:code, lang="arch")
  L.small_editor(owner, buf; parent=parent)
end

sync_code_editor!(sub, host) = begin
  (has_ladder() && sub !== nothing && host !== nothing) || return sub
  L = ladder()
  L.follow_host!(sub, host)
  sub.numbers = true
  sub.wrap = false
  if hasproperty(sub, :scroll) && sub.scroll !== nothing
    sub.scroll.width = width(grow=GrowType.Grow)
    sub.scroll.height = height(grow=GrowType.Grow)
  end
  sub
end

next_buffer_version!(b) = begin
  if has_ladder()
    L = ladder()
    if isdefined(L, :stamp)
      return (b.version = (L.stamp[] += 1))
    end
  end
  b.version += 1
end

save_host_page!(node) = begin
  has_ladder() || return false
  host = host_editor(node)
  host === nothing && return false
  L = ladder()
  isdefined(L, :save_page!) || return false
  L.save_page!(host)
  true
end

is_window_command(cmd::Symbol) = begin
  if has_ladder()
    L = ladder()
    if isdefined(L, :command_kind)
      try L.command_kind(cmd) === :window && return true catch end
    end
  end
  cmd in (:close, :open, :open_project, :settings, :commands, :sidebar, :quit,
          :new_window, :new_tab, :print, :export, :find, :find_next, :find_last,
          :plain, :slides, :forward)
end

toggle_fullscreen!(v, on::Bool) = begin
  if has_ladder()
    L = ladder()
    if host_editor(v) !== nothing
      return L.full!(v, on)
    end
  end
  v.full = on
  nothing
end

"Encode a rasterized SVG key from `picture()` to PNG bytes at `out_path` via Skia."
export_png_fallback(svg_path::AbstractString, out_path::AbstractString; side::Integer=2400) = begin
  key = rasterize_svg(svg_path, side)
  key === nothing && error("PNG export requires @resvg/resvg-js or macOS SVG rasterization")
  try
    src = image_source(key)
    (src === nothing || src.raw == C_NULL) && error("Could not rasterize SVG for PNG export")
    data = Skia.sk_encode_png(C_NULL, src.raw, Int32(6))
    data == C_NULL && error("Skia failed to encode PNG")
    try
      len = Skia.sk_data_get_size(data)
      ptr = Ptr{UInt8}(Skia.sk_data_get_data(data))
      bytes = copy(unsafe_wrap(Array, ptr, Int(len)))
      mkpath(dirname(abspath(out_path)))
      write(out_path, bytes)
    finally
      Skia.sk_data_unref(data)
    end
  finally
    forget_svg!(key)
  end
  out_path
end

export LADDER, set_ladder!, has_ladder, ladder, FALLBACK_PALETTE,
       palette, dark_theme, surface_back, sans_font, mono_font, ui_label,
       host_editor, rasterize_svg, forget_svg!, notify_news!, notify_toast!, choose_save_path,
       make_code_editor, sync_code_editor!, next_buffer_version!, save_host_page!,
       is_window_command, toggle_fullscreen!, export_png_fallback
