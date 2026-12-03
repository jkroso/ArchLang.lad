@use Test: @testset, @test
@use "../model" RoomInfo PlanResult
@use "../engine" => E
@use "../source_edit" parse_dim_mm format_dim snap_mm can_resize_room rewrite_room_dimension slugify_room starter_plan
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
