@use Unicode
@use "./model" RoomInfo FurnitureInfo

const DIM_RE = r"^(\d+(?:\.\d+)?)(mm|cm|m)?$"i
const SIZE_EXPR_RE = r"^\s*(?:size\s+)?(\d+(?:\.\d+)?(?:mm|cm|m)?)\s*[xX]\s*(\d+(?:\.\d+)?(?:mm|cm|m)?)\s*$"i
const SIZE_CLAUSE_RE = r"(?<![A-Za-z0-9_-])size\s+(\d+(?:\.\d+)?(?:mm|cm|m)?)\s*[xX]\s*(\d+(?:\.\d+)?(?:mm|cm|m)?)(?=$|[\s,}])"i
const WINDOW_KINDS = ("fixed", "casement", "tilt", "tilt_turn", "sliding")
const DOOR_KINDS = ("hinged", "sliding", "barn", "bifold", "pocket", "garage", "double", "glazed_sliding")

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

splice_bytes(src::String, start0::Int, end0::Int, replacement::AbstractString) = begin
  bytes = codeunits(src)
  io = IOBuffer()
  start0 > 0 && write(io, @view bytes[1:start0])
  write(io, replacement)
  end0 < length(bytes) && write(io, @view bytes[end0+1:end])
  String(take!(io))
end

locate_size_span(source::AbstractString, size_start::Int, size_end::Int, span_start::Int, span_end::Int, line::Int) = begin
  src = String(source)
  if size_start != 0 || size_end != 0
    valid_utf8_span(src, size_start, size_end) || return nothing
    slice = String(codeunits(src)[size_start+1:size_end])
    return parse_size_slice(slice, size_start)
  elseif span_start != 0 || span_end != 0
    valid_utf8_span(src, span_start, span_end) || return nothing
    return find_size_in_region(src, span_start, span_end)
  elseif line > 0
    sp = line_byte_span(src, line)
    sp === nothing && return nothing
    return find_size_in_region(src, sp[1], sp[2])
  end
  nothing
end

locate_room_size(source::AbstractString, room::RoomInfo) =
  locate_size_span(source, room.size_span_start, room.size_span_end, room.span_start, room.span_end, room.line)

locate_furniture_size(source::AbstractString, furn::FurnitureInfo) =
  locate_size_span(source, furn.size_span_start, furn.size_span_end, furn.span_start, furn.span_end, furn.line)

"True iff `room` has a literal, editable `size <w>x<h>` expression in `source`."
can_resize_room(source::AbstractString, room::RoomInfo) = locate_room_size(source, room) !== nothing

"True iff `furn` has a literal, editable `size <w>x<h>` expression in `source`."
can_resize_furniture(source::AbstractString, furn::FurnitureInfo) = locate_furniture_size(source, furn) !== nothing

rewrite_size_dimension(src::String, loc, axis::Symbol, new_mm::Real; fine::Bool=false, min_mm::Real=600.0) = begin
  (axis === :w || axis === :h) || return nothing
  isfinite(Float64(new_mm)) || return nothing
  loc === nothing && return nothing
  target_start, target_end, _, unit = axis === :w ? loc.w : loc.h
  replacement = format_dim(snap_mm(new_mm; fine=fine, min_mm=min_mm), unit)
  splice_bytes(src, target_start, target_end, replacement)
end

"Surgically rewrite only `:w` or `:h` in `room`'s `size` clause, preserving units, spacing, and UTF-8 text."
rewrite_room_dimension(source::AbstractString, room::RoomInfo, axis::Symbol, new_mm::Real; fine::Bool=false) = begin
  src = String(source)
  rewrite_size_dimension(src, locate_room_size(src, room), axis, new_mm; fine=fine, min_mm=600.0)
end

"Surgically rewrite only `:w` or `:h` in `furn`'s `size` clause, preserving units, spacing, and UTF-8 text."
rewrite_furniture_dimension(source::AbstractString, furn::FurnitureInfo, axis::Symbol, new_mm::Real; fine::Bool=false, min_mm::Real=100.0) = begin
  src = String(source)
  rewrite_size_dimension(src, locate_furniture_size(src, furn), axis, new_mm; fine=fine, min_mm=min_mm)
end

regex_escape(s::AbstractString) = replace(String(s), r"([\\^$.|?*+()\[\]{}])" => s"\\\1")

