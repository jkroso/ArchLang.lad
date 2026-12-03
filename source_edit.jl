@use Unicode
@use "./model" RoomInfo

const DIM_RE = r"^(\d+(?:\.\d+)?)(mm|cm|m)?$"i
const SIZE_EXPR_RE = r"^\s*(?:size\s+)?(\d+(?:\.\d+)?(?:mm|cm|m)?)\s*[xX]\s*(\d+(?:\.\d+)?(?:mm|cm|m)?)\s*$"i
const SIZE_CLAUSE_RE = r"(?<![A-Za-z0-9_-])size\s+(\d+(?:\.\d+)?(?:mm|cm|m)?)\s*[xX]\s*(\d+(?:\.\d+)?(?:mm|cm|m)?)(?=$|[\s,}])"i

"Parse a literal ArchLang dimension (`4500`, `4500mm`, `450cm`, `4.5m`) into `(mm, unit)` or `nothing`."
parse_dim_mm(text::AbstractString) = begin
  m = match(DIM_RE, strip(text))
  m === nothing && return nothing
  val = tryparse(Float64, m.captures[1])
  val === nothing && return nothing
  unit = m.captures[2] === nothing ? "" : lowercase(String(m.captures[2]))
  mult = unit == "m" ? 1000.0 : unit == "cm" ? 10.0 : 1.0
  mm = val * mult
  isfinite(mm) ? (mm, unit) : nothing
end

"Format `mm` back into `unit` (`\"\"`, `\"mm\"`, `\"cm\"`, or `\"m\"`) without trailing `.0`."
format_dim(mm::Real, unit::AbstractString) = begin
  u = lowercase(strip(unit))
  millis = round(Int, Float64(mm))
  sign = millis < 0 ? "-" : ""
  mag = abs(millis)
  if u == ""
    "$(sign)$(mag)"
  elseif u == "mm"
    "$(sign)$(mag)mm"
  elseif u == "cm"
    whole, frac = divrem(mag, 10)
    frac == 0 ? "$(sign)$(whole)cm" : "$(sign)$(whole).$(frac)cm"
  elseif u == "m"
    whole, frac = divrem(mag, 1000)
    frac == 0 ? "$(sign)$(whole)m" : "$(sign)$(whole).$(rstrip(lpad(string(frac), 3, '0'), '0'))m"
  else
    "$(sign)$(mag)"
  end
end

"Snap a millimetre dimension to 100mm (or 10mm when `fine=true`) and clamp to `[min_mm, max_mm]`."
snap_mm(mm::Real; fine::Bool=false, min_mm::Real=600.0, max_mm::Real=100_000.0) = begin
  step = fine ? 10.0 : 100.0
  snapped = round(Float64(mm) / step, RoundNearestTiesAway) * step
  clamp(snapped, Float64(min_mm), Float64(max_mm))
end

valid_utf8_span(src::String, start0::Int, end0::Int) = begin
  n = ncodeunits(src)
  0 <= start0 < end0 <= n || return false
  isvalid(src, start0 + 1) && (end0 == n || isvalid(src, end0 + 1))
end

line_byte_span(src::String, target_line::Int) = begin
  target_line < 1 && return nothing
  bytes = codeunits(src)
  n = length(bytes)
  line = 1
  start0 = 0
  i = 1
  while i <= n
    if bytes[i] == UInt8('\n')
      if line == target_line
        end0 = (i > 1 && bytes[i - 1] == UInt8('\r')) ? i - 2 : i - 1
        return (start0, end0)
      end
      line += 1
      start0 = i
    end
    i += 1
  end
  line == target_line || return nothing
  end0 = (n > 0 && bytes[n] == UInt8('\r')) ? n - 1 : n
  (start0, end0)
end

# Replace string interiors, `#` comments, and non-ASCII bytes with spaces, keeping 1:1 byte offsets.
mask_non_code(bytes::AbstractVector{UInt8}) = begin
  out = Vector{UInt8}(bytes)
  n = length(out)
  i = 1
  in_str = false
  while i <= n
    b = out[i]
    if in_str
      if b == UInt8('\\') && i < n
        out[i] = UInt8(' ')
        out[i + 1] = UInt8(' ')
        i += 2
        continue
      end
      b == UInt8('"') && (in_str = false)
      out[i] = UInt8(' ')
    elseif b == UInt8('"')
      in_str = true
      out[i] = UInt8(' ')
    elseif b == UInt8('#')
      while i <= n && out[i] != UInt8('\n')
        out[i] = UInt8(' ')
        i += 1
      end
      continue
    elseif b >= 0x80
      out[i] = UInt8(' ')
    end
    i += 1
  end
  String(out)
end

build_size_match(m::RegexMatch, base_offset::Int) = begin
  w_str = m.captures[1]
  h_str = m.captures[2]
  wp = parse_dim_mm(w_str)
  hp = parse_dim_mm(h_str)
  (wp === nothing || hp === nothing) && return nothing
  w_start = base_offset + m.offsets[1] - 1
  w_end = w_start + ncodeunits(w_str)
  h_start = base_offset + m.offsets[2] - 1
  h_end = h_start + ncodeunits(h_str)
  (w = (w_start, w_end, wp[1], wp[2]), h = (h_start, h_end, hp[1], hp[2]))
