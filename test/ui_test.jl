@use Test: @testset, @test, @test_throws
@use "github.com/jkroso/MiniFB.jl" Keys
@use "github.com/jkroso/UI.jl" Box width height describe px STLViewer cursor save_scene handled
@use "../model" RoomInfo WallInfo OpeningInfo PlanResult
@use "../engine" => E
@use "../source_edit" starter_plan
@use "../host" => H
@use "../canvas" ArchCanvas MAX_SVG_CACHE bucket_side ensure_svg_file! svg_image_key fit_transform plan_to_screen screen_to_plan fit_view! zoom_at! room_handles hit_handle hit_element hover_badge_text pointer_down! pointer_move! pointer_up!
@use "../arch_view" ArchView active_result needs_3d edited summary_text lint_counts set_source! save_file! reload_file! set_mode! jump_to_line! export_plan! sync_code_buffer! handle_code_key! tick! act!

const TEST_PLAN = """
plan "UI Test Studio" {
  room id=living at (0, 0) size 4500x3800 label "Living"
  room id=bath right-of living size 2200x2400 label "Bath"
  walls from rooms exterior 200 partition 100
  door on living.bottom at center width 900
  door between living and bath at center width 800
  window on living.top at center width 1500
}
"""

const BROKEN_PLAN = """
plan "Broken" {
  room id=living at (0, 0) size BAD_DIM
}
"""

module MockExportLadder
  const stamp = Ref(100)
  const news_calls = Any[]
  const toast_calls = Any[]
  const forgotten_keys = String[]
  const pic_key = Ref{Union{Nothing,String}}(nothing)
  const colours = Ref{Any}(nothing)
  dark_page() = false
  takeoff_back() = colours[].bg
  const SANS = ".SF NS"
  codefont() = "Menlo"
  editor(_) = nothing
  picture(path, side) = pic_key[] === nothing ? nothing : "$(pic_key[]):$(basename(path)):$(side)"
  forget_picture(k) = (push!(forgotten_keys, String(k)); nothing)
  command_kind(c::Symbol) = c in (:save, :close, :open, :settings) ? :window : :edit
  news!(k, t, w=""; in_window=nothing) = push!(news_calls, (Threads.threadid(), k, t, w))
  toast!(k, t, w=""; kind=:error, in_window=nothing) = push!(toast_calls, (Threads.threadid(), k, t, w, kind))
  mutable struct MockBuf
    lines::Vector{String}
    caret::Tuple{Int,Int}
    anchor::Tuple{Int,Int}
    version::Int
    kinds_at::Int
    undo::Vector{Any}
    redo::Vector{Any}
    others::Vector{Any}
  end
end

wait_for!(pred, v::ArchView; timeout::Float64=10.0) = begin
  deadline = time() + timeout
  while time() < deadline
    tick!(v)
    pred() && return true
    sleep(0.02)
  end
  tick!(v)
  pred()
end