# Return 0-based UTF-8 byte end of a statement's clause header (before `{`, `#` comment,
# or `between`/`around` on explicit `wall` statements), with trailing whitespace trimmed.
statement_header_end(bytes::AbstractVector{UInt8}, start0::Int, end0::Int) = begin
  stop = end0
  in_str = false
  i = start0 + 1
  while i <= end0
    b = bytes[i]
    if in_str
      if b == UInt8('\\') && i < end0
        i += 2
        continue
      end
      b == UInt8('"') && (in_str = false)
    elseif b == UInt8('"')
      in_str = true
    elseif b == UInt8('#') || b == UInt8('{')
      stop = i - 1
      break
    end
    i += 1
  end
  masked = mask_non_code(@view bytes[start0+1:stop])
  if occursin(r"^\s*wall(?=\s)", masked)
    m = match(r"(?<![A-Za-z0-9_=-])(?:between|around)(?=$|[\s\[])", masked)
    m !== nothing && (stop = start0 + m.offset - 1)
  end
  while stop > start0 && bytes[stop] in (UInt8(' '), UInt8('\t'), UInt8('\r'), UInt8('\n'))
    stop -= 1
  end
  stop
end

clause_value_pattern(key::AbstractString) =
  key == "swing" ? "(?:into\\s+[A-Za-z_][A-Za-z0-9_.-]*|[^\\s,{}]+)" :
  key == "hinge" ? "(?:near\\s+(?:start|end)|[^\\s,{}]+)" :
  "[^\\s,{}]+"

match_clause(masked::String, key::AbstractString; has_value::Bool=true) = begin
  ek = regex_escape(key)
  re = has_value ?
    Regex("(?<![A-Za-z0-9_=-])" * ek * "\\s+(" * clause_value_pattern(key) * ")(?=\$|[\\s,{}])") :
    Regex("(?<![A-Za-z0-9_=-])" * ek * "(?=\$|[\\s,{}])")
  match(re, masked)
end

remove_token_range(src::String, region_start::Int, region_end::Int, tok_start::Int, tok_end::Int) = begin
  bytes = codeunits(src)
  del_start = tok_start
  del_end = tok_end
  if del_start > region_start && bytes[del_start] == UInt8(' ')
    del_start -= 1
  elseif del_end < region_end && bytes[del_end+1] == UInt8(' ')
    del_end += 1
  end
  splice_bytes(src, del_start, del_end, "")
end

"""
Replace `<clause_key> <val>` inside `[span_start, span_end)` with `new_value`,
or insert ` <clause_key> <new_value>` cleanly before any `{` block or trailing `#` comment.
"""
set_clause_value(source::AbstractString, span_start::Int, span_end::Int, clause_key::AbstractString, new_value::AbstractString) = begin
  src = String(source)
  valid_utf8_span(src, span_start, span_end) || return nothing
  key = strip(String(clause_key))
  val = strip(String(new_value))
  (isempty(key) || isempty(val)) && return nothing
  bytes = codeunits(src)
  hdr_end = statement_header_end(bytes, span_start, span_end)
  masked = mask_non_code(@view bytes[span_start+1:hdr_end])
  m = match_clause(masked, key; has_value=true)
  updated = if m !== nothing
    val_start = span_start + m.offsets[1] - 1
    val_end = val_start + ncodeunits(m.captures[1])
    splice_bytes(src, val_start, val_end, val)
  elseif key == "anchor" && (mc = match_clause(masked, "centered"; has_value=false)) !== nothing
    c_start = span_start + mc.offset - 1
    c_end = c_start + ncodeunits(mc.match)
    splice_bytes(src, c_start, c_end, "anchor " * val)
  elseif key == "height" && occursin(r"^\s*wall(?=\s)", masked) && (ms = match_clause(masked, "status"; has_value=true)) !== nothing
    # Explicit `wall` requires `height <mm>` before `status <existing|demolish|new>`.
    s_start = span_start + ms.offset - 1
    splice_bytes(src, s_start, s_start, "height " * val * " ")
  else
    splice_bytes(src, hdr_end, hdr_end, " " * key * " " * val)
  end
  if key == "anchor" && lowercase(val) == "center"
    delta = ncodeunits(updated) - ncodeunits(src)
    cleaned = remove_clause(updated, span_start, span_end + delta, "flush"; has_value=false)
    cleaned !== nothing && (updated = cleaned)
  end
  updated
end

"""
Remove `<clause_key> <val>` (or bare `<clause_key>` when `has_value=false`)
from `[span_start, span_end)` without leaving double spaces.
"""
remove_clause(source::AbstractString, span_start::Int, span_end::Int, clause_key::AbstractString; has_value::Bool=true) = begin
  src = String(source)
  valid_utf8_span(src, span_start, span_end) || return nothing
  key = strip(String(clause_key))
  isempty(key) && return nothing
  bytes = codeunits(src)
  hdr_end = statement_header_end(bytes, span_start, span_end)
  masked = mask_non_code(@view bytes[span_start+1:hdr_end])
  m = match_clause(masked, key; has_value=has_value)
  m === nothing && return src
  tok_start = span_start + m.offset - 1
  tok_end = tok_start + ncodeunits(m.match)
  remove_token_range(src, span_start, hdr_end, tok_start, tok_end)
