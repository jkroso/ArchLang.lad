@use Test: @testset, @test
@use "../model" RoomInfo FurnitureInfo PlanResult
@use "../engine" => E
@use "../source_edit" parse_dim_mm format_dim snap_mm can_resize_room rewrite_room_dimension can_resize_furniture rewrite_furniture_dimension set_clause_value remove_clause set_statement_flag set_opening_kind set_door_kind set_window_kind set_room_label delete_statement slugify_room starter_plan
@use "../syntax" ARCHLANG_KEYWORDS ARCHLANG_LITERALS archlang_language
@use "../../Ladder/code/highlight" => Highlight

@testset "ArchLang source editing and syntax highlighting" begin
  @testset "parse_dim_mm" begin
    @test parse_dim_mm("4500") == (4500.0, "")
    @test parse_dim_mm("  4500  ") == (4500.0, "")
    @test parse_dim_mm("4500mm") == (4500.0, "mm")
    @test parse_dim_mm("4500MM") == (4500.0, "mm")
    @test parse_dim_mm("450cm") == (4500.0, "cm")
    @test parse_dim_mm("450.5CM") == (4505.0, "cm")
    @test parse_dim_mm("4.5m") == (4500.0, "m")
    @test parse_dim_mm("4M") == (4000.0, "m")
    @test parse_dim_mm("4.25m") == (4250.0, "m")

    @test parse_dim_mm("") === nothing
    @test parse_dim_mm("w") === nothing
    @test parse_dim_mm("w * 2") === nothing
    @test parse_dim_mm("4.5 m") === nothing
    @test parse_dim_mm("4500px") === nothing
    @test parse_dim_mm("-4500") === nothing
    @test parse_dim_mm("(4500)") === nothing
  end

  @testset "format_dim" begin
    @test format_dim(4500.0, "") == "4500"
    @test format_dim(4500.4, "") == "4500"
    @test format_dim(4500.0, "mm") == "4500mm"
    @test format_dim(3550.0, "MM") == "3550mm"
    @test format_dim(4500.0, "cm") == "450cm"
    @test format_dim(4505.0, "cm") == "450.5cm"
    @test format_dim(3500.0, "CM") == "350cm"
    @test format_dim(4000.0, "m") == "4m"
    @test format_dim(4500.0, "m") == "4.5m"
    @test format_dim(4250.0, "m") == "4.25m"
    @test format_dim(4005.0, "M") == "4.005m"
  end

  @testset "snap_mm" begin
    @test snap_mm(3534.0) == 3500.0
    @test snap_mm(3550.0) == 3600.0
    @test snap_mm(3534.0; fine=false) == 3500.0
    @test snap_mm(3534.0; fine=true) == 3530.0
    @test snap_mm(3536.0; fine=true) == 3540.0
    @test snap_mm(200.0) == 600.0
    @test snap_mm(200.0; fine=true) == 600.0
    @test snap_mm(599.0; fine=true) == 600.0
    @test snap_mm(120_000.0) == 100_000.0
    @test snap_mm(900.0; min_mm=1000.0, max_mm=5000.0) == 1000.0
    @test snap_mm(6000.0; min_mm=1000.0, max_mm=5000.0) == 5000.0
  end

  @testset "can_resize_room and rewrite_room_dimension with bare mm" begin
    src = """
    # Floor plan comment
    plan "Studio" {
      room id=living at (0, 0) size 4500x3800 label "Living" # keep me
      room id=bath right-of living size 2200 x 2400 label "Bath"
    }
    """
    living_span = findfirst("4500x3800", src)
    living = RoomInfo(
      id = "living",
      line = 3,
      size_span_start = first(living_span) - 1,
      size_span_end = last(living_span),
    )
    @test can_resize_room(src, living)

    updated_w = rewrite_room_dimension(src, living, :w, 5134.0)
    @test updated_w !== nothing
    @test occursin("size 5100x3800 label \"Living\" # keep me", updated_w)
    @test occursin("# Floor plan comment", updated_w)
    @test occursin("size 2200 x 2400", updated_w)

    updated_h_fine = rewrite_room_dimension(src, living, :h, 3924.0; fine=true)
    @test updated_h_fine !== nothing
    @test occursin("size 4500x3920 label \"Living\" # keep me", updated_h_fine)

    # Line-number fallback when size_span is absent (0, 0)
    bath_fallback = RoomInfo(id = "bath", line = 4)
    @test can_resize_room(src, bath_fallback)
    updated_bath = rewrite_room_dimension(src, bath_fallback, :w, 2600.0)
    @test updated_bath !== nothing
    @test occursin("size 2600 x 2400 label \"Bath\"", updated_bath)

    # Statement span fallback (`span_start..span_end`) when `size_span` is absent (0, 0)
    bath_stmt = match(r"room id=bath[^\n]+", src)
    bath_by_span = RoomInfo(
      id = "bath",
      line = 0,
      span_start = bath_stmt.offset - 1,
      span_end = bath_stmt.offset - 1 + ncodeunits(bath_stmt.match),
    )
    @test can_resize_room(src, bath_by_span)
    updated_bath_span = rewrite_room_dimension(src, bath_by_span, :h, 2900.0)
    @test updated_bath_span !== nothing
    @test occursin("size 2200 x 2900 label \"Bath\"", updated_bath_span)
  end

  @testset "rewrite_room_dimension preserves metric units and whitespace" begin
    src_m = "plan \"M\" {\n  room id=a at (0, 0) size 4.5m x 3.8m label \"A\"\n}\n"
    sp_m = findfirst("4.5m x 3.8m", src_m)
    rm_m = RoomInfo(id="a", line=2, size_span_start=first(sp_m)-1, size_span_end=last(sp_m))
    @test can_resize_room(src_m, rm_m)
    out_m_w = rewrite_room_dimension(src_m, rm_m, :w, 5000.0)
    @test out_m_w == "plan \"M\" {\n  room id=a at (0, 0) size 5m x 3.8m label \"A\"\n}\n"
    out_m_h = rewrite_room_dimension(src_m, rm_m, :h, 4250.0; fine=true)
    @test out_m_h == "plan \"M\" {\n  room id=a at (0, 0) size 4.5m x 4.25m label \"A\"\n}\n"

    src_cm = "plan \"CM\" {\n  room id=a at (0, 0) size 450cm x 380cm label \"A\"\n}\n"
    sp_cm = findfirst("450cm x 380cm", src_cm)
    rm_cm = RoomInfo(id="a", line=2, size_span_start=first(sp_cm)-1, size_span_end=last(sp_cm))
    @test rewrite_room_dimension(src_cm, rm_cm, :w, 4800.0) ==
      "plan \"CM\" {\n  room id=a at (0, 0) size 480cm x 380cm label \"A\"\n}\n"

    src_mm = "plan \"MM\" {\n  room id=a at (0, 0) size 4500mm x 3800mm label \"A\"\n}\n"
    sp_mm = findfirst("4500mm x 3800mm", src_mm)
    rm_mm = RoomInfo(id="a", line=2, size_span_start=first(sp_mm)-1, size_span_end=last(sp_mm))
    @test rewrite_room_dimension(src_mm, rm_mm, :h, 4120.0; fine=true) ==
      "plan \"MM\" {\n  room id=a at (0, 0) size 4500mm x 4120mm label \"A\"\n}\n"
  end

  @testset "UTF-8 preservation with multi-byte labels and comments" begin
    src = """
    # Résumé — Café plan
    plan "Café — Étage" {
      room id=living at (0, 0) size 4.5m x 3.8m label "Café — Living" # façade nord
      room id=bath right-of living label "Salle d'eau — №1" size 2200x2400
    }
    """
    bytes = codeunits(src)
    # Find exact 0-based UTF-8 byte offsets for "4.5m x 3.8m"
    m = match(r"4\.5m x 3\.8m", src)
    living = RoomInfo(
      id = "living",
      line = 3,
      size_span_start = m.offset - 1,
      size_span_end = m.offset - 1 + ncodeunits(m.match),
    )
    @test String(bytes[living.size_span_start+1:living.size_span_end]) == "4.5m x 3.8m"
    @test can_resize_room(src, living)

    rewritten = rewrite_room_dimension(src, living, :w, 5200.0)
    @test rewritten !== nothing
    @test occursin("size 5.2m x 3.8m label \"Café — Living\" # façade nord", rewritten)
    @test occursin("# Résumé — Café plan", rewritten)
    @test occursin("label \"Salle d'eau — №1\" size 2200x2400", rewritten)

    # Line fallback when multi-byte UTF-8 string appears BEFORE `size` on the same line
    bath_fallback = RoomInfo(id = "bath", line = 4)
    @test can_resize_room(src, bath_fallback)
    rewritten_bath = rewrite_room_dimension(src, bath_fallback, :h, 2800.0)
    @test rewritten_bath !== nothing
    @test occursin("label \"Salle d'eau — №1\" size 2200x2800", rewritten_bath)

    # Mixed units on one room + CRLF line endings
    mixed_crlf = "plan \"Mix\" {\r\n  room id=m at (0, 0) size 4.5m x 3800\r\n}\r\n"
    rm_mix = RoomInfo(id = "m", line = 2)
    @test can_resize_room(mixed_crlf, rm_mix)
    @test rewrite_room_dimension(mixed_crlf, rm_mix, :w, 5000.0) ==
      "plan \"Mix\" {\r\n  room id=m at (0, 0) size 5m x 3800\r\n}\r\n"
    @test rewrite_room_dimension(mixed_crlf, rm_mix, :h, 4100.0) ==
      "plan \"Mix\" {\r\n  room id=m at (0, 0) size 4.5m x 4100\r\n}\r\n"
  end

  @testset "non-resizable rooms and invalid spans return false / nothing" begin
    expr_src = """
    plan "Param" {
      let w = 4500
      room id=a at (0, 0) size w x 3800 label "A"
      room id=b at (0, 0) size 4500 x h * 2 label "B"
      room id=c circle at (2000, 2000) radius 1500 # size 1000x1000
      room id=d at (0, 0) size 4500x3800 + 100 label "D"
    }
    """
    m_expr = match(r"w x 3800", expr_src)
    rm_expr = RoomInfo(id="a", line=3, size_span_start=m_expr.offset-1, size_span_end=m_expr.offset-1+ncodeunits(m_expr.match))
    @test !can_resize_room(expr_src, rm_expr)
    @test rewrite_room_dimension(expr_src, rm_expr, :w, 5000.0) === nothing

    rm_expr_fallback = RoomInfo(id="b", line=4)
    @test !can_resize_room(expr_src, rm_expr_fallback)
    @test rewrite_room_dimension(expr_src, rm_expr_fallback, :h, 4000.0) === nothing

    # Comment containing `size 1000x1000` on a circle room must not be treated as editable size
    rm_circle = RoomInfo(id="c", line=5)
    @test !can_resize_room(expr_src, rm_circle)
    @test rewrite_room_dimension(expr_src, rm_circle, :w, 3000.0) === nothing

    # String literal containing `size 1000x1000` and escaped quotes must be masked out
    str_src = "plan \"S\" {\n  room id=c circle at (0, 0) radius 1200 label \"quoted \\\"size 1000x1000\\\" text\"\n}\n"
    @test !can_resize_room(str_src, RoomInfo(id="c", line=2))
    @test rewrite_room_dimension(str_src, RoomInfo(id="c", line=2), :w, 2000.0) === nothing

    # Arithmetic trailing expression on line fallback must be rejected
    rm_arith = RoomInfo(id="d", line=6)
    @test !can_resize_room(expr_src, rm_arith)
    @test rewrite_room_dimension(expr_src, rm_arith, :h, 4000.0) === nothing

    # Invalid spans (including mid-UTF-8 continuation byte)
    @test !can_resize_room(expr_src, RoomInfo(id="bad", line=3, size_span_start=-1, size_span_end=5))
    @test !can_resize_room(expr_src, RoomInfo(id="bad", line=3, size_span_start=10, size_span_end=10))
    @test !can_resize_room(expr_src, RoomInfo(id="bad", line=3, size_span_start=0, size_span_end=99999))
    @test rewrite_room_dimension(expr_src, RoomInfo(id="bad", line=3, size_span_start=0, size_span_end=99999), :w, 4000.0) === nothing
    utf8_src = "plan \"Café\" { room id=a at (0,0) size 4000x3000 }"
    e_pos = findfirst("é", utf8_src) # 2-byte UTF-8 sequence; second byte is continuation byte
    @test !can_resize_room(utf8_src, RoomInfo(id="bad", line=1, size_span_start=first(e_pos), size_span_end=first(e_pos)+5))
    @test !can_resize_room(utf8_src, RoomInfo(id="bad", line=1, size_span_start=0, size_span_end=first(e_pos)))

    # Invalid axis and non-finite dimensions (NaN / Inf)
    simple = "plan \"S\" {\n  room id=a at (0, 0) size 4000x3000\n}\n"
    @test rewrite_room_dimension(simple, RoomInfo(id="a", line=2), :z, 4500.0) === nothing
    @test rewrite_room_dimension(simple, RoomInfo(id="a", line=2), :w, NaN) === nothing
    @test rewrite_room_dimension(simple, RoomInfo(id="a", line=2), :w, Inf) === nothing
    @test rewrite_room_dimension(simple, RoomInfo(id="a", line=2), :h, -Inf) === nothing
  end

  @testset "slugify_room" begin
    @test slugify_room("Living Room (Main)") === "living_room_main"
    @test slugify_room("Café & Dining") === "cafe_dining"
    @test slugify_room("1st Floor Bath") === "r_1st_floor_bath"
    @test slugify_room("202") === "r_202"
    @test slugify_room("Kitchen / Pantry") === "kitchen_pantry"
    @test slugify_room("master_bedroom") === "master_bedroom"
    @test slugify_room("   ") === "room"
    @test slugify_room("___") === "room"
    @test slugify_room("Straße") === "strasse"
    @test slugify_room("Cæsar Œuvre Øst") === "caesar_oeuvre_ost"
    @test slugify_room("Living Room (Main)") isa String
    @test slugify_room("Café & Dining") isa String
  end

  @testset "starter_plan end-to-end compile and surgical rewrite" begin
    try
      default_plan = starter_plan()
      @test occursin("plan \"Studio\"", default_plan)
      @test E.compile_sync(default_plan).ok

      escaped_plan = starter_plan("Café \"Nord\"")
      @test E.compile_sync(escaped_plan).ok

      plan = starter_plan("My Studio")
      @test occursin("plan \"My Studio\"", plan)

      res = E.compile_sync(plan)
      @test res isa PlanResult
      @test res.ok
      @test isempty(filter(d -> d.severity == :error, res.diagnostics))
      @test isempty(res.diagnostics)
      @test res.room_count >= 2
      @test length(res.rooms) == res.room_count

      r1 = res.rooms[1]
      @test can_resize_room(plan, r1)
      old_w = r1.w
      old_area = r1.area_m2
      target_w = old_w + 1000.0

      edited = rewrite_room_dimension(plan, r1, :w, target_w)
      @test edited !== nothing
      @test edited != plan

      res2 = E.compile_sync(edited)
      @test res2.ok
      @test isempty(filter(d -> d.severity == :error, res2.diagnostics))
      r1_after = only(filter(r -> r.id == r1.id, res2.rooms))
      @test r1_after.w ≈ target_w
      @test r1_after.h ≈ r1.h
      @test r1_after.area_m2 ≈ (target_w * r1.h) / 1_000_000.0 atol=0.05
      @test r1_after.area_m2 > old_area

      # End-to-end metric unit rewrite + circle room non-resizability via real compiler spans
      metric_plan = """
      plan "Café" {
        room id=studio at (0, 0) size 4.5m x 3.8m label "Café — Studio"
        room id=rotunda circle at (8000, 2000) radius 1500 label "Rotunda"
      }
      """
      mres = E.compile_sync(metric_plan)
      @test mres.ok
      studio = only(filter(r -> r.id == "studio", mres.rooms))
      rotunda = only(filter(r -> r.id == "rotunda", mres.rooms))
      @test can_resize_room(metric_plan, studio)
      @test !can_resize_room(metric_plan, rotunda)

      metric_edited = rewrite_room_dimension(metric_plan, studio, :w, 5200.0)
      @test metric_edited !== nothing
      @test occursin("size 5.2m x 3.8m label \"Café — Studio\"", metric_edited)
      mres2 = E.compile_sync(metric_edited)
      @test mres2.ok
      @test only(filter(r -> r.id == "studio", mres2.rooms)).w ≈ 5200.0
    finally
      E.stop_worker!()
    end
  end

  @testset "clause, flag, kind, label, furniture, and delete unit rewriters" begin
    # set_clause_value: replace existing and insert before trailing comment / `{` block
    src = """
    plan "Café" {
      room id=living at (0, 0) size 4600x4000 label "Café — Living" # main
      walls from rooms exterior 200 partition 100 { open between living and kitchen }
      wall id=w1 partition thickness 150 status new { (1000, 1000) (2000, 1000) }
      door on living.bottom at center width 900 swing inward # front
      furniture sofa in living centered size 900x2000 # couch
    }
    """
    span_of(s, pat) = begin
      m = match(pat, s)
      (m.offset - 1, m.offset - 1 + ncodeunits(m.match))
    end

    # Replace and insert before `# front`
    ds, de = span_of(src, r"door on living\.bottom[^\n]+")
    d1 = set_clause_value(src, ds, de, "width", "1000")
    @test occursin("door on living.bottom at center width 1000 swing inward # front", d1)
    d2 = set_clause_value(src, ds, de, "head", "2200")
    @test occursin("door on living.bottom at center width 900 swing inward head 2200 # front", d2)
    d3 = set_clause_value(src, ds, de, "swing", "outward")
    @test occursin("door on living.bottom at center width 900 swing outward # front", d3)

    # `walls from rooms ... { ... }` inserts before `{`
    ws, we = span_of(src, r"walls from rooms[^\n]+")
    w1 = set_clause_value(src, ws, we, "exterior", "250")
    @test occursin("walls from rooms exterior 250 partition 100 { open", w1)
    w2 = set_clause_value(src, ws, we, "status", "new")
    @test occursin("walls from rooms exterior 200 partition 100 status new { open", w2)

    # Explicit `wall ... status new { ... }` inserts `height` BEFORE `status`
    ews, ewe = span_of(src, r"wall id=w1[^\n]+")
    ew1 = set_clause_value(src, ews, ewe, "height", "2800")
    @test occursin("wall id=w1 partition thickness 150 height 2800 status new { (1000, 1000)", ew1)

    # Furniture `centered` -> `anchor left`
    fs, fe = span_of(src, r"furniture sofa[^\n]+")
    f1 = set_clause_value(src, fs, fe, "anchor", "left")
    @test occursin("furniture sofa in living anchor left size 900x2000 # couch", f1)
    # `flush` goes immediately after `anchor left`, NOT at the end after `size`
    fs1, fe1 = span_of(f1, r"furniture sofa[^\n]+")
    f2 = set_statement_flag(f1, fs1, fe1, "flush", true)
    @test occursin("furniture sofa in living anchor left flush size 900x2000 # couch", f2)
    # Setting anchor back to `center` automatically strips `flush`
    fs2, fe2 = span_of(f2, r"furniture sofa[^\n]+")
    f3 = set_clause_value(f2, fs2, fe2, "anchor", "center")
    @test occursin("furniture sofa in living anchor center size 900x2000 # couch", f3)
    # Trying to set `flush` on `anchor center` returns nothing
    fs3, fe3 = span_of(f3, r"furniture sofa[^\n]+")
    @test set_statement_flag(f3, fs3, fe3, "flush", true) === nothing

    # `mirror` flag on/off before `# couch`
    fm1 = set_statement_flag(f1, fs1, fe1, "mirror", true)
    @test occursin("furniture sofa in living anchor left size 900x2000 mirror # couch", fm1)
    fsm, fem = span_of(fm1, r"furniture sofa[^\n]+")
    @test set_statement_flag(fm1, fsm, fem, "mirror", true) == fm1
    fm2 = set_statement_flag(fm1, fsm, fem, "mirror", false)
    @test occursin("furniture sofa in living anchor left size 900x2000 # couch", fm2)

    # remove_clause with two-word values (`swing into living`, `hinge near start`)
    tw_src = "plan \"T\" {\n  door between a and b at center width 800 swing into a hinge near start\n}\n"
    ts, te = span_of(tw_src, r"door between[^\n]+")
    tr1 = remove_clause(tw_src, ts, te, "swing")
    @test occursin("door between a and b at center width 800 hinge near start", tr1)
    @test !occursin("  ", strip(split(tr1, '\n')[2]))
    ts2, te2 = span_of(tr1, r"door between[^\n]+")
    tr2 = remove_clause(tr1, ts2, te2, "hinge")
    @test occursin("door between a and b at center width 800\n", tr2)
    @test remove_clause(tr2, ts2, span_of(tr2, r"door between[^\n]+")[2], "hinge") == tr2

    # set_opening_kind on window and door (including id=... and incompatible clause cleanup)
    k_src = """
    plan "K" {
      window on a.top at center width 1500
      window id=w1 casement on a.top at center width 1500 hinge right
      door id=d1 on a.bottom at center width 900 swing inward hinge left
    }
    """
    ks1, ke1 = span_of(k_src, r"window on a\.top[^\n]+")
    k1 = set_window_kind(k_src, ks1, ke1, "casement")
    @test occursin("window casement on a.top at center width 1500", k1)
    ks2, ke2 = span_of(k_src, r"window id=w1[^\n]+")
    k2 = set_window_kind(k_src, ks2, ke2, "fixed")
    @test occursin("window id=w1 on a.top at center width 1500\n", k2)
    @test !occursin("hinge", split(k2, '\n')[3])

    kds, kde = span_of(k_src, r"door id=d1[^\n]+")
    kd1 = set_door_kind(k_src, kds, kde, "pocket")
    @test occursin("door id=d1 pocket on a.bottom at center width 900\n", kd1)
    @test !occursin("swing", split(kd1, '\n')[4]) && !occursin("hinge", split(kd1, '\n')[4])
    kds2, kde2 = span_of(kd1, r"door id=d1[^\n]+")
    kd2 = set_door_kind(kd1, kds2, kde2, "hinged")
    @test occursin("door id=d1 on a.bottom at center width 900\n", kd2)

    # set_room_label: replace existing with quotes/UTF-8, and append when absent
    lbl_src = """
    plan "L" {
      room id=a at (0, 0) size 4000x3000 label "Old \\"Name\\"" # keep
      room id=b right-of a size 2000x3000 # no label
    }
    """
    ra_s, ra_e = span_of(lbl_src, r"room id=a[^\n]+")
    rb_s, rb_e = span_of(lbl_src, r"room id=b[^\n]+")
    l1 = set_room_label(lbl_src, RoomInfo(id="a", span_start=ra_s, span_end=ra_e), "Café \"Main\"")
    @test occursin("label \"Café \\\"Main\\\"\" # keep", l1)
    l2 = set_room_label(lbl_src, RoomInfo(id="b", span_start=rb_s, span_end=rb_e), "Study")
    @test occursin("room id=b right-of a size 2000x3000 label \"Study\" # no label", l2)

    # rewrite_furniture_dimension supports sub-600mm fixtures and preserves units
    fdim_src = "plan \"F\" {\n  furniture sink in bath anchor top flush size 550x450\n  furniture bed in br anchor left size 1.6m x 2m\n}\n"
    f_sink = FurnitureInfo(id="sink_1", line=2)
    @test can_resize_furniture(fdim_src, f_sink)
    @test occursin("size 400x450", rewrite_furniture_dimension(fdim_src, f_sink, :w, 400.0))
    @test occursin("size 550x380", rewrite_furniture_dimension(fdim_src, f_sink, :h, 384.0; fine=true))
    f_bed = FurnitureInfo(id="bed_1", line=3)
    @test occursin("size 1.8m x 2m", rewrite_furniture_dimension(fdim_src, f_bed, :w, 1800.0))

    # delete_statement: standalone line, inline statement, and invalid span
    del_src = "plan \"D\" {\n  room id=a at (0, 0) size 4000x3000\n  furniture sofa in a anchor left size 900x2000 # remove\n}\n"
    del_s, del_e = span_of(del_src, r"furniture sofa in a anchor left size 900x2000")
    @test delete_statement(del_src, del_s, del_e) == "plan \"D\" {\n  room id=a at (0, 0) size 4000x3000\n}\n"
    inline_src = "plan \"D\" { room id=a at (0, 0) size 4000x3000 }"
    in_s, in_e = span_of(inline_src, r"room id=a at \(0, 0\) size 4000x3000")
    @test delete_statement(inline_src, in_s, in_e) == "plan \"D\" { }"
    @test delete_statement(del_src, -1, 5) === nothing
    @test set_clause_value(del_src, 0, 99999, "width", "900") === nothing
    @test set_opening_kind(del_src, del_s, del_e, "door", "bogus_kind") === nothing
  end

  @testset "real ArchLang compile round-trips for every object editor" begin
    try
      plan = """
      plan "Editor Roundtrip" {
        room id=living at (0, 0) size 4600x4000 label "Living"
        room id=kitchen right-of living size 3200x2200 label "Kitchen"
        room id=bath below kitchen align left size 3200x1800 label "Bath"
        walls from rooms exterior 200 partition 100
        wall id=w_part partition thickness 120 status existing { (1200, 1200) (2200, 1200) }
        door on living.bottom at center width 900 swing inward
        door between living and bath at center width 800
        opening between living and kitchen at center width 1400
        window on living.top at center width 1800
        furniture sofa in living anchor left flush size 900x2000 rotate 270
        furniture sink in bath anchor top flush size 550x450
      }
      """

      compile_ok(src) = begin
        r = E.compile_sync(src)
        @test r.ok
        @test isempty(filter(d -> d.severity == :error, r.diagnostics))
        r
      end

      # 1. Window: width, sill, head, kind -> casement -> hinge -> sliding (drops hinge)
      r = compile_ok(plan)
      win = only(filter(o -> o.kind == "window", r.openings))
      s = set_clause_value(plan, win.span_start, win.span_end, "width", "2000")
      r = compile_ok(s)
      win = only(filter(o -> o.kind == "window", r.openings))
      @test win.width == 2000.0

      s = set_clause_value(s, win.span_start, win.span_end, "sill", "750")
      r = compile_ok(s)
      win = only(filter(o -> o.kind == "window", r.openings))
      @test win.sill == 750.0

      s = set_clause_value(s, win.span_start, win.span_end, "head", "2250")
      r = compile_ok(s)
      win = only(filter(o -> o.kind == "window", r.openings))
      @test win.head == 2250.0

      s = set_window_kind(s, win.span_start, win.span_end, "casement")
      r = compile_ok(s)
      win = only(filter(o -> o.kind == "window", r.openings))
      @test win.opening_kind == "casement"

      s = set_clause_value(s, win.span_start, win.span_end, "hinge", "right")
      r = compile_ok(s)
      win = only(filter(o -> o.kind == "window", r.openings))
      @test win.hinge == "right"

      s = set_window_kind(s, win.span_start, win.span_end, "sliding")
      r = compile_ok(s)
      win = only(filter(o -> o.kind == "window", r.openings))
      @test win.opening_kind == "sliding" && win.hinge == ""

      # 2. Door: width, head, swing, hinge, kind -> pocket -> barn -> hinged
      d_ext = only(filter(o -> o.kind == "door" && o.exterior, r.openings))
      s = set_clause_value(s, d_ext.span_start, d_ext.span_end, "width", "1000")
      r = compile_ok(s)
      d_ext = only(filter(o -> o.kind == "door" && o.exterior, r.openings))
      @test d_ext.width == 1000.0

      s = set_clause_value(s, d_ext.span_start, d_ext.span_end, "head", "2200")
      r = compile_ok(s)
      d_ext = only(filter(o -> o.kind == "door" && o.exterior, r.openings))
      @test d_ext.head == 2200.0

      s = set_clause_value(s, d_ext.span_start, d_ext.span_end, "swing", "outward")
      r = compile_ok(s)
      d_ext = only(filter(o -> o.kind == "door" && o.exterior, r.openings))
      @test d_ext.swing == "outward"

      s = set_clause_value(s, d_ext.span_start, d_ext.span_end, "hinge", "right")
      r = compile_ok(s)
      d_ext = only(filter(o -> o.kind == "door" && o.exterior, r.openings))
      @test d_ext.hinge == "right"

      s = set_door_kind(s, d_ext.span_start, d_ext.span_end, "pocket")
      r = compile_ok(s)
      d_ext = only(filter(o -> o.kind == "door" && o.exterior, r.openings))
      @test d_ext.opening_kind == "pocket" && d_ext.swing == "" && d_ext.hinge == ""

      s = set_door_kind(s, d_ext.span_start, d_ext.span_end, "hinged")
      r = compile_ok(s)
      d_ext = only(filter(o -> o.kind == "door" && o.exterior, r.openings))
      @test d_ext.opening_kind == ""

      # 3. Opening: width, head
      op = only(filter(o -> o.kind == "opening", r.openings))
      s = set_clause_value(s, op.span_start, op.span_end, "width", "1600")
      r = compile_ok(s)
      op = only(filter(o -> o.kind == "opening", r.openings))
      @test op.width == 1600.0

      s = set_clause_value(s, op.span_start, op.span_end, "head", "2300")
      r = compile_ok(s)
      op = only(filter(o -> o.kind == "opening", r.openings))
      @test op.head == 2300.0

      # 4. Room: label, width, depth
      liv = only(filter(rm -> rm.id == "living", r.rooms))
      s = set_room_label(s, liv, "Café — Lounge")
      r = compile_ok(s)
      liv = only(filter(rm -> rm.id == "living", r.rooms))
      @test liv.label == "Café — Lounge"

      s = rewrite_room_dimension(s, liv, :w, 5000.0)
      r = compile_ok(s)
      liv = only(filter(rm -> rm.id == "living", r.rooms))
      @test liv.w == 5000.0

      s = rewrite_room_dimension(s, liv, :h, 4200.0)
      r = compile_ok(s)
      liv = only(filter(rm -> rm.id == "living", r.rooms))
      @test liv.h == 4200.0

      # 5. Furniture: width, depth, rotate, anchor, flush, mirror
      sofa = only(filter(f -> f.category == "sofa", r.furniture))
      s = rewrite_furniture_dimension(s, sofa, :w, 1000.0)
      r = compile_ok(s)
      sofa = only(filter(f -> f.category == "sofa", r.furniture))
      @test sofa.w == 1000.0

      s = rewrite_furniture_dimension(s, sofa, :h, 2200.0)
      r = compile_ok(s)
      sofa = only(filter(f -> f.category == "sofa", r.furniture))
      @test sofa.h == 2200.0

      s = set_clause_value(s, sofa.span_start, sofa.span_end, "rotate", "90")
      r = compile_ok(s)
      sofa = only(filter(f -> f.category == "sofa", r.furniture))
      @test sofa.rotate == 90.0

      s = set_clause_value(s, sofa.span_start, sofa.span_end, "anchor", "top-left")
      r = compile_ok(s)
      sofa = only(filter(f -> f.category == "sofa", r.furniture))
      @test sofa.anchor == "top-left" && sofa.flush

      s = set_statement_flag(s, sofa.span_start, sofa.span_end, "flush", false)
      r = compile_ok(s)
      sofa = only(filter(f -> f.category == "sofa", r.furniture))
      @test !sofa.flush

      s = set_statement_flag(s, sofa.span_start, sofa.span_end, "flush", true)
      r = compile_ok(s)
      sofa = only(filter(f -> f.category == "sofa", r.furniture))
      @test sofa.flush

      s = set_statement_flag(s, sofa.span_start, sofa.span_end, "mirror", true)
      r = compile_ok(s)
      sofa = only(filter(f -> f.category == "sofa", r.furniture))
      @test sofa.mirror

      # 6. Derived walls (`walls from rooms`): exterior, partition, status
      ext_w = only(filter(w -> w.id == "exterior", r.walls))
      s = set_clause_value(s, ext_w.span_start, ext_w.span_end, "exterior", "240")
      r = compile_ok(s)
      ext_w = only(filter(w -> w.id == "exterior", r.walls))
      @test ext_w.exterior_thickness == 240.0 && ext_w.thickness == 240.0

      s = set_clause_value(s, ext_w.span_start, ext_w.span_end, "partition", "120")
      r = compile_ok(s)
      ext_w = only(filter(w -> w.id == "exterior", r.walls))
      @test ext_w.partition_thickness == 120.0

      # 7. Explicit wall: thickness, height (inserted before status!), status
      wp = only(filter(w -> w.id == "w_part", r.walls))
      s = set_clause_value(s, wp.span_start, wp.span_end, "thickness", "150")
      r = compile_ok(s)
      wp = only(filter(w -> w.id == "w_part", r.walls))
      @test wp.thickness == 150.0

      s = set_clause_value(s, wp.span_start, wp.span_end, "height", "2700")
      r = compile_ok(s)
      wp = only(filter(w -> w.id == "w_part", r.walls))
      @test wp.height == 2700.0

      s = set_clause_value(s, wp.span_start, wp.span_end, "status", "new")
      r = compile_ok(s)
      wp = only(filter(w -> w.id == "w_part", r.walls))
      @test wp.status == "new"

      # 8. Delete statement cleanly removes furniture item
      sink = only(filter(f -> f.category == "sink", r.furniture))
      s = delete_statement(s, sink.span_start, sink.span_end)
      r = compile_ok(s)
      @test length(r.furniture) == 1
      @test only(r.furniture).category == "sofa"
    finally
      E.stop_worker!()
    end
  end

  @testset "syntax highlighting archlang_language" begin
    @test ARCHLANG_KEYWORDS isa String
    @test ARCHLANG_LITERALS isa String
    lang = archlang_language(Highlight)
    @test lang isa Highlight.Language
    @test lang.comment == "#"
    @test lang.quotes == "\""
    @test "plan" in lang.keywords
    @test "room" in lang.keywords
    @test "walls" in lang.keywords
    @test "size" in lang.keywords
    @test "furniture" in lang.keywords
    @test "true" in lang.literals
    @test "false" in lang.literals
    @test "inward" in lang.literals
    @test "center" in lang.literals
    @test "A4" in lang.literals

    try
      Highlight.register_language!(("archlang_test_ext",), lang)
      parts(line) = [t.text => t.kind for t in Highlight.tokens(line, "archlang_test_ext") if !(t.kind == :plain && all(isspace, t.text))]

      toks = parts("room id=living size 4500x3800 label \"Living\" # main room")
      @test ("room" => :keyword) in toks
      @test ("size" => :keyword) in toks
      @test ("label" => :keyword) in toks
      @test ("\"Living\"" => :string) in toks
      @test ("# main room" => :comment) in toks

      toks2 = parts("door on living.bottom at center width 900 swing inward")
      @test ("door" => :keyword) in toks2
      @test ("width" => :keyword) in toks2
      @test ("center" => :number) in toks2
      @test ("inward" => :number) in toks2
    finally
      delete!(Highlight.LANGUAGES, "archlang_test_ext")
      delete!(Highlight.STATEFUL, "archlang_test_ext")
    end
  end
end