try
  @testset "ArchLang UI: host, canvas, and ArchView" begin
    @testset "host.jl headless fallbacks" begin
      @test !H.has_ladder()
      @test_throws ErrorException H.ladder()
      @test H.palette() === H.FALLBACK_PALETTE
      @test !H.dark_theme()
      @test H.host_editor(ArchCanvas()) === nothing
      @test H.rasterize_svg("/nonexistent/file.svg", 1000) === nothing
      @test H.choose_save_path(nothing, "plan.svg") === nothing
    end

    @testset "camera fit_transform, plan_to_screen / screen_to_plan, zoom_at!, fit_view!" begin
      vb = (-500.0, -300.0, 7500.0, 4800.0)
      scale, ox, oy = fit_transform(vb, 800.0, 600.0; pad=16.0)
      @test scale ≈ min((800.0 - 32.0) / 7500.0, (600.0 - 32.0) / 4800.0)
      # ViewBox center maps to canvas center (400, 300)
      cx = ox + (vb[1] + vb[3] / 2.0) * scale
      cy = oy + (vb[2] + vb[4] / 2.0) * scale
      @test cx ≈ 400.0 atol=1e-9
      @test cy ≈ 300.0 atol=1e-9

      c = ArchCanvas(
        result = PlanResult(ok=true, view_box=vb, bounds=vb),
        last_box = (50.0, 40.0, 800.0, 600.0),
      )

      # Exact round-trip in fit mode
      for pt in ((0.0, 0.0), (4500.0, 3800.0), (-250.0, 1200.0), (6700.0, 2400.0))
        sx, sy = plan_to_screen(c, pt[1], pt[2])
        rx, ry = screen_to_plan(c, sx, sy)
        @test rx ≈ pt[1] atol=1e-9
        @test ry ≈ pt[2] atol=1e-9
      end

      # zoom_at! keeps the plan point under the cursor stationary
      anchor_screen = (320.0, 210.0)
      before_plan = screen_to_plan(c, anchor_screen...)
      zoom_at!(c, 2.5, anchor_screen...)
      @test !c.fit
      @test c.zoom ≈ 2.5
      after_screen = plan_to_screen(c, before_plan...)
      @test after_screen[1] ≈ anchor_screen[1] atol=1e-9
      @test after_screen[2] ≈ anchor_screen[2] atol=1e-9

      # Round-trip under combined zoom + pan
      c.pan_x += 73.5
      c.pan_y -= 41.25
      for pt in ((0.0, 0.0), (2250.0, 1900.0), (6000.0, 3500.0))
        sx, sy = plan_to_screen(c, pt[1], pt[2])
        rx, ry = screen_to_plan(c, sx, sy)
        @test rx ≈ pt[1] atol=1e-9
        @test ry ≈ pt[2] atol=1e-9
      end

      # Zoom clamping to [0.25, 12.0]
      zoom_at!(c, 100.0, 400.0, 300.0)
      @test c.zoom == 12.0
      zoom_at!(c, 0.001, 400.0, 300.0)
      @test c.zoom == 0.25

      # fit_view! resets camera cleanly
      fit_view!(c)
      @test c.fit && c.zoom == 1.0 && c.pan_x == 0.0 && c.pan_y == 0.0
    end

    @testset "SVG bucket sizing and content-hashed temp file cache" begin
      @test bucket_side(400) == 1000
      @test bucket_side(1000) == 1000
      @test bucket_side(1200) == 1600
      @test bucket_side(2100) == 2400
      @test bucket_side(5000) == 3200

      c = ArchCanvas()
      res = PlanResult(ok=true, svg="<svg viewBox=\"0 0 100 100\"></svg>", source_hash="abcdef0123456789test")
      p1 = ensure_svg_file!(c, res)
      @test isfile(p1)
      @test read(p1, String) == res.svg
      p2 = ensure_svg_file!(c, res)
      @test p2 == p1
      rm(p1; force=true)

      # Bounded LRU cache evicts old temp SVG files and forgets old Skia raster keys
      empty!(MockExportLadder.forgotten_keys)
      MockExportLadder.pic_key[] = "svgkey"
      H.set_ladder!(MockExportLadder)
      c_lru = ArchCanvas()
      first_path = ""
      try
        for i in 1:(MAX_SVG_CACHE + 2)
          r = PlanResult(ok=true, svg="<svg id=\"$i\"></svg>", source_hash="$(lpad(i, 4, '0'))_hash_lru_abcdef")
          k = svg_image_key(c_lru, r, 600.0, 400.0)
          @test k !== nothing
          i == 1 && (first_path = c_lru.svg_file_path)
        end
        @test length(c_lru.svg_files) == MAX_SVG_CACHE
        @test length(c_lru.svg_keys) == MAX_SVG_CACHE
        @test !isfile(first_path)
        @test length(MockExportLadder.forgotten_keys) == 2
      finally
        for f in c_lru.svg_files; rm(f; force=true) end
        MockExportLadder.pic_key[] = nothing
        H.set_ladder!(nothing)
      end
    end

    @testset "room_handles, hit_handle, and hit_element priorities" begin
      src = """
      plan "Hit" {
        room id=outer at (0, 0) size 6000x4000 label "Outer"
        room id=inner at (1000, 1000) size 2000x1500 label "Inner"
        room id=round circle at (8000, 2000) radius 1000 label "Round"
      }
      """
      outer = RoomInfo(id="outer", label="Outer", x=0.0, y=0.0, w=6000.0, h=4000.0, area_m2=24.0, line=2)
      inner = RoomInfo(id="inner", label="Inner", x=1000.0, y=1000.0, w=2000.0, h=1500.0, area_m2=3.0, line=3)
      round_rm = RoomInfo(id="round", label="Round", x=7000.0, y=1000.0, w=2000.0, h=2000.0, area_m2=3.14, line=4)
      door = OpeningInfo(id="door_1", kind="door", x=2000.0, y=1750.0, width=900.0, line=5)
      wall = WallInfo(id="wall_ext", category="exterior", thickness=200.0, closed=true,
                      points=[(0.0, 0.0), (6000.0, 0.0), (6000.0, 4000.0), (0.0, 4000.0)], line=6)

      # Handles for resizable (:east, :south) vs non-resizable rooms
      hs = room_handles(outer, src)
      @test length(hs) == 2
      @test Set((h.edge, h.axis) for h in hs) == Set(((:east, :w), (:south, :h)))
      east = only(filter(h -> h.edge === :east, hs))
      @test (east.x, east.y) == (6000.0, 2000.0)
      @test isempty(room_handles(round_rm, src))

      res = PlanResult(
        ok = true,
        view_box = (-500.0, -500.0, 10000.0, 5000.0),
        rooms = [outer, inner, round_rm],
        openings = [door],
        walls = [wall],
      )
      c = ArchCanvas(result=res, source=src, last_box=(0.0, 0.0, 1000.0, 500.0))

      # 1. Opening wins over overlapping inner & outer rooms
      dx, dy = plan_to_screen(c, door.x, door.y)
      hit_d = hit_element(c, dx, dy)
      @test hit_d !== nothing && hit_d[1] === :opening && hit_d[2].id == "door_1"

      # 2. Smallest room wins when nested (away from door)
      ix, iy = plan_to_screen(c, 1300.0, 1300.0)
      hit_i = hit_element(c, ix, iy)
      @test hit_i !== nothing && hit_i[1] === :room && hit_i[2].id == "inner"

      # 3. Outer room hits outside inner room
      ox, oy = plan_to_screen(c, 5000.0, 3500.0)
      hit_o = hit_element(c, ox, oy)
      @test hit_o !== nothing && hit_o[1] === :room && hit_o[2].id == "outer"

      # 4. Wall hits along exterior edge just outside room bbox
      wx, wy = plan_to_screen(c, 3000.0, -20.0)
      hit_w = hit_element(c, wx, wy)
      @test hit_w !== nothing && hit_w[1] === :wall && hit_w[2].id == "wall_ext"

      # 5. Empty space returns nothing
      ex, ey = plan_to_screen(c, -450.0, -450.0)
      @test hit_element(c, ex, ey) === nothing

      # 6. hit_handle detects selected room's handle within HANDLE_HIT_PX
      c.selected_kind = :room
      c.selected_id = "outer"
      hx, hy = plan_to_screen(c, east.x, east.y)
      hh = hit_handle(c, hx + 3.0, hy - 2.0)
      @test hh !== nothing && hh.edge === :east && hh.axis === :w
      @test hit_handle(c, hx + 30.0, hy) === nothing

      # Badge text formatting
      @test hover_badge_text(:room, outer) == "Outer · 6m × 4m · 24.0 m²"
      @test hover_badge_text(:opening, door) == "Door · 900mm"
      @test hover_badge_text(:wall, wall) == "Exterior wall · 200mm"
    end

    @testset "simulated edge drag, double-click jump, pan, and cursors on ArchCanvas" begin
      src = """
      plan "Drag" {
        room id=living at (0, 0) size 4.5m x 3.8m label "Living"
      }
      """
      living = RoomInfo(id="living", label="Living", x=0.0, y=0.0, w=4500.0, h=3800.0, area_m2=17.1, line=2)
      res = PlanResult(ok=true, view_box=(-500.0, -500.0, 7000.0, 5000.0), rooms=[living])

      selected_events = Any[]
      jumped_lines = Int[]
      previews = String[]
      commits = String[]

      c = ArchCanvas(
        result = res,
        source = src,
        last_box = (0.0, 0.0, 700.0, 500.0),
        on_select = (k, e) -> push!(selected_events, (k, e.id)),
        on_jump_source = ln -> push!(jumped_lines, ln),
        on_drag_preview = s -> push!(previews, s),
        on_drag_commit = s -> push!(commits, s),
      )

      # Hover room -> :hand cursor
      rx, ry = plan_to_screen(c, 2250.0, 1900.0)
      pointer_move!(c, rx, ry; left_held=false)
      @test cursor(c) === :hand

      # Single click selects room
      @test pointer_down!(c, rx, ry; now=10.0) === :select
      @test c.selected_id == "living" && c.selected_kind === :room
      @test selected_events == [(:room, "living")]
      pointer_up!(c)

      # Double-click jumps to source line
      @test pointer_down!(c, rx, ry; now=10.2) === :double_click
      @test jumped_lines == [2]
      pointer_up!(c)

      # Hover east handle -> :ew cursor; drag east handle to 5234mm -> snaps to 5200mm ("5.2m")
      hx, hy = plan_to_screen(c, 4500.0, 1900.0)
      pointer_move!(c, hx, hy; left_held=false)
      @test cursor(c) === :ew

      @test pointer_down!(c, hx, hy; now=20.0) === :drag
      @test c.drag !== nothing && c.drag.edge === :east
      @test cursor(c) === :ew

      target_x1, target_y1 = plan_to_screen(c, 5000.0, 1900.0)
      pointer_move!(c, target_x1, target_y1; left_held=true, fine=false, now=20.1)
      @test c.drag.current_mm == 5000.0
      @test length(previews) == 1
      @test occursin("size 5m x 3.8m", previews[1])
      # Simulate host updating c.source during live preview (shorter byte length "5m" vs "4.5m")
      c.source = previews[1]

      target_x2, target_y2 = plan_to_screen(c, 5234.0, 1900.0)
      pointer_move!(c, target_x2, target_y2; left_held=true, fine=false, now=20.2)
      @test c.drag.current_mm == 5200.0
      @test length(previews) == 2
      @test occursin("size 5.2m x 3.8m", previews[2])
      c.source = previews[2]
      @test isempty(commits)

      committed = pointer_up!(c; fine=false)
      @test c.drag === nothing
      @test committed !== nothing && occursin("size 5.2m x 3.8m", committed)
      @test length(commits) == 1 && commits[1] == committed

      # Fine-drag release preserves 10mm precision even when Shift is released before mouse-up,
      # and frozen transform prevents viewBox changes mid-drag from jittering cursor mapping.
      c.source = src
      c.result = res
      hx_f, hy_f = plan_to_screen(c, 4500.0, 1900.0)
      @test pointer_down!(c, hx_f, hy_f; now=25.0) === :drag
      # Simulate live recompile changing viewBox mid-drag
      c.result = PlanResult(ok=true, view_box=(-800.0, -800.0, 9500.0, 6500.0), rooms=[living])
      # Target screen coordinate computed against the ORIGINAL frozen transform
      frozen_tr = c.drag.transform
      tx_f = frozen_tr[2] + 4532.0 * frozen_tr[1]
      pointer_move!(c, tx_f, hy_f; left_held=true, fine=true, now=25.1)
      @test c.drag.current_mm == 4530.0
      # Release with fine=false (Shift released before mouse button) -> still commits 4.53m!
      fine_committed = pointer_up!(c; fine=false)
      @test fine_committed !== nothing && occursin("size 4.53m x 3.8m", fine_committed)

      # Drag out (firing preview) then drag back to original size -> reverts preview & does NOT commit!
      c.source = src
      c.result = res
      empty!(previews)
      empty!(commits)
      hx_r, hy_r = plan_to_screen(c, 4500.0, 1900.0)
      @test pointer_down!(c, hx_r, hy_r; now=26.0) === :drag
      tx_out, _ = plan_to_screen(c, 5300.0, 1900.0)
      pointer_move!(c, tx_out, hy_r; left_held=true, fine=false, now=26.1)
      @test length(previews) == 1 && occursin("size 5.3m x 3.8m", previews[1])
      # Drag back to original within throttle window, then release
      pointer_move!(c, hx_r, hy_r; left_held=true, fine=false, now=26.11)
      @test !c.drag.changed
      rev = pointer_up!(c; fine=false)
      @test rev === nothing
      @test isempty(commits)
      @test previews[end] == src

      # Hover south handle -> :ns cursor
      shx, shy = plan_to_screen(c, 2250.0, 3800.0)
      pointer_move!(c, shx, shy; left_held=false)
      @test cursor(c) === :ns

      # Background press + drag pans canvas and uses :grabbing cursor
      bx, by = plan_to_screen(c, -450.0, -450.0)
      @test pointer_down!(c, bx, by; now=30.0) === :pan
      @test cursor(c) === :grabbing
      pointer_move!(c, bx + 40.0, by + 25.0; left_held=true, now=30.05)
      @test !c.fit && c.pan_x ≈ 40.0 && c.pan_y ≈ 25.0
      pointer_up!(c)
      @test c.panning === nothing
    end

    @testset "ArchView state machine, compile, last_good, file I/O, and lazy 3D GLB" begin
      v = ArchView()
      @test v.mode === :plan2d
      @test !needs_3d(v)
      @test v.result_version == UInt(0)

      # 1. Compile valid plan via set_source! + tick!
      set_source!(v, TEST_PLAN; immediate=true, from_disk=true)
      @test !edited(v)
      @test wait_for!(() -> !v.compiling && v.result_version >= UInt(1), v)
      @test v.result !== nothing && v.result.ok
      @test v.last_good === v.result
      @test !v.canvas.plan_stale
      @test v.canvas.result === v.result
      @test summary_text(v) == "22.4 m² · 2 rooms"
      @test lint_counts(v).errors == 0
      # Strictly lazy GLB: zero 3D compile while in :plan2d!
      @test v.glb_bytes === nothing
      @test isempty(v.glb_requested_hash)
      @test !v.glb_loading

      # Headless UI tree description works across modes and drawers
      @test describe(v) !== nothing
      act!(v, :toggle_lint)
      @test v.drawer === :lint && describe(v) !== nothing
      act!(v, :toggle_rooms)
      @test v.drawer === :rooms && describe(v) !== nothing
      act!(v, :toggle_export)
      @test v.export_open && describe(v) !== nothing
      act!(v, :toggle_export)
      act!(v, :toggle_rooms)
      @test v.drawer === :none && !v.export_open

      # 2. Broken syntax preserves last_good and marks canvas stale
      good_res = v.last_good
      ver_before = v.result_version
      set_source!(v, BROKEN_PLAN; immediate=true)
      @test edited(v)
      @test wait_for!(() -> !v.compiling && v.result_version > ver_before, v)
      @test v.result !== nothing && !v.result.ok
      @test v.last_good === good_res
      @test active_result(v) === good_res
      @test v.canvas.plan_stale
      @test v.canvas.result === good_res
      @test !isempty(v.error_msg)
      @test lint_counts(v).errors >= 1

      # Restore valid plan before testing file I/O and 3D
      ver_before2 = v.result_version
      set_source!(v, starter_plan("Temp Studio"); immediate=true)
      @test wait_for!(() -> !v.compiling && v.result_version > ver_before2, v)
      @test v.result.ok && !v.canvas.plan_stale

      # 3. edited / save_file! / reload_file! round-trip on a temp .arch file
      mktempdir() do dir
        f = joinpath(dir, "studio.arch")
        v.path = f
        @test edited(v)
        save_file!(v)
        @test isfile(f)
        @test !edited(v)
        @test read(f, String) == v.source

        # Modify in memory -> edited becomes true -> reload restores disk content
        disk_src = v.source
        set_source!(v, replace(disk_src, "4600x4000" => "5000x4000"); immediate=false)
        @test edited(v)
        reload_file!(v)
        @test !edited(v)
        @test v.source == disk_src
        @test wait_for!(() -> !v.compiling, v)
      end

      # 4. Mode switching (:plan2d -> :plan3d -> :split), lazy GLB trigger, and Roof toggle
      @test v.show_roof == false
      @test v.glb_bytes === nothing && isempty(v.glb_requested_hash)
      set_mode!(v, :plan3d)
      @test needs_3d(v)
      @test describe(v) !== nothing
      tick!(v)
      @test v.glb_loading || v.glb_bytes !== nothing
      @test wait_for!(() -> !v.glb_loading && v.glb_bytes !== nothing, v; timeout=15.0)
      glb_open = v.glb_bytes
      @test glb_open[1:4] == Vector{UInt8}(codeunits("glTF"))
      @test v.viewer3d isa STLViewer
      @test v.viewer3d.fill == true
      @test isempty(v.glb_error)
      @test describe(v) !== nothing

      # Toggling Roof on builds the roofed GLB; toggling off switches back to cutaway interior
      act!(v, :toggle_roof)
      @test v.show_roof == true
      @test wait_for!(() -> !v.glb_loading && v.glb_bytes !== glb_open, v; timeout=15.0)
      glb_roof = v.glb_bytes
      @test length(glb_roof) > length(glb_open)
      act!(v, :toggle_roof)
      @test v.show_roof == false
      @test wait_for!(() -> !v.glb_loading && v.glb_bytes === glb_open, v; timeout=15.0)

      # Inline block mode sets STLViewer.fill = false so page wheel scrolling isn't hijacked;
      # existing 3D model + non-empty glb_error renders warning banner cleanly.
      v.block_mode = true
      v.full = false
      v.glb_error = "Temporary 3D glitch"
      @test describe(v) !== nothing
      @test v.viewer3d.fill == false
      v.block_mode = false
      v.glb_error = ""

      # Switch to :split and test jump_to_line!
      jumped = Int[]
      v.on_jump_line = ln -> push!(jumped, ln)
      set_mode!(v, :plan2d)
      jump_to_line!(v, 3)
      @test v.mode === :split
      @test jumped == [3]
      @test describe(v) !== nothing

      # 5. End-to-end canvas drag commit through ArchView updates source & invokes on_commit_source
      committed_from_view = String[]
      v.on_commit_source = s -> push!(committed_from_view, s)
      set_mode!(v, :plan2d)
      v.canvas.last_box = (0.0, 0.0, 800.0, 600.0)
      living = only(filter(r -> r.id == "living", v.result.rooms))
      v.canvas.selected_kind = :room
      v.canvas.selected_id = living.id
      hx, hy = plan_to_screen(v.canvas, living.x + living.w, living.y + living.h / 2.0)
      @test pointer_down!(v.canvas, hx, hy; now=100.0) === :drag
      tx, ty = plan_to_screen(v.canvas, living.x + living.w + 400.0, living.y + living.h / 2.0)
      pointer_move!(v.canvas, tx, ty; left_held=true, now=100.1)
      pointer_up!(v.canvas)
      @test length(committed_from_view) == 1
      @test occursin("5000x4000", v.source)
      @test wait_for!(() -> !v.compiling && v.result.ok && only(filter(r -> r.id == "living", v.result.rooms)).w ≈ 5000.0, v)

      # 6. Debounced set_source!(immediate=false) waits ~150ms then compiles via tick!
      ver_deb = v.result_version
      set_source!(v, replace(v.source, "5000x4000" => "5400x4000"); immediate=false)
      @test v.pending_compile_at > 0.0
      @test !v.compiling
      @test wait_for!(() -> !v.compiling && v.result_version > ver_deb && only(filter(r -> r.id == "living", v.result.rooms)).w ≈ 5400.0, v)

      # 7. Real offscreen Skia draw of ArchCanvas (selection, hover badge, and drag rubber-band) & ArchView
      mktempdir() do dir
        c = v.canvas
        living2 = only(filter(r -> r.id == "living", v.result.rooms))
        c.selected_kind = :room
        c.selected_id = living2.id
        c.hover_item = (:room, living2)
        c.mouse_screen = (200.0, 200.0)
        p_idle = joinpath(dir, "arch_view.png")
        save_scene(p_idle, Box(width(800px), height(520px), v), (800px, 520px))
        @test isfile(p_idle) && filesize(p_idle) > 500
        # Regression: UI.geometry resetting SemanticUI.stale must NEVER set ArchCanvas.plan_stale!
        @test !c.plan_stale

        # Active drag rubber-band + snapped readout pill
        hx2, hy2 = plan_to_screen(c, living2.x + living2.w, living2.y + living2.h / 2.0)
        pointer_down!(c, hx2, hy2; now=200.0)
        tx2, ty2 = plan_to_screen(c, living2.x + living2.w + 300.0, living2.y + living2.h / 2.0)
        pointer_move!(c, tx2, ty2; left_held=true, now=200.1)
        p_drag = joinpath(dir, "arch_drag.png")
        save_scene(p_drag, Box(width(800px), height(520px), c), (800px, 520px))
        @test isfile(p_drag) && filesize(p_drag) > 500
        pointer_up!(c)
      end

      # 8. pending_exports drains strictly on thread 1 without touching v.canvas from worker threads
      mktempdir() do dir
        MockExportLadder.colours[] = H.FALLBACK_PALETTE
        MockExportLadder.stamp[] = 100
        empty!(MockExportLadder.news_calls)
        empty!(MockExportLadder.toast_calls)
        H.set_ladder!(MockExportLadder)
        try
          @test H.has_ladder() && H.ladder() === MockExportLadder
          svg_out = joinpath(dir, "exported.svg")
          canvas_hash_before = v.canvas.svg_file_hash
          canvas_path_before = v.canvas.svg_file_path
          t = export_plan!(v, :svg, svg_out)
          res_item = fetch(t)
          @test res_item.kind === :ok
          @test isfile(svg_out)
          # Worker thread MUST NOT fire news! directly before tick! drains on thread 1
          @test isempty(MockExportLadder.news_calls)
          @test v.exporting == 1
          tick!(v)
          @test v.exporting == 0
          @test v.last_export !== nothing && v.last_export.ok && v.last_export.path == abspath(svg_out)
          @test length(MockExportLadder.news_calls) == 1
          @test MockExportLadder.news_calls[1][1] == 1
          @test MockExportLadder.news_calls[1][2] === :archlang_export
          @test v.canvas.svg_file_hash == canvas_hash_before
          @test v.canvas.svg_file_path == canvas_path_before

          # Enqueue a :png_fallback item with a mock key and verify tick! drains on thread 1,
          # forgets the temp image key in finally, and never mutates v.canvas.
          png_out = joinpath(dir, "fallback.png")
          empty!(MockExportLadder.forgotten_keys)
          MockExportLadder.pic_key[] = "tmp_png_key"
          v.exporting += 1
          lock(v.pending_lock) do
            push!(v.pending_exports, (kind=:png_fallback, fmt=:png, path=png_out, svg="<svg></svg>", in_window=nothing, err=""))
          end
          tick!(v)
          MockExportLadder.pic_key[] = nothing
          @test v.exporting == 0
          @test v.last_export !== nothing && !v.last_export.ok
          @test length(MockExportLadder.toast_calls) == 1 && MockExportLadder.toast_calls[1][1] == 1
          @test length(MockExportLadder.forgotten_keys) == 1 && startswith(MockExportLadder.forgotten_keys[1], "tmp_png_key:")
          @test v.canvas.svg_file_hash == canvas_hash_before
          @test v.canvas.svg_file_path == canvas_path_before

          # PNG fallback MUST reject stale last_good.svg when current source has syntax errors
          saved_valid_src = v.source
          set_source!(v, BROKEN_PLAN; immediate=true)
          @test wait_for!(() -> !v.compiling && v.result !== nothing && !v.result.ok, v)
          @test v.last_good !== nothing && v.last_good.ok
          bad_png_out = joinpath(dir, "broken.png")
          t_bad = export_plan!(v, :png, bad_png_out)
          bad_item = fetch(t_bad)
          @test bad_item.kind === :error
          tick!(v)
          @test !isfile(bad_png_out)
          @test !v.last_export.ok
          set_source!(v, saved_valid_src; immediate=true)
          @test wait_for!(() -> !v.compiling && v.result !== nothing && v.result.ok, v)

          # 9. sync_code_buffer! advances mock Ladder.stamp[] monotonically and clears undo/redo/others
          mock_buf = MockExportLadder.MockBuf(
            [""], (1, 0), (1, 0), MockExportLadder.stamp[], MockExportLadder.stamp[],
            Any[:stale_undo], Any[:stale_redo], Any[((1, 0), (1, 0))],
          )
          mock_sub = (buf=mock_buf,)
          v.code_sub = mock_sub
          v.code_sync_ver = mock_buf.version
          v.mode = :split
          sync_code_buffer!(v)
          @test MockExportLadder.stamp[] == 101
          @test mock_buf.version == 101
          @test v.code_sync_ver == 101
          @test mock_buf.kinds_at == -1
          @test isempty(mock_buf.undo) && isempty(mock_buf.redo) && isempty(mock_buf.others)
          @test join(mock_buf.lines, "\n") == v.source

          # Subsequent user edit bumps stamp[] to 102 -> tick! sees version mismatch (no collision!)
          mock_buf.lines[1] = "# edited by user"
          mock_buf.version = (MockExportLadder.stamp[] += 1)
          @test mock_buf.version == 102 && mock_buf.version != v.code_sync_ver
          tick!(v)
          @test v.code_sync_ver == 102
          @test startswith(v.source, "# edited by user")

          # 10. handle_code_key! routes ⌘S save, window commands, Esc, and normal typing cleanly
          arch_file = joinpath(dir, "key_save.arch")
          v.path = arch_file
          v.block_mode = false
          v.saved_source = ""
          v.dirty = true
          @test handle_code_key!(v, mock_sub, nothing, Keys.s, :save) === handled
          @test !v.code_took
          @test isfile(arch_file) && read(arch_file, String) == v.source && !edited(v)

          # Window commands pass through (return nothing, code_took=false) so only host window runs them once
          @test handle_code_key!(v, mock_sub, nothing, Keys.w, :close) === nothing
          @test !v.code_took

          # Normal text key goes to code_sub (:text) and marks code_took=true so ArchView absorbs bubble
          @test handle_code_key!(v, mock_sub, nothing, Keys.a, nothing) === :text
          @test v.code_took

          # Esc collapses active selection or closes export menu without bubbling
          mock_buf.anchor = (1, 0)
          mock_buf.caret = (1, 5)
          @test handle_code_key!(v, mock_sub, nothing, Keys.escape, nothing) === handled
          @test !v.code_took && mock_buf.anchor == mock_buf.caret
          v.export_open = true
          @test handle_code_key!(v, mock_sub, nothing, Keys.escape, nothing) === handled
          @test !v.export_open

          v.code_sub = nothing

          # 11. Clearing source to empty clears 2D & 3D state and discards late worker results
          set_source!(v, "   "; immediate=true)
          @test v.result === nothing && v.last_good === nothing
          @test v.glb_bytes === nothing && isempty(v.glb_hash) && isempty(v.glb_requested_hash)
          @test v.canvas.result === nothing && !v.canvas.plan_stale
          # Inject late compile & GLB results -> tick! must discard them while source is empty
          ver_empty = v.result_version
          lock(v.pending_lock) do
            v.pending_result[] = ("stale_hash", PlanResult(ok=true, room_count=1), nothing)
            v.pending_glb[] = ("stale_hash", UInt8[1, 2, 3, 4], nothing)
          end
          tick!(v)
          @test v.result === nothing && v.last_good === nothing && v.result_version == ver_empty
          @test v.glb_bytes === nothing && !v.compiling && !v.glb_loading
        finally
          H.set_ladder!(nothing)
        end
      end
    end
  end
finally
  E.stop_worker!()
end