end

parse_size_slice(slice::AbstractString, base_offset::Int) = begin
  m = match(SIZE_EXPR_RE, slice)
  m === nothing ? nothing : build_size_match(m, base_offset)
end

find_size_in_region(src::String, region_start::Int, region_end::Int) = begin
  region_start < region_end || return nothing
  masked = mask_non_code(@view codeunits(src)[region_start+1:region_end])
  m = match(SIZE_CLAUSE_RE, masked)
  m === nothing && return nothing
  after = m.offset + ncodeunits(m.match)
  tail = after <= ncodeunits(masked) ? SubString(masked, after) : ""
  occursin(r"^\s*[+\-*/%]", tail) && return nothing
  build_size_match(m, region_start)
end

locate_room_size(source::AbstractString, room::RoomInfo) = begin
  src = String(source)
  if room.size_span_start != 0 || room.size_span_end != 0
    valid_utf8_span(src, room.size_span_start, room.size_span_end) || return nothing
    slice = String(codeunits(src)[room.size_span_start+1:room.size_span_end])
    return parse_size_slice(slice, room.size_span_start)
  elseif room.span_start != 0 || room.span_end != 0
    valid_utf8_span(src, room.span_start, room.span_end) || return nothing
    return find_size_in_region(src, room.span_start, room.span_end)
  elseif room.line > 0
    sp = line_byte_span(src, room.line)
    sp === nothing && return nothing
    return find_size_in_region(src, sp[1], sp[2])
  end
  nothing
end

"True iff `room` has a literal, editable `size <w>x<h>` expression in `source`."
can_resize_room(source::AbstractString, room::RoomInfo) = locate_room_size(source, room) !== nothing

"Surgically rewrite only `:w` or `:h` in `room`'s `size` clause, preserving units, spacing, and UTF-8 text."
rewrite_room_dimension(source::AbstractString, room::RoomInfo, axis::Symbol, new_mm::Real; fine::Bool=false) = begin
  (axis === :w || axis === :h) || return nothing
  isfinite(Float64(new_mm)) || return nothing
  src = String(source)
  loc = locate_room_size(src, room)
  loc === nothing && return nothing
  target_start, target_end, _, unit = axis === :w ? loc.w : loc.h
  replacement = format_dim(snap_mm(new_mm; fine=fine), unit)
  bytes = codeunits(src)
  io = IOBuffer()
  target_start > 0 && write(io, @view bytes[1:target_start])
  write(io, replacement)
  target_end < length(bytes) && write(io, @view bytes[target_end+1:end])
  String(take!(io))
end

"Convert a room name or id into an ASCII identifier safe for Ladder sheets and sums."
slugify_room(name::AbstractString) = begin
  s = lowercase(String(name))
  for (from, to) in ("ß" => "ss", "æ" => "ae", "œ" => "oe", "ø" => "o", "ł" => "l", "đ" => "d", "þ" => "th")
    s = replace(s, from => to)
  end
  s = Unicode.normalize(s; decompose=true, stripmark=true)
  io = IOBuffer()
  prev_sep = true
  for c in s
    if ('a' <= c <= 'z') || ('0' <= c <= '9')
      write(io, c)
      prev_sep = false
    elseif !prev_sep
      write(io, '_')
      prev_sep = true
    end
  end
  slug = String(rstrip(String(take!(io)), '_'))
  isempty(slug) && return "room"
  isdigit(slug[1]) ? "r_" * slug : slug
end

escape_plan_title(title::AbstractString) = begin
  cleaned = strip(replace(String(title), r"[\r\n]+" => " "))
  isempty(cleaned) && (cleaned = "Studio")
  replace(cleaned, "\\" => "\\\\", "\"" => "\\\"")
end

"Return a clean multi-room ArchLang starter plan that compiles with zero errors and zero warnings."
starter_plan(title::AbstractString="Studio") = """
# ArchLang floor plan
plan "$(escape_plan_title(title))" {
  room id=living at (0, 0) size 4600x4000 label "Living"
  room id=kitchen right-of living size 3200x2200 label "Kitchen"
  room id=bath below kitchen align left size 3200x1800 label "Bath"
  walls from rooms exterior 200 partition 100
  door on living.bottom at center width 900 swing inward
  opening between living and kitchen at center width 1400
  door between living and bath at center width 800
  window on living.top at center width 1800
  window on kitchen.top at center width 1200
  furniture sofa in living anchor left flush size 900x2000 rotate 270
  furniture counter in kitchen anchor right flush size 600x1400 rotate 90
  furniture kitchen_sink in kitchen anchor top flush size 600x500
  furniture stove in kitchen anchor bottom flush size 600x600 rotate 180
  furniture shower in bath anchor top-right flush size 900x900
  furniture toilet in bath anchor bottom flush size 400x650 rotate 180
  furniture sink in bath anchor top flush size 550x450
}
"""

export parse_dim_mm, format_dim, snap_mm, can_resize_room, rewrite_room_dimension,
       slugify_room, starter_plan
