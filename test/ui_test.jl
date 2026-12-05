@use Test: @testset, @test, @test_throws
@use "github.com/jkroso/MiniFB.jl" Window Keys KeyPress KeyRelease onkey
@use "github.com/jkroso/UI.jl" Box width height describe px STLViewer show! rect frame cursor save_scene handled focus onblur
@use "../../Ladder/ext_kit" => ExtKit
@use "../model" RoomInfo WallInfo OpeningInfo FurnitureInfo Box3D GlbData PlanResult LintIssue
@use "../engine" => E
@use "../source_edit" starter_plan
@use "../host" => H
@use "../canvas" ArchCanvas MAX_SVG_CACHE bucket_side ensure_svg_file! svg_image_key fit_transform plan_to_screen screen_to_plan fit_view! zoom_at! room_handles hit_handle hit_element hover_badge_text pointer_down! pointer_move! pointer_up!
@use "../pick3d" BOX3D_PRIORITY Arch3DStage pick_box3d stl_sight stl_depth_hit pick_3d_at
@use "../inspector" PropButton PropField commit_prop_field! find_selected_object apply_property_edit
@use "github.com/jkroso/UI.jl/Interface/testing" move! click!
@use "github.com/jkroso/UI.jl" popups
@use "../arch_view" ArchView active_result needs_3d edited summary_text lint_counts has_selection select_object! pointed made_for apply_inspector_edit! set_source! save_file! reload_file! set_mode! jump_to_line! export_plan! tick! act! browsing tell_checks!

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
  export_svg_png(svg_path, out_path; kwargs...) = parentmodule(@__MODULE__).ExtKit.export_svg_png(svg_path, out_path; kwargs...)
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
      win = OpeningInfo(id="win_1", kind="window", x=3000.0, y=0.0, width=1500.0, line=6)
      op = OpeningInfo(id="open_1", kind="opening", x=4500.0, y=1500.0, width=1200.0, line=7)
      sofa = FurnitureInfo(id="sofa_1", category="sofa", room="outer", x=3400.0, y=2200.0, w=900.0, h=2000.0, line=8)
      table = FurnitureInfo(id="table_1", category="coffee_table", room="outer", x=3600.0, y=2500.0, w=400.0, h=400.0, line=9)
      wall = WallInfo(id="wall_ext", category="exterior", thickness=200.0, closed=true,
                      points=[(0.0, 0.0), (6000.0, 0.0), (6000.0, 4000.0), (0.0, 4000.0)], line=10)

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
        openings = [door, win, op],
        furniture = [sofa, table],
        walls = [wall],
      )
      c = ArchCanvas(result=res, source=src, last_box=(0.0, 0.0, 1000.0, 500.0))

      # 1. Openings win over overlapping rooms/furniture and return normalized kinds (:door, :window, :opening)
      dx, dy = plan_to_screen(c, door.x, door.y)
      hit_d = hit_element(c, dx, dy)
      @test hit_d !== nothing && hit_d[1] === :door && hit_d[2].id == "door_1"

      wnx, wny = plan_to_screen(c, win.x, win.y)
      hit_win = hit_element(c, wnx, wny)
      @test hit_win !== nothing && hit_win[1] === :window && hit_win[2].id == "win_1"

      opx, opy = plan_to_screen(c, op.x, op.y)
      hit_op = hit_element(c, opx, opy)
      @test hit_op !== nothing && hit_op[1] === :opening && hit_op[2].id == "open_1"

      # 2. Furniture wins over enclosing room, and smallest furniture wins when overlapping
      sfx, sfy = plan_to_screen(c, 3500.0, 2300.0)
      hit_sf = hit_element(c, sfx, sfy)
      @test hit_sf !== nothing && hit_sf[1] === :furniture && hit_sf[2].id == "sofa_1"

      tbx, tby = plan_to_screen(c, 3800.0, 2700.0)
      hit_tb = hit_element(c, tbx, tby)
      @test hit_tb !== nothing && hit_tb[1] === :furniture && hit_tb[2].id == "table_1"

      # 3. Smallest room wins when nested (away from door & furniture)
      ix, iy = plan_to_screen(c, 1300.0, 1300.0)
      hit_i = hit_element(c, ix, iy)
      @test hit_i !== nothing && hit_i[1] === :room && hit_i[2].id == "inner"

      # 4. Outer room hits outside inner room & furniture
      ox, oy = plan_to_screen(c, 5200.0, 3500.0)
      hit_o = hit_element(c, ox, oy)
      @test hit_o !== nothing && hit_o[1] === :room && hit_o[2].id == "outer"

      # 5. Wall hits along exterior edge just outside room bbox (away from window)
      wx, wy = plan_to_screen(c, 1200.0, -20.0)
      hit_w = hit_element(c, wx, wy)
      @test hit_w !== nothing && hit_w[1] === :wall && hit_w[2].id == "wall_ext"

      # 6. Empty space returns nothing
      ex, ey = plan_to_screen(c, -450.0, -450.0)
      @test hit_element(c, ex, ey) === nothing

      # 7. hit_handle detects selected room's handle within HANDLE_HIT_PX
      c.selected_kind = :room
      c.selected_id = "outer"
      hx, hy = plan_to_screen(c, east.x, east.y)
      hh = hit_handle(c, hx + 3.0, hy - 2.0)
      @test hh !== nothing && hh.edge === :east && hh.axis === :w
      @test hit_handle(c, hx + 30.0, hy) === nothing

      # Badge text formatting for all object kinds
      @test hover_badge_text(:room, outer) == "Outer · 6m × 4m · 24.0 m²"
      @test hover_badge_text(:door, door) == "Door · 900mm"
      @test hover_badge_text(:window, win) == "Window · 1.5m"
      @test hover_badge_text(:opening, op) == "Opening · 1.2m"
      @test hover_badge_text(:furniture, sofa) == "Sofa · 900mm × 2m"
      @test hover_badge_text(:furniture, table) == "Coffee table · 400mm × 400mm"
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
        on_select = (k, e) -> push!(selected_events, (k, e === nothing ? nothing : e.id)),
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

      # Background press + drag (>= 4px) pans canvas and keeps current selection intact
      bx, by = plan_to_screen(c, -450.0, -450.0)
      @test pointer_down!(c, bx, by; now=30.0) === :pan
      @test cursor(c) === :grabbing
      pointer_move!(c, bx + 40.0, by + 25.0; left_held=true, now=30.05)
      @test !c.fit && c.pan_x ≈ 40.0 && c.pan_y ≈ 25.0
      pointer_up!(c)
      @test c.panning === nothing
      @test c.selected_kind === :room && c.selected_id == "living"

      # Background clean click (< 4px movement) clears selection and fires on_select(nothing, nothing)
      empty!(selected_events)
      fit_view!(c)
      bx2, by2 = plan_to_screen(c, -450.0, -450.0)
      @test pointer_down!(c, bx2, by2; now=35.0) === :pan
      pointer_move!(c, bx2 + 1.5, by2 - 1.0; left_held=true, now=35.02)
      @test c.fit  # sub-4px jitter does not break fit mode
      pointer_up!(c)
      @test c.selected_kind === nothing && isempty(c.selected_id)
      @test selected_events == [(nothing, nothing)]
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
      # The checks show in the list of the plan's parts, which the toolbar's first button hides and shows
      push!(v.closed, "Checks")
      act!(v, :show_checks)
      @test browsing(v) && !("Checks" in v.closed) && describe(v) !== nothing
      act!(v, :toggle_browser)
      @test !browsing(v) && describe(v) !== nothing
      act!(v, :toggle_browser)
      @test browsing(v) && describe(v) !== nothing
      # The roof is a line of the list, with an eye that shows and hides it
      roof_before = v.show_roof
      act!(v, :toggle_roof)
      @test v.show_roof != roof_before && describe(v) !== nothing
      act!(v, :toggle_roof)
      @test v.show_roof == roof_before
      # A check that fails is told of in a toast once, and forgotten when it passes. A note isn't a failure.
      w = ArchView()
      wc = LintIssue(severity=:warning, code="wc", message="The toilet is too close", hint="Slide it 200 mm")
      note = LintIssue(severity=:info, code="i", message="A note")
      tell_checks!(w, PlanResult(ok=true, diagnostics=[wc, note]))
      @test w.told == Set(["wc|The toilet is too close"])
      tell_checks!(w, PlanResult(ok=false, diagnostics=LintIssue[]))
      @test length(w.told) == 1
      tell_checks!(w, PlanResult(ok=true, diagnostics=LintIssue[]))
      @test isempty(w.told)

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

      # jump_to_line! delegates cleanly to on_jump_line and set_mode! rejects :split
      jumped = Int[]
      v.on_jump_line = ln -> push!(jumped, ln)
      set_mode!(v, :plan2d)
      jump_to_line!(v, 3)
      @test v.mode === :plan2d
      @test jumped == [3]
      @test_throws ErrorException set_mode!(v, :split)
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

          # 9. Clearing source to empty clears 2D & 3D state and discards late worker results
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

    @testset "3D depth-buffer picking (pick3d.jl + real STLViewer render)" begin
      # 1. Pure pick_box3d priority and volume tie-breaking
      boxes = Box3D[
        Box3D(kind="room", id="living", min=(0.0, 0.0, 0.0), max=(4.6, 4.0, 2.8)),
        Box3D(kind="wall", id="exterior", min=(-0.2, -0.2, 0.0), max=(4.8, 0.2, 2.8)),
        Box3D(kind="window", id="window_1", min=(1.4, -0.1, 0.9), max=(3.2, 0.1, 2.1)),
        Box3D(kind="door", id="door_1", min=(0.4, -0.1, 0.0), max=(1.3, 0.1, 2.1)),
        Box3D(kind="furniture", id="sofa_1", min=(0.2, 1.0, 0.0), max=(1.1, 3.0, 0.85)),
        Box3D(kind="furniture", id="cushion_1", min=(0.3, 1.5, 0.4), max=(0.8, 2.0, 0.7)),
      ]
      # Window beats enclosing wall & room
      @test pick_box3d(boxes, (2.2, 0.0, 1.5)) == (:window, "window_1")
      # Door beats enclosing wall & room
      @test pick_box3d(boxes, (0.8, 0.0, 1.0)) == (:door, "door_1")
      # Smaller furniture beats larger furniture & enclosing room
      @test pick_box3d(boxes, (0.5, 1.7, 0.5)) == (:furniture, "cushion_1")
      # Larger furniture beats enclosing room
      @test pick_box3d(boxes, (0.5, 2.5, 0.5)) == (:furniture, "sofa_1")
      # Wall away from openings beats room
      @test pick_box3d(boxes, (4.2, 0.0, 1.5)) == (:wall, "exterior")
      # Open room interior picks room
      @test pick_box3d(boxes, (3.0, 2.5, 1.0)) == (:room, "living")
      # Out of bounds returns nothing
      @test pick_box3d(boxes, (50.0, 50.0, 50.0)) === nothing

      # 2. Real GlbData + real offscreen STLViewer render via Window + frame -> depth buffer pick & empty studio pick
      src3d = starter_plan("Pick 3D Studio")
      glb = E.compile_glb_data_sync(src3d; roof=false)
      @test !isempty(glb.bytes) && !isempty(glb.boxes)
      viewer = STLViewer(path="pick3d.glb", fill=true, foot=false)
      show!(viewer, glb.bytes)
      picks = Any[]
      mock_view = (glb_data = glb,)
      stage = Arch3DStage(viewer=viewer, of=mock_view, on_pick=h -> push!(picks, h))
      w3d = Window(Box(width(640px), height(480px), stage), size=(640px, 480px))
      frame(w3d)
      @test rect(viewer) !== nothing
      @test !isempty(viewer.picture.depth)

      # Also verify offscreen Skia save_scene renders cleanly
      mktempdir() do dir
        p3d = joinpath(dir, "pick3d.png")
        save_scene(p3d, Box(width(640px), height(480px), viewer), (640px, 480px))
        @test isfile(p3d) && filesize(p3d) > 500
      end

      # Empty studio corner returns nothing
      @test stl_depth_hit(viewer, (4px, 4px)) === nothing
      @test pick_3d_at(viewer, glb, (4px, 4px)) === nothing

      # Project box centers onto screen and confirm depth hit resolves to real objects
      area = rect(viewer).children[1]
      aw, ah = Float64(area.width.value), Float64(area.height.value)
      right, up, near = stl_sight(viewer.turn, viewer.tilt)
      focal_px = 0.48 * min(aw, ah) * viewer.zoom * sqrt(Float64(4f0)^2 - 1.0)
      project_world(pw) = begin
        pn = ((pw[1] - glb.middle[1]) / glb.reach,
              (pw[2] - glb.middle[2]) / glb.reach,
              (pw[3] - glb.middle[3]) / glb.reach)
        dot3(a, b) = Float64(a[1]) * b[1] + Float64(a[2]) * b[2] + Float64(a[3]) * b[3]
        k = focal_px / (4.0 - dot3(near, pn))
        sx = Float64(area.left.value) + aw / 2.0 + viewer.shift[1] + k * dot3(right, pn)
        sy = Float64(area.top.value) + ah / 2.0 + viewer.shift[2] - k * dot3(up, pn)
        (px(sx), px(sy))
      end

      picked_any = false
      picked_kinds = Set{Symbol}()
      hit_pos = nothing
      for b in glb.boxes
        center = ((b.min[1] + b.max[1]) / 2.0, (b.min[2] + b.max[2]) / 2.0, (b.min[3] + b.max[3]) / 2.0)
        pos = project_world(center)
        hit = pick_3d_at(viewer, glb, pos)
        if hit !== nothing
          picked_any = true
          push!(picked_kinds, hit[1])
          hit_pos === nothing && (hit_pos = pos)
        end
      end
      @test picked_any
      @test !isempty(picked_kinds)
      @test hit_pos !== nothing

      # 3. Arch3DStage event handling: drag ignores, single click picks, double-click ignores, background deselects
      fake_win(pos) = (mouse = pos,)
      # Drag release (viewer.clicked == 0.0) does NOT pick
      viewer.clicked = 0.0
      @test onkey(stage, KeyRelease{Keys.mouse_left}(0, fake_win(hit_pos))) === nothing
      @test isempty(picks)

      # Clean single click picks the object
      viewer.clicked = 100.0
      @test onkey(stage, KeyRelease{Keys.mouse_left}(0, fake_win(hit_pos))) === handled
      @test length(picks) == 1 && picks[1] !== nothing

      # Double-click within 0.4s does NOT fire a second pick
      viewer.clicked = 100.2
      @test onkey(stage, KeyRelease{Keys.mouse_left}(0, fake_win(hit_pos))) === handled
      @test length(picks) == 1

      # Clean single click on empty background delivers nothing (deselects)
      viewer.clicked = 102.0
      @test onkey(stage, KeyRelease{Keys.mouse_left}(0, fake_win((4px, 4px)))) === handled
      @test length(picks) == 2 && picks[2] === nothing

      # Full UI.jl Window click dispatch bubbles KeyRelease from STLViewer -> Arch3DStage cleanly!
      empty!(picks)
      stage.last_click_t = 0.0
      viewer.clicked = 0.0
      w3d.mouse = typeof(w3d.mouse)(hit_pos[1], hit_pos[2])
      w3d.keys |= Keys.mouse_left
      onkey(w3d, KeyPress{Keys.mouse_left}(0, w3d))
      w3d.keys ⊻= Keys.mouse_left
      onkey(w3d, KeyRelease{Keys.mouse_left}(0, w3d))
      @test length(picks) == 1 && picks[1] !== nothing
    end

    @testset "The part whose line in the list the mouse is over is lit in 3D" begin
      v = ArchView()
      set_source!(v, TEST_PLAN; immediate=true, from_disk=true)
      @test wait_for!(() -> !v.compiling && v.result !== nothing && v.result.ok, v)
      delete!(v.closed, "Doors")
      set_mode!(v, :plan3d)
      @test wait_for!(() -> !v.glb_loading && v.glb_bytes !== nothing, v; timeout=15.0)
      w = Window(v, size=(900px, 560px))
      frame(w); frame(w)
      viewer = v.viewer3d
      @test pointed(v) === nothing && viewer.lit === nothing && viewer.picture.glow == C_NULL

      # A door's line lights the door's nodes: its leaf, its casing and its lining, and nothing else
      door = first(filter(o -> lowercase(o.kind) == "door", v.result.openings))
      move!(w, v.parts[(:press, (:row, (:door, door.id)))])
      @test pointed(v) == (:door, door.id)
      nodes = viewer.model.look.nodes
      lit = filter(viewer.lit, nodes)
      @test length(lit) == 3 && all(n -> made_for(n) == ("door", door.id), lit)
      @test viewer.picture.glow != C_NULL

      # A room is its floor in the 3D model
      move!(w, v.parts[(:press, (:row, (:room, "bath")))])
      @test pointed(v) == (:room, "bath")
      @test map(made_for, filter(viewer.lit, nodes)) == [("floor", "bath")]
      @test viewer.picture.glow != C_NULL

      # A folder's line and the 3D view light nothing
      move!(w, v.parts[(:press, (:folder, "Doors"))])
      @test pointed(v) === nothing && viewer.lit === nothing && viewer.picture.glow == C_NULL
      move!(w, (450px, 300px))
      @test pointed(v) === nothing && viewer.picture.glow == C_NULL
    end

    @testset "The Export menu opens under the Export button" begin
      v = ArchView()
      set_source!(v, TEST_PLAN; immediate=true, from_disk=true)
      @test wait_for!(() -> !v.compiling && v.result !== nothing && v.result.ok, v)
      w = Window(v, size=(900px, 560px))
      frame(w); frame(w)
      button = v.parts[(:press, (:tool, :export_menu))]
      click!(w, button)
      frame(w)
      menu = only(popups(w))
      b = rect(button)
      @test menu.target === button
      @test menu.scene.top >= b.top + b.height
      @test abs(menu.scene.left - b.left) < 1px
    end

    @testset "Live Properties Inspector: all object kinds, edits, delete, Esc, and Skia render" begin
      rich_src = """
      plan "Inspector Studio" {
        room id=living at (0, 0) size 4600x4000 label "Living"
        room id=kitchen right-of living size 3200x2200 label "Kitchen"
        walls from rooms exterior 200 partition 100
        wall id=w_part partition thickness 120 height 2800 status existing { (1000, 1000) (2000, 1000) }
        door on living.bottom at center width 900 swing inward
        opening between living and kitchen at center width 1400
        window on living.top at center width 1800
        furniture sofa in living anchor left flush size 900x2000 rotate 270
        furniture sink in kitchen anchor top flush size 600x500
      }
      """
      v = ArchView()
      commits = String[]
      v.on_commit_source = s -> push!(commits, s)
      set_source!(v, rich_src; immediate=true, from_disk=true)
      @test wait_for!(() -> !v.compiling && v.result !== nothing && v.result.ok, v)

      apply_and_compile!(prop, val) = begin
        ver = v.result_version
        act!(v, (:prop, prop, val))
        @test wait_for!(() -> !v.compiling && v.result_version > ver && v.result !== nothing && v.result.ok, v)
      end

      # 1. Selecting an object on 2D canvas opens :properties; clicking empty space closes it
      v.canvas.last_box = (0.0, 0.0, 800.0, 600.0)
      sofa0 = only(filter(f -> f.category == "sofa", v.result.furniture))
      sx, sy = plan_to_screen(v.canvas, sofa0.x + sofa0.w / 2.0, sofa0.y + sofa0.h / 2.0)
      @test pointer_down!(v.canvas, sx, sy; now=10.0) === :select
      pointer_up!(v.canvas)
      @test v.canvas.selected_kind === :furniture && v.canvas.selected_id == sofa0.id
      @test v.drawer === :properties && has_selection(v)

      # Escape clears selection and closes :properties
      @test onkey(v, KeyPress{Keys.escape}(0, nothing)) === handled
      @test v.drawer === :none && !has_selection(v)

      # Clicking empty canvas background when selected closes :properties
      select_object!(v, :furniture, sofa0.id)
      @test v.drawer === :properties
      ex, ey = plan_to_screen(v.canvas, -10000.0, -10000.0)
      pointer_down!(v.canvas, ex, ey; now=12.0)
      pointer_up!(v.canvas)
      @test v.drawer === :none && !has_selection(v)

      # 2. Window edits: width, sill, head, opening_kind, hinge
      win0 = only(filter(o -> o.kind == "window", v.result.openings))
      select_object!(v, :window, win0.id)
      @test find_selected_object(v.result, :window, win0.id) !== nothing
      apply_and_compile!(:width, 2000)
      @test only(filter(o -> o.kind == "window", v.result.openings)).width == 2000.0
      apply_and_compile!(:sill, 1000)
      @test only(filter(o -> o.kind == "window", v.result.openings)).sill == 1000.0
      apply_and_compile!(:head, 2200)
      @test only(filter(o -> o.kind == "window", v.result.openings)).head == 2200.0
      apply_and_compile!(:opening_kind, "casement")
      @test only(filter(o -> o.kind == "window", v.result.openings)).opening_kind == "casement"
      apply_and_compile!(:hinge, "right")
      @test only(filter(o -> o.kind == "window", v.result.openings)).hinge == "right"

      # Offscreen Skia render with :properties drawer open on a selected window!
      mktempdir() do dir
        p_win = joinpath(dir, "inspector_window.png")
        save_scene(p_win, Box(width(900px), height(560px), v), (900px, 560px))
        @test isfile(p_win) && filesize(p_win) > 500
      end

      # 3. Door edits: width, head, swing, hinge, opening_kind, slide
      door0 = only(filter(o -> o.kind == "door", v.result.openings))
      select_object!(v, :door, door0.id)
      apply_and_compile!(:width, 1000)
      @test only(filter(o -> o.kind == "door", v.result.openings)).width == 1000.0
      apply_and_compile!(:swing, "outward")
      @test only(filter(o -> o.kind == "door", v.result.openings)).swing == "outward"
      apply_and_compile!(:hinge, "right")
      @test only(filter(o -> o.kind == "door", v.result.openings)).hinge == "right"
      apply_and_compile!(:opening_kind, "pocket")
      d_after = only(filter(o -> o.kind == "door", v.result.openings))
      @test d_after.opening_kind == "pocket"
      apply_and_compile!(:slide, "left")
      @test only(filter(o -> o.kind == "door", v.result.openings)).slide == "left"

      # 4. Opening edits: width, head
      op0 = only(filter(o -> o.kind == "opening", v.result.openings))
      select_object!(v, :opening, op0.id)
      apply_and_compile!(:width, 1600)
      @test only(filter(o -> o.kind == "opening", v.result.openings)).width == 1600.0
      apply_and_compile!(:head, 2300)
      @test only(filter(o -> o.kind == "opening", v.result.openings)).head == 2300.0

      # 5. Room edits: label, width, depth
      select_object!(v, :room, "living")
      apply_and_compile!(:label, "Lounge")
      @test only(filter(r -> r.id == "living", v.result.rooms)).label == "Lounge"
      apply_and_compile!(:width, 5000)
      @test only(filter(r -> r.id == "living", v.result.rooms)).w == 5000.0
      apply_and_compile!(:depth, 4200)
      @test only(filter(r -> r.id == "living", v.result.rooms)).h == 4200.0

      # 6. Furniture edits: width, depth, rotate, anchor, flush, mirror
      sofa1 = only(filter(f -> f.category == "sofa", v.result.furniture))
      select_object!(v, :furniture, sofa1.id)
      apply_and_compile!(:width, 1000)
      @test only(filter(f -> f.category == "sofa", v.result.furniture)).w == 1000.0
      apply_and_compile!(:depth, 2200)
      @test only(filter(f -> f.category == "sofa", v.result.furniture)).h == 2200.0
      apply_and_compile!(:rotate, 90)
      @test only(filter(f -> f.category == "sofa", v.result.furniture)).rotate == 90.0
      apply_and_compile!(:rotate, 0)
      @test only(filter(f -> f.category == "sofa", v.result.furniture)).rotate == 0.0
      apply_and_compile!(:anchor, "top-left")
      @test only(filter(f -> f.category == "sofa", v.result.furniture)).anchor == "top-left"
      apply_and_compile!(:flush, false)
      @test !only(filter(f -> f.category == "sofa", v.result.furniture)).flush
      apply_and_compile!(:flush, true)
      @test only(filter(f -> f.category == "sofa", v.result.furniture)).flush
      apply_and_compile!(:mirror, true)
      @test only(filter(f -> f.category == "sofa", v.result.furniture)).mirror

      # Offscreen Skia render with :properties drawer open on a selected furniture item!
      mktempdir() do dir
        p_furn = joinpath(dir, "inspector_furniture.png")
        save_scene(p_furn, Box(width(900px), height(560px), v), (900px, 560px))
        @test isfile(p_furn) && filesize(p_furn) > 500
      end

      # 7. Wall edits: derived wall (:exterior, :partition) + explicit wall (:thickness, :height, :status)
      ext_w = only(filter(w -> w.from_rooms && w.category == "exterior", v.result.walls))
      select_object!(v, :wall, ext_w.id)
      apply_and_compile!(:exterior, 240)
      @test only(filter(w -> w.id == ext_w.id, v.result.walls)).exterior_thickness == 240.0
      apply_and_compile!(:partition, 120)
      @test only(filter(w -> w.id == ext_w.id, v.result.walls)).partition_thickness == 120.0

      select_object!(v, :wall, "w_part")
      apply_and_compile!(:thickness, 150)
      @test only(filter(w -> w.id == "w_part", v.result.walls)).thickness == 150.0
      apply_and_compile!(:height, 2600)
      @test only(filter(w -> w.id == "w_part", v.result.walls)).height == 2600.0
      apply_and_compile!(:status, "new")
      @test only(filter(w -> w.id == "w_part", v.result.walls)).status == "new"

      # 8. Delete removes statement, clears selection, and closes :properties drawer
      sink1 = only(filter(f -> f.category == "sink", v.result.furniture))
      select_object!(v, :furniture, sink1.id)
      apply_and_compile!(:delete, nothing)
      @test !has_selection(v)
      @test v.drawer === :none
      @test length(v.result.furniture) == 1
      @test only(v.result.furniture).category == "sofa"
      @test !isempty(commits)

      # 9. Editing a property while in 3D mode recompiles 3D GLB automatically via tick!
      set_mode!(v, :plan3d)
      @test wait_for!(() -> !v.glb_loading && v.glb_data !== nothing && !isempty(v.glb_bytes), v; timeout=15.0)
      old_glb_hash = v.glb_hash
      win_3d = only(filter(o -> o.kind == "window", v.result.openings))
      select_object!(v, :window, win_3d.id)
      act!(v, (:prop, :width, 1600))
      @test wait_for!(() -> !v.compiling && !v.glb_loading && v.glb_hash != old_glb_hash && v.glb_data !== nothing, v; timeout=15.0)
      @test only(filter(o -> o.kind == "window", v.result.openings)).width == 1600.0
    end

    @testset "Review regression guards: stale/errored edits, PropField blur/keys, stale selection, 3D allowlist" begin
      # 1. Non-pickable 3D box kinds are ignored by pick_box3d
      non_pickable = Box3D[
        Box3D(kind="column", id="col_1", min=(0.0, 0.0, 0.0), max=(1.0, 1.0, 3.0)),
        Box3D(kind="stair", id="stair_1", min=(0.0, 0.0, 0.0), max=(1.0, 1.0, 3.0)),
        Box3D(kind="outdoor", id="patio_1", min=(0.0, 0.0, 0.0), max=(1.0, 1.0, 3.0)),
        Box3D(kind="fence", id="fence_1", min=(0.0, 0.0, 0.0), max=(1.0, 1.0, 3.0)),
        Box3D(kind="slab", id="slab_1", min=(0.0, 0.0, 0.0), max=(1.0, 1.0, 3.0)),
        Box3D(kind="roof", id="roof_1", min=(0.0, 0.0, 0.0), max=(1.0, 1.0, 3.0)),
      ]
      @test pick_box3d(non_pickable, (0.5, 0.5, 1.0)) === nothing
      # Pickable room still wins even when overlapping non-pickable boxes
      push!(non_pickable, Box3D(kind="room", id="living", min=(0.0, 0.0, 0.0), max=(2.0, 2.0, 3.0)))
      @test pick_box3d(non_pickable, (0.5, 0.5, 1.0)) == (:room, "living")

      # 2. 3D triple-click safety & stale-depth non-deselect on Arch3DStage
      v_stage = STLViewer(path="t.glb", fill=true, foot=false)
      stage_picks = Any[]
      stage = Arch3DStage(viewer=v_stage, of=(glb_data=nothing,), on_pick=h -> push!(stage_picks, h))
      fake_win3(pos) = (mouse = pos,)
      # Stale/unrendered depth buffer (picture.of is nothing) must NOT deselect on miss
      v_stage.clicked = 10.0
      @test onkey(stage, KeyRelease{Keys.mouse_left}(0, fake_win3((10px, 10px)))) === handled
      @test isempty(stage_picks)
      # Double-click and triple-click within DOUBLE_CLICK_3D_SEC both suppressed
      v_stage.clicked = 10.2
      @test onkey(stage, KeyRelease{Keys.mouse_left}(0, fake_win3((10px, 10px)))) === handled
      @test stage.last_click_t == 10.2
      v_stage.clicked = 10.4
      @test onkey(stage, KeyRelease{Keys.mouse_left}(0, fake_win3((10px, 10px)))) === handled
      @test stage.last_click_t == 10.4
      @test isempty(stage_picks)

      # 3. apply_inspector_edit! safely no-ops when v.result is errored or source_hash is stale
      v = ArchView()
      commits = String[]
      v.on_commit_source = s -> push!(commits, s)
      set_source!(v, TEST_PLAN; immediate=true, from_disk=true)
      @test wait_for!(() -> !v.compiling && v.result !== nothing && v.result.ok, v)
      win = only(filter(o -> o.kind == "window", v.result.openings))
      select_object!(v, :window, win.id)
      @test describe(v) !== nothing

      # Stale source_hash (source mutated locally without recompiling yet) -> no-op
      v.source = v.source * "\n"
      src_stale = v.source
      empty!(commits)
      apply_inspector_edit!(v, :width, 2200)
      @test v.source == src_stale
      @test isempty(commits)

      # Errored v.result with valid v.last_good -> must NOT fall back to v.last_good for byte-span edits
      ver_err = v.result_version
      set_source!(v, BROKEN_PLAN; immediate=true)
      @test wait_for!(() -> !v.compiling && v.result_version > ver_err && v.result !== nothing && !v.result.ok, v)
      @test v.last_good !== nothing && v.last_good.ok
      @test has_selection(v)
      @test describe(v) !== nothing  # renders syntax-error notice cleanly
      broken_src = v.source
      empty!(commits)
      apply_inspector_edit!(v, :width, 2200)
      @test v.source == broken_src
      @test isempty(commits)

      # Restore valid plan & test from_rooms vs explicit wall Delete label
      ver_ok = v.result_version
      set_source!(v, TEST_PLAN; immediate=true, from_disk=true)
      @test wait_for!(() -> !v.compiling && v.result_version > ver_ok && v.result !== nothing && v.result.ok, v)
      ext_wall = only(filter(w -> w.from_rooms && w.category == "exterior", v.result.walls))
      select_object!(v, :wall, ext_wall.id)
      @test describe(v) !== nothing
      del_btn = v.parts[(:pbtn, ((:wall, ext_wall.id), :delete))]
      @test del_btn isa PropButton && del_btn.words == "Delete All Walls"
      # Delete is a trash can in the panel's heading, and the panel has no button that goes to the part's line
      @test del_btn.compact && del_btn.icon == "trash" && del_btn.tip == "Delete all the walls made from the rooms"
      @test !any(k -> k isa Tuple && k[1] === :pbtn && k[2] isa Tuple && k[2][end] === :jump_line, keys(v.parts))

      # 4. Numeric PropField no-op commit does NOT mutate source or fire on_commit
      field_commits = Any[]
      pf_noop = PropField(prop=:width, value_text="1500", numeric=true, on_commit=a -> push!(field_commits, a))
      pf_noop.input.text = "1500"
      commit_prop_field!(pf_noop)
      @test isempty(field_commits)
      pf_noop.input.text = "1.5m"
      commit_prop_field!(pf_noop)
      @test isempty(field_commits) && pf_noop.input.text == "1500"
      pf_noop.input.text = "not-a-number"
      commit_prop_field!(pf_noop)
      @test isempty(field_commits) && pf_noop.input.text == "1500"
      pf_noop.input.text = "1800"
      commit_prop_field!(pf_noop)
      @test field_commits == [(:prop, :width, 1800.0)]

      # 5. PropField onblur commit, Escape cancel, Enter single-commit, key swallow, ⌘S commit, PropButton blur
      win_ok = only(filter(o -> o.kind == "window", v.result.openings))
      select_object!(v, :window, win_ok.id)
      w_ui = Window(v, size=(900px, 560px))
      frame(w_ui)
      wf = v.parts[(:pfield, ((:window, win_ok.id), :width))]::PropField
      @test wf.input.parent === wf

      # Escape cancels draft and moving focus to host does NOT commit
      empty!(commits)
      src_before = v.source
      focus(wf.input)
      # The plan's plain number shows with its unit, as Julia code
      @test wf.input.text == "1500mm" && wf.hint == ""
      wf.input.text = "2400mm"
      @test onkey(wf, KeyPress{Keys.escape}(0, w_ui)) === handled
      @test w_ui.focus === v
      @test wf.input.text == "1500mm"
      @test v.source == src_before && isempty(commits)

      # Unhandled keys (e.g. Backspace / letter) are swallowed by PropField; Tab returns nothing
      focus(wf.input)
      @test onkey(wf, KeyPress{Keys.backspace}(0, w_ui)) === handled
      @test onkey(wf, KeyPress{Keys.a}(0, w_ui)) === handled
      @test onkey(wf, KeyPress{Keys.tab}(0, w_ui)) === nothing

      # PropButton press cancels stale draft in focused PropField and shifts focus to host (Delete acts only on release)
      wf.input.text = "2999mm"
      del_win = v.parts[(:pbtn, ((:window, win_ok.id), :delete))]::PropButton
      @test onkey(del_win, KeyPress{Keys.mouse_left}(0, w_ui)) === handled
      @test w_ui.focus === v
      @test wf.input.text == "1500mm"
      @test v.source == src_before && isempty(commits)

      # Real Window focus change triggers UI.jl onblur -> commits edited PropField!
      focus(wf.input)
      wf.input.text = "1700mm"
      ver_blur = v.result_version
      focus(v)
      @test wait_for!(() -> !v.compiling && v.result_version > ver_blur && v.result !== nothing && v.result.ok, v)
      @test only(filter(o -> o.kind == "window", v.result.openings)).width == 1700.0
      @test length(commits) == 1

      # Enter commits once and blurring to host does not double-commit
      frame(w_ui)
      @test wf.value_text == "1700mm"
      focus(wf.input)
      wf.input.text = "1.9m"
      ver_ent = v.result_version
      @test onkey(wf, KeyPress{Keys.enter}(0, w_ui)) === handled
      @test w_ui.focus === v
      @test wait_for!(() -> !v.compiling && v.result_version > ver_ent && v.result !== nothing && v.result.ok, v)
      @test only(filter(o -> o.kind == "window", v.result.openings)).width == 1900.0
      @test length(commits) == 2

      # ⌘S commits pending PropField draft and bubbles (returns nothing) so ArchView can save updated source
      frame(w_ui)
      focus(wf.input)
      wf.input.text = "2100mm"
      w_ui.keys |= Keys.cmd
      ver_save = v.result_version
      @test onkey(wf, KeyPress{Keys.s}(0, w_ui)) === nothing
      w_ui.keys ⊻= Keys.cmd
      @test occursin("width 2100mm", v.source)
      @test length(commits) == 3
      @test wait_for!(() -> !v.compiling && v.result_version > ver_save && v.result !== nothing && v.result.ok, v)
      # Subsequent blur without editing does NOT double-commit
      focus(v)
      @test length(commits) == 3

      # A length is Julia code. Code that ArchLang reads as the same length goes in as it is.
      frame(w_ui)
      focus(wf.input)
      wf.input.text = "1m + 20cm"
      ver_code = v.result_version
      @test onkey(wf, KeyPress{Keys.enter}(0, w_ui)) === handled
      @test occursin("width 1m + 20cm", v.source)
      @test wait_for!(() -> !v.compiling && v.result_version > ver_code && v.result !== nothing && v.result.ok, v)
      @test only(filter(o -> o.kind == "window", v.result.openings)).width == 1200.0
      frame(w_ui)
      @test wf.value_text == "1m + 20cm"

      # Code that ArchLang reads another way gives it the number, and a comment keeps the code
      focus(wf.input)
      wf.input.text = "2 + 3cm"
      ver_code = v.result_version
      @test onkey(wf, KeyPress{Keys.enter}(0, w_ui)) === handled
      @test occursin("width 50  # Julia: width: 2 + 3cm = 50", v.source)
      @test wait_for!(() -> !v.compiling && v.result_version > ver_code && v.result !== nothing && v.result.ok, v)
      frame(w_ui)
      @test wf.value_text == "2 + 3cm" && wf.hint == "50 mm"
      # A number with no unit isn't a length: the field says so and keeps it
      focus(wf.input)
      wf.input.text = "900"
      @test onkey(wf, KeyPress{Keys.enter}(0, w_ui)) === handled
      @test wf.wrong == "Needs a unit, like 900mm" && occursin("width 50  #", v.source)
      focus(v)

      # Code that isn't a length stays in the field, which keeps the keyboard and says what's wrong
      src_code = v.source
      n_commits = length(commits)
      focus(wf.input)
      wf.input.text = "2 +"
      @test onkey(wf, KeyPress{Keys.enter}(0, w_ui)) === handled
      @test w_ui.focus === wf.input
      @test occursin("ParseError", wf.wrong)
      @test v.source == src_code && length(commits) == n_commits
      frame(w_ui)
      @test wf.input.text == "2 +"
      # Leaving the field puts the length back, and the words go
      focus(v)
      frame(w_ui)
      @test wf.input.text == "2 + 3cm" && isempty(wf.wrong)
      @test v.source == src_code

      # 6. Stale selection is automatically cleared when selected object disappears on recompile
      select_object!(v, :room, "bath")
      @test has_selection(v) && v.drawer === :properties
      no_bath_src = """
      plan "Only Living" {
        room id=living at (0, 0) size 4500x3800 label "Living"
        walls from rooms exterior 200 partition 100
      }
      """
      ver_rm = v.result_version
      set_source!(v, no_bath_src; immediate=true)
      @test wait_for!(() -> !v.compiling && v.result_version > ver_rm && v.result !== nothing && v.result.ok, v)
      @test !has_selection(v)
      @test v.drawer === :none

      # 7. Stale selection is automatically cleared when source becomes empty
      select_object!(v, :room, "living")
      @test has_selection(v) && v.drawer === :properties
      set_source!(v, "   "; immediate=true)
      @test !has_selection(v)
      @test v.drawer === :none
    end
  end
finally
  E.stop_worker!()
end