end

"""
Ensure bare flag keyword (`flush`, `mirror`, …) is present (`on=true`) or removed (`on=false`)
inside `[span_start, span_end)`. For `flush`, inserts immediately after `anchor <a>`.
"""
set_statement_flag(source::AbstractString, span_start::Int, span_end::Int, flag::AbstractString, on::Bool) = begin
  src = String(source)
  valid_utf8_span(src, span_start, span_end) || return nothing
  f = strip(String(flag))
  isempty(f) && return nothing
  on || return remove_clause(src, span_start, span_end, f; has_value=false)
  bytes = codeunits(src)
  hdr_end = statement_header_end(bytes, span_start, span_end)
  masked = mask_non_code(@view bytes[span_start+1:hdr_end])
  match_clause(masked, f; has_value=false) !== nothing && return src
  if f == "flush"
    ma = match_clause(masked, "anchor"; has_value=true)
    (ma === nothing || lowercase(String(ma.captures[1])) == "center") && return nothing
    ins = span_start + ma.offset - 1 + ncodeunits(ma.match)
    return splice_bytes(src, ins, ins, " flush")
  end
  splice_bytes(src, hdr_end, hdr_end, " " * f)
end

incompatible_opening_clauses(kw::String, nk::String) = begin
  if kw == "window"
    (nk == "casement" || nk == "tilt_turn") ? () : ("hinge",)
  elseif nk == "" || nk == "hinged"
    ("slide", "open")
  elseif nk in ("sliding", "pocket", "glazed_sliding")
    ("hinge", "swing")
  elseif nk in ("barn", "bifold")
    ("hinge",)
  elseif nk == "double"
    ("hinge", "slide", "open")
  elseif nk == "garage"
    ("hinge", "swing", "slide", "open")
  else
    ()
  end
end

"""
Insert, replace, or remove the kind token right after `window` or `door` (and optional `id=...`),
and drop clauses incompatible with `new_kind` so the result compiles cleanly.
"""
set_opening_kind(source::AbstractString, span_start::Int, span_end::Int, stmt_kw::AbstractString, new_kind::AbstractString) = begin
  src = String(source)
  valid_utf8_span(src, span_start, span_end) || return nothing
  kw = lowercase(strip(String(stmt_kw)))
  kinds = kw == "window" ? WINDOW_KINDS : kw == "door" ? DOOR_KINDS : return nothing
  nk = lowercase(strip(String(new_kind)))
  (isempty(nk) || nk in kinds) || return nothing
  emit_kind = (kw == "door" && nk == "hinged") || (kw == "window" && nk == "fixed") ? "" : nk

  stmt = String(codeunits(src)[span_start+1:span_end])
  hdr_end = statement_header_end(codeunits(stmt), 0, ncodeunits(stmt))
  masked = mask_non_code(@view codeunits(stmt)[1:hdr_end])
  kw_re = Regex("^\\s*" * kw * "(?=[\\s])")
  mk = match(kw_re, masked)
  mk === nothing && return nothing
  after_kw = mk.offset - 1 + ncodeunits(mk.match)

  # Check leading header tokens immediately after `window`/`door`: optional `id=...` and/or kind word.
  alt = join(kinds, "|")
  lead = SubString(masked, after_kw + 1)
  id_then_kind = match(Regex("^\\s+id=[^\\s]+\\s+(" * alt * ")(?=\$|[\\s])"), lead)
  kind_only = match(Regex("^\\s+(" * alt * ")(?=\$|[\\s])"), lead)
  id_only = match(r"^\s+id=[^\s]+(?=$|[\s])", lead)

  if id_then_kind !== nothing
    k_start = after_kw + id_then_kind.offsets[1] - 1
    k_end = k_start + ncodeunits(id_then_kind.captures[1])
    stmt = isempty(emit_kind) ?
      remove_token_range(stmt, 0, hdr_end, k_start, k_end) :
      splice_bytes(stmt, k_start, k_end, emit_kind)
  elseif kind_only !== nothing
    k_start = after_kw + kind_only.offsets[1] - 1
    k_end = k_start + ncodeunits(kind_only.captures[1])
    stmt = isempty(emit_kind) ?
      remove_token_range(stmt, 0, hdr_end, k_start, k_end) :
      splice_bytes(stmt, k_start, k_end, emit_kind)
  elseif !isempty(emit_kind)
    ins = id_only !== nothing ? after_kw + id_only.offset - 1 + ncodeunits(id_only.match) : after_kw
    stmt = splice_bytes(stmt, ins, ins, " " * emit_kind)
  end

  for clause in incompatible_opening_clauses(kw, nk)
    next_stmt = remove_clause(stmt, 0, ncodeunits(stmt), clause; has_value=true)
    next_stmt !== nothing && (stmt = next_stmt)
  end

  splice_bytes(src, span_start, span_end, stmt)
