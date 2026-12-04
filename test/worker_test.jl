@use Test: @testset, @test, @test_throws
@use "../model" PlanResult parse_plan_result
@use "../engine" => E

const VALID_PLAN = """
plan "Studio" {
  room id=living at (0, 0) size 4500x3800 label "Living"
  room id=bath right-of living size 2200x2400 label "Bath"
  walls from rooms exterior 200 partition 100
  door on living.bottom at center width 900
  door between living and bath at center width 800
  window on living.top at center width 1500
}
"""

const INVALID_PLAN = """
plan "Broken" {
  room id=a at (0, 0) size BAD
}
"""

@testset "ArchLang worker engine" begin
  @testset "strictly lazy spawn on load" begin
    @test !E.running()
    @test E.find_js_runtime() !== nothing
    @test E.deps_installed()
  end

  @testset "model defensive parsing" begin
    d = Dict{String,Any}(
      "ok_compile" => true,
      "title" => nothing,
      "rooms" => nothing,
      "walls" => nothing,
      "openings" => nothing,
      "diagnostics" => nothing,
      "total_area_m2" => true,
      "room_count" => false,
    )
    res = parse_plan_result(d)
    @test res.ok && res.title == "" && isempty(res.rooms) && isempty(res.walls)
    @test isempty(res.openings) && isempty(res.diagnostics)
    @test res.total_area_m2 == 0.0 && res.room_count == 0
  end

  @testset "ping_sync and compile_sync valid plan" begin
    pong = E.ping_sync()
    @test E.running()
    @test pong["ready"] == true

    res = E.compile_sync(VALID_PLAN)
    @test E.running()
    @test res isa PlanResult
    @test res.ok
    @test res.title == "Studio"
    @test startswith(res.svg, "<svg")
    @test res.view_box[3] > 0 && res.view_box[4] > 0
    @test res.bounds[3] ≈ 6700.0
    @test res.bounds[4] ≈ 3800.0
    @test res.room_count == 2
    @test res.door_count == 2
    @test res.window_count == 1
    @test res.total_area_m2 ≈ 22.38 atol=0.05
    @test res.net_area_m2 > 0
    @test !isempty(res.source_hash)

    @test length(res.rooms) == 2
    living = only(filter(r -> r.id == "living", res.rooms))
    bath = only(filter(r -> r.id == "bath", res.rooms))

    @test living.label == "Living"
    @test (living.x, living.y, living.w, living.h) == (0.0, 0.0, 4500.0, 3800.0)
    @test living.area_m2 ≈ 17.1 atol=0.05
    @test living.doors == 2
    @test living.windows == 1
    @test "bath" in living.adjacent
    @test living.line == 2
    @test living.span_start > 0 && living.span_end > living.span_start
    @test living.size_span_start > 0 && living.size_span_end > living.size_span_start

    @test bath.label == "Bath"
    @test (bath.x, bath.y, bath.w, bath.h) == (4500.0, 0.0, 2200.0, 2400.0)
    @test bath.area_m2 ≈ 5.28 atol=0.05
    @test bath.doors == 1
    @test bath.windows == 0
    @test "living" in bath.adjacent
    @test bath.line == 3
    @test bath.size_span_start > 0 && bath.size_span_end > bath.size_span_start

    @test length(res.walls) >= 2
    ext = only(filter(w -> w.category == "exterior", res.walls))
    part = only(filter(w -> w.category == "partition", res.walls))
    @test ext.thickness == 200.0 && ext.closed && length(ext.points) >= 4
    @test part.thickness == 100.0 && !part.closed && length(part.points) == 2

    @test length(res.openings) == 3
    doors = filter(o -> o.kind == "door", res.openings)
    wins = filter(o -> o.kind == "window", res.openings)
    @test length(doors) == 2
    @test length(wins) == 1
    @test sort([d.width for d in doors]) == [800.0, 900.0]
    @test wins[1].width == 1500.0
    @test all(o -> o.line > 0, res.openings)

    @test !isempty(res.diagnostics)
    @test any(d -> d.code == "W_ROOM_NO_FIXTURE" && d.severity == :warning && d.line == 3, res.diagnostics)

    # Cache hit returns identical result, and clear_caches! invalidates it
    res2 = E.compile_sync(VALID_PLAN)
    @test res2 === res
    E.clear_caches!()
    res3 = E.compile_sync(VALID_PLAN)
    @test res3 !== res
    @test res3.ok && res3.title == "Studio"
  end

  @testset "UTF-8 byte offsets with non-ASCII labels" begin
    utf8_plan = """
    plan "Café" {
      room id=living at (0, 0) size 4500x3800 label "Café — Living"
      room id=bath right-of living size 2200x2400 label "Bath"
      walls from rooms exterior 200 partition 100
      door on living.bottom at center width 900
    }
    """
    res = E.compile_sync(utf8_plan)
    @test res.ok
    bytes = codeunits(utf8_plan)
    living = only(filter(r -> r.id == "living", res.rooms))
    bath = only(filter(r -> r.id == "bath", res.rooms))

    @test String(bytes[living.size_span_start+1:living.size_span_end]) == "4500x3800"
    @test startswith(String(bytes[living.span_start+1:living.span_end]), "room")
    @test String(bytes[bath.size_span_start+1:bath.size_span_end]) == "2200x2400"
    @test startswith(String(bytes[bath.span_start+1:bath.span_end]), "room")
  end

  @testset "compile_sync invalid plan keeps worker alive" begin
    bad = E.compile_sync(INVALID_PLAN)
    @test bad isa PlanResult
    @test !bad.ok
    @test isempty(bad.svg)
    @test !isempty(bad.diagnostics)
    errs = filter(d -> d.severity == :error, bad.diagnostics)
    @test !isempty(errs)
    @test any(d -> d.line > 0, errs)
    @test E.running()

    # Subsequent uncached valid plan compiles cleanly
    other = replace(VALID_PLAN, "4500x3800" => "4600x3800")
    ok_after = E.compile_sync(other)
    @test ok_after.ok
    @test only(filter(r -> r.id == "living", ok_after.rooms)).w == 4600.0
  end

  @testset "compile_glb_sync" begin
    glb_open = E.compile_glb_sync(VALID_PLAN)
    @test glb_open isa Vector{UInt8}
    @test length(glb_open) > 1000
    @test glb_open[1:4] == Vector{UInt8}(codeunits("glTF"))

    # Roof-on GLB is larger and cached separately from default open-interior GLB
    glb_roof = E.compile_glb_sync(VALID_PLAN; roof=true)
    @test glb_roof isa Vector{UInt8}
    @test glb_roof[1:4] == Vector{UInt8}(codeunits("glTF"))
    @test length(glb_roof) > length(glb_open)
    @test E.compile_glb_sync(VALID_PLAN; roof=false) === glb_open
    @test E.compile_glb_sync(VALID_PLAN; roof=true) === glb_roof

    # Cache hit
    glb2 = E.compile_glb_sync(VALID_PLAN)
    @test glb2 === glb_open
  end

  @testset "export_file_sync" begin
    mktempdir() do dir
      svg_path = joinpath(dir, "plan.svg")
      sym_svg_path = joinpath(dir, "plan_sym.svg")
      dxf_path = joinpath(dir, "plan.dxf")
      pdf_path = joinpath(dir, "plan.pdf")
      glb_path = joinpath(dir, "plan.glb")
      png_path = joinpath(dir, "plan.png")

      r_svg = E.export_file_sync(VALID_PLAN, svg_path, "svg")
      r_sym = E.export_file_sync(VALID_PLAN, sym_svg_path, :svg)
      r_dxf = E.export_file_sync(VALID_PLAN, dxf_path, "dxf")
      r_pdf = E.export_file_sync(VALID_PLAN, pdf_path, "pdf")
      r_glb = E.export_file_sync(VALID_PLAN, glb_path, "glb")

      @test isfile(svg_path) && r_svg["bytes"] > 100 && startswith(read(svg_path, String), "<svg")
      @test isfile(sym_svg_path) && r_sym["bytes"] > 100 && startswith(read(sym_svg_path, String), "<svg")
      @test isfile(dxf_path) && r_dxf["bytes"] > 100 && occursin("SECTION", read(dxf_path, String))
      @test isfile(pdf_path) && r_pdf["bytes"] > 100 && read(pdf_path)[1:4] == Vector{UInt8}(codeunits("%PDF"))
      @test isfile(glb_path) && r_glb["bytes"] > 1000 && read(glb_path)[1:4] == Vector{UInt8}(codeunits("glTF"))

      # PNG export succeeds with valid PNG header if optional renderer is installed,
      # or throws a clear optional-dep error without creating an empty file.
      try
        r_png = E.export_file_sync(VALID_PLAN, png_path, :png)
        @test isfile(png_path) && r_png["bytes"] > 100 && read(png_path)[1:4] == UInt8[0x89, 0x50, 0x4e, 0x47]
      catch e
        @test occursin("PNG", sprint(showerror, e)) || occursin("resvg", lowercase(sprint(showerror, e)))
        @test !isfile(png_path)
      end

      # Unsupported format fails cleanly before creating nested directory
      bad_dir = joinpath(dir, "never_created")
      @test_throws ErrorException E.export_file_sync(VALID_PLAN, joinpath(bad_dir, "x.bmp"), :bmp)
      @test !isdir(bad_dir)
    end
  end

  @testset "finish_sync" begin
    fin = E.finish_sync(VALID_PLAN)
    @test fin.changed
    @test fin.changes_count > 0
    @test !isempty(fin.source)
    compiled = E.compile_sync(fin.source)
    @test compiled.ok
  end

  @testset "async request_compile! coalescing and request_glb!" begin
    ch = Channel{PlanResult}(16)
    n_versions = 8
    for i in 1:n_versions
      w = 4000 + i * 100
      src = replace(VALID_PLAN, "4500x3800" => "$(w)x3800")
      E.request_compile!("coalesce-doc", src) do res
        put!(ch, res)
      end
    end

    # Wait until we receive the latest version (w == 4800)
    latest = nothing
    deadline = time() + 15.0
    received = 0
    while time() < deadline
      if isready(ch)
        r = take!(ch)
        received += 1
        latest = r
        living = only(filter(rm -> rm.id == "living", r.rooms))
        living.w == 4800.0 && break
      else
        sleep(0.02)
      end
    end
    @test latest !== nothing
    @test latest.ok
    @test only(filter(rm -> rm.id == "living", latest.rooms)).w == 4800.0
    @test received < n_versions

    # Positional callback form also works
    pos_ch = Channel{PlanResult}(1)
    E.request_compile!("pos-doc", VALID_PLAN, res -> put!(pos_ch, res))
    @test take!(pos_ch).ok

    # Async GLB
    glb_ch = Channel{Any}(1)
    E.request_glb!("glb-doc", VALID_PLAN) do bytes, err
      put!(glb_ch, (bytes, err))
    end
    bytes, err = take!(glb_ch)
    @test err === nothing
    @test bytes isa Vector{UInt8}
    @test length(bytes) > 1000
    @test bytes[1:4] == Vector{UInt8}(codeunits("glTF"))

    # Async GLB error delivery
    err_ch = Channel{Any}(1)
    E.request_glb!("glb-bad", INVALID_PLAN) do b, e
      put!(err_ch, (b, e))
    end
    bad_bytes, bad_err = take!(err_ch)
    @test bad_bytes === nothing
    @test bad_err !== nothing

    # Drained coalescing slots are cleaned up from job maps
    deadline = time() + 2.0
    while (!isempty(E.COMPILE_JOBS) || !isempty(E.GLB_JOBS)) && time() < deadline
      sleep(0.01)
    end
    @test isempty(E.COMPILE_JOBS)
    @test isempty(E.GLB_JOBS)
  end

  @testset "auto-restart on unexpected worker crash" begin
    @test E.running()
    kill(E.WORKER.proc)
    deadline = time() + 2.0
    while E.running() && time() < deadline
      sleep(0.01)
    end
    @test !E.running()

    recovered_plan = replace(VALID_PLAN, "4500x3800" => "4900x3800")
    res = E.compile_sync(recovered_plan)
    @test E.running()
    @test res.ok
    @test only(filter(r -> r.id == "living", res.rooms)).w == 4900.0
  end

  @testset "stop_worker! and lazy restart" begin
    E.stop_worker!()
    @test !E.running()

    fresh = replace(VALID_PLAN, "4500x3800" => "4700x3800")
    res = E.compile_sync(fresh)
    @test E.running()
    @test res.ok
    @test only(filter(r -> r.id == "living", res.rooms)).w == 4700.0

    E.stop_worker!()
    @test !E.running()
  end
end