end

set_door_kind(source::AbstractString, span_start::Int, span_end::Int, new_kind::AbstractString) =
  set_opening_kind(source, span_start, span_end, "door", new_kind)

set_window_kind(source::AbstractString, span_start::Int, span_end::Int, new_kind::AbstractString) =
  set_opening_kind(source, span_start, span_end, "window", new_kind)

escape_arch_string(text::AbstractString) =
  replace(replace(String(text), r"[\r\n]+" => " "), "\\" => "\\\\", "\"" => "\\\"")

"Replace `label \"...\"` inside `room`'s statement span (escaping `\\` and `\"`), or append it if absent."
set_room_label(source::AbstractString, room::RoomInfo, new_label::AbstractString) = begin
  src = String(source)
  s0, e0 = if room.span_start != 0 || room.span_end != 0
    valid_utf8_span(src, room.span_start, room.span_end) || return nothing
    (room.span_start, room.span_end)
  elseif room.line > 0
    sp = line_byte_span(src, room.line)
    sp === nothing && return nothing
    sp
  else
    return nothing
  end
  escaped = escape_arch_string(new_label)
  quoted = "\"" * escaped * "\""
  bytes = codeunits(src)
  hdr_end = statement_header_end(bytes, s0, e0)
  masked = mask_non_code(@view bytes[s0+1:hdr_end])
  ml = match_clause(masked, "label"; has_value=false)
  if ml !== nothing
    i = s0 + ml.offset - 1 + ncodeunits(ml.match) + 1
    while i <= hdr_end && bytes[i] in (UInt8(' '), UInt8('\t'))
      i += 1
    end
    if i <= hdr_end && bytes[i] == UInt8('"')
      q_start = i - 1
      i += 1
      while i <= hdr_end
        b = bytes[i]
        if b == UInt8('\\') && i < hdr_end
          i += 2
          continue
        elseif b == UInt8('"')
          return splice_bytes(src, q_start, i, quoted)
        end
        i += 1
      end
      return nothing
    end
  end
  splice_bytes(src, hdr_end, hdr_end, " label " * quoted)
end

"Delete the statement at `[span_start, span_end)`, removing the entire line when standalone."
delete_statement(source::AbstractString, span_start::Int, span_end::Int) = begin
  src = String(source)
  valid_utf8_span(src, span_start, span_end) || return nothing
  bytes = codeunits(src)
  n = length(bytes)

  # Find start of line (0-based byte offset right after previous `\n`, or 0).
  line_start = span_start
  while line_start > 0 && bytes[line_start] != UInt8('\n')
    line_start -= 1
  end
  leading_blank = true
  for i in (line_start + 1):span_start
    if !(bytes[i] in (UInt8(' '), UInt8('\t')))
      leading_blank = false
      break
    end
  end

  # Find end of line (0-based byte offset of `\n` or `n`).
  line_end = span_end
  while line_end < n && bytes[line_end + 1] != UInt8('\n')
    line_end += 1
  end
  trailing_only_ws_or_comment = true
  i = span_end + 1
  while i <= line_end
    b = bytes[i]
    if b == UInt8('#')
      break
    elseif !(b in (UInt8(' '), UInt8('\t'), UInt8('\r')))
      trailing_only_ws_or_comment = false
      break
    end
    i += 1
  end

  if leading_blank && trailing_only_ws_or_comment
    if line_end < n
      return splice_bytes(src, line_start, line_end + 1, "")
    elseif line_start > 0
      cut_start = (line_start > 1 && bytes[line_start - 1] == UInt8('\r')) ? line_start - 2 : line_start - 1
      return splice_bytes(src, cut_start, n, "")
    else
      return ""
    end
  end

  remove_token_range(src, line_start, line_end, span_start, span_end)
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

export DOOR_KINDS, WINDOW_KINDS, parse_dim_mm, format_dim, snap_mm, can_resize_room, rewrite_room_dimension,
       can_resize_furniture, rewrite_furniture_dimension, set_clause_value,
       remove_clause, set_statement_flag, set_opening_kind, set_door_kind,
       set_window_kind, set_room_label, delete_statement, slugify_room, starter_plan
