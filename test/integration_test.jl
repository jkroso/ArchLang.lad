# End-to-end integration tests for ArchLang.lad inside Ladder.
# Run with:
#   KIP_FROZEN=1 julia -O0 --threads=2,1 --project=/Users/jake/Desktop/JuliaLang/Ladder /Users/jake/Desktop/JuliaLang/ArchLang.lad/test/integration_test.jl

@use Test: @test, @testset
@use "github.com/jkroso/URI.jl/FS" => FS
@use "github.com/jkroso/MiniFB.jl" Keys
@use "github.com/jkroso/UI.jl" SemanticUI Text
@use "/Users/jake/Desktop/JuliaLang/Ladder/main" => K
@use "/Users/jake/Desktop/JuliaLang/Ladder/blocks/sheet" tally
@use "/Users/jake/Desktop/JuliaLang/Ladder/app/ext_cache" ext_cache_ready ext_graph write_ext_wrapper
@use "../main" => ArchLang
@use "../view" => ArchViewIntegration
@use "../engine" => ArchEngine
@use "../canvas" svg_cache_dir
@use "../model" RoomInfo PlanResult
@use "../arch_view" set_source! set_mode! jump_to_line! tick! save_arch! browsing step!

const ARCHLANG_DIR = normpath(joinpath(@__DIR__, ".."))

function wait_for(pred::Function; timeout::Real=20.0, step::Real=0.02, on_tick::Function=() -> nothing)
  deadline = time() + timeout
  while time() < deadline
    on_tick()
    pred() && return true
    sleep(step)
  end
  on_tick()
  pred()
end

try
  @testset "lazy startup & idempotent registration" begin
    ArchLang.stop_worker!()
    @test !ArchLang.running()

    ArchLang.start(K)
    @test !ArchLang.running()

    # Calling start(K) a second time is idempotent and still does not spawn a worker
    ArchLang.start(K)
    @test !ArchLang.running()

    @test haskey(K.BLOCKS, "archlang") && K.BLOCKS["archlang"] === ArchLang.ArchView
    @test haskey(K.BLOCKS, "arch") && K.BLOCKS["arch"] === ArchLang.ArchView
    @test haskey(K.EACH_FRAME, :archlang)
    @test haskey(K.AT_QUIT, :archlang)
  end

  @testset "ext_cache compatibility (precompile-safe, zero @use splats)" begin
    @test ext_cache_ready(ARCHLANG_DIR) == true
    g = ext_graph(ARCHLANG_DIR)
    @test g !== nothing
    @test any(p -> endswith(p, "host.jl"), g.order)
    @test any(p -> endswith(p, "view.jl"), g.order)
    @test any(p -> endswith(p, "main.jl"), g.order)
    # host.jl precedes view.jl, and view.jl precedes main.jl
    i_host = findfirst(p -> endswith(p, "host.jl"), g.order)
    i_view = findfirst(p -> endswith(p, "view.jl"), g.order)
    i_main = findfirst(p -> endswith(p, "main.jl"), g.order)
    @test i_host < i_view < i_main

    # Generated precompile wrapper resolves all deps and parses cleanly
    wdir = mktempdir()
    try
      pkg_id = Base.PkgId(Base.UUID("11111111-2222-4333-8444-555555555555"), "LadExt_ArchLang_test")
      src_path = write_ext_wrapper(wdir, pkg_id, g, K)
      @test isfile(src_path)
      @test isfile(joinpath(wdir, "Project.toml"))
      ast = Meta.parseall(read(src_path, String); filename=src_path)
      @test ast isa Expr
    finally
      rm(wdir, recursive=true, force=true)
    end
  end

  @testset ".arch syntax highlighting" begin
    parts(line, lang) = [t.text => t.kind for t in K.tokens(line, lang) if !(t.kind == :plain && all(isspace, t.text))]
    toks_arch = parts("room id=a size 4m x 3m # comment", "arch")
    @test ("room" => :keyword) in toks_arch
    @test ("size" => :keyword) in toks_arch
    @test ("# comment" => :comment) in toks_arch

    toks_archlang = parts("plan \"House\" { door on living.bottom width 900 }", "archlang")
    @test ("plan" => :keyword) in toks_archlang
    @test ("\"House\"" => :string) in toks_archlang
    @test ("door" => :keyword) in toks_archlang
    @test ("width" => :keyword) in toks_archlang
  end

  @testset ".arch file full lifecycle & level round-trip" begin
    dir = mktempdir()
    try
      path = joinpath(dir, "house.arch")
      write(path, ArchLang.starter_plan("House"))

      o = FS.File(path)
      @test o isa ArchLang.ArchFile
      @test K.has_file_view(o) == true
      @test K.file_view_label(o) == "the floor plan for the file"
      @test K.entry_icon(o) == "grid-1x2"
      @test K.look(path).view == :file
      @test K.file_views(K.Buffer(path=path, view=:file)) == K.FILE_VIEWS

      e = K.build_editor(path)
      @test e.buf.view == :file
      doc = K.node!(K.Document, e, :document)
      @test K.levels(doc)[end] == "the floor plan for the file"
      @test K.page_covers(e, o) == true

      v = K.page_view(e, o)
      @test v isa ArchLang.ArchView
      @test !v.block_mode
      @test !K.page_edited(e, o)

      # Tick via EACH_FRAME[:archlang] until compiled
      ok = wait_for(() -> v.result !== nothing && v.result.ok && v.result_version > 0;
                    on_tick=() -> K.EACH_FRAME[:archlang](e))
      @test ok
      @test v.result.room_count == 3
      @test v.result.total_area_m2 > 20.0

      # Breadcrumb preview produces a node and area/room note
      notes = String[]
      crumb = K.Breadcrumb()
      prev_node = K.peek(crumb, path, ".arch", w -> push!(notes, w))
      @test prev_node !== nothing
      @test !isempty(notes)
      @test occursin("m²", notes[1])
      @test occursin("rooms", notes[1])

      # Simulate dirty edit in ArchView -> page_edited becomes true -> step down :file -> :text saves edit
      edited_src = replace(v.source, "4600x4000" => "5200x4000")
      @test edited_src != v.source
      set_source!(v, edited_src; immediate=false, from_disk=false)
      @test K.page_edited(e, o) == true

      K.file_level!(e, :text)
      @test e.buf.view == :text
      @test !K.page_edited(e, o)
      @test any(l -> occursin("5200x4000", l), e.buf.lines)
      @test occursin("5200x4000", read(path, String))
      # The change in the plan is a step that ⌘Z takes back in the text
      @test length(e.buf.undo) == 1 && any(l -> occursin("4600x4000", l), e.buf.undo[1][1])

      # Edit in :text and step back up :text -> :file: saves & calls reload_file_view!
      idx = findfirst(l -> occursin("5200x4000", l), e.buf.lines)
      @test idx !== nothing
      e.buf.lines[idx] = replace(e.buf.lines[idx], "5200x4000" => "5600x4000")
      e.buf.version += 1
      prev_ver = v.result_version

      K.file_level!(e, :file)
      @test e.buf.view == :file
      @test occursin("5600x4000", read(path, String))
      reloaded = wait_for(() -> v.result_version > prev_ver && v.result !== nothing && v.result.ok;
                          on_tick=() -> K.EACH_FRAME[:archlang](e))
      @test reloaded
      living = v.result.rooms[findfirst(r -> r.id == "living", v.result.rooms)]
      @test living.w ≈ 5600.0 atol=1.0
      # The plan has the steps that the text had: Undo takes back the changes, and Redo makes them again
      @test length(v.undo) == 1 && occursin("4600x4000", v.undo[1]) && occursin("5600x4000", v.kept) && !K.page_edited(e, o)
      step!(v, nothing, :undo)
      @test occursin("4600x4000", v.source) && isempty(v.undo) && K.page_edited(e, o)
      step!(v, nothing, :redo)
      @test occursin("5600x4000", v.source) && isempty(v.redo) && !K.page_edited(e, o)
      # A change to the file while the page shows its bytes is one more step
      K.file_level!(e, :hex)
      write(path, replace(read(path, String), "5600x4000" => "5800x4000"))
      K.file_level!(e, :file)
      @test length(v.undo) == 2 && occursin("5600x4000", v.undo[2]) && occursin("5800x4000", v.source)
      step!(v, nothing, :undo)
      @test occursin("5600x4000", v.source)
      K.file_level!(e, :text); K.file_level!(e, :file)
      @test occursin("5600x4000", read(path, String)) && length(v.undo) == 1 && length(v.redo) == 1

      # Double-click jump_to_line! from :plan2d switches to :text at target line
      set_mode!(v, :plan2d)
      jump_to_line!(v, 3)
      @test e.buf.view == :text
      @test e.buf.caret[1] == 3
    finally
      rm(dir, recursive=true, force=true)
    end
  end

  @testset "Markdown archlang block: sums, sheets, tables, HTML export & drag writeback" begin
    dir = mktempdir()
    try
      md_path = joinpath(dir, "apartment.md")
      plan_src = rstrip(ArchLang.starter_plan("Flat"), '\n')
      write(md_path, """
# Apartment Plan

```archlang
$plan_src
```

Total floor area is !`total_area`, living room is !`living_area`, and estimated build cost is !`total_area * 2400`.

```sheet
Rate = 2400
Living share = living_area / total_area
```
""")

      @test K.block_name(ArchLang.ArchView) == "Floor Plan"
      @test K.block_icon(ArchLang.ArchView) == "grid-1x2"
      ins = K.block_insert("archlang")
      @test ins !== nothing && ins[1] == "Floor Plan" && ins[2][1] == "```archlang"
      @test ins[2][end - 1] == "```" && ins[2][end] == ""
      @test ins[3] == (length(ins[2]), 0)
      @test any(x -> x isa Tuple && x[1] == "Floor Plan" && x[3] == (length(x[2]), 0), K.INSERTS)

      e = K.build_editor(md_path)
      s = findfirst(==("```archlang"), e.buf.lines)
      t = findnext(==("```"), e.buf.lines, s + 1)
      @test s !== nothing && t !== nothing
      block_body = e.buf.lines[s+1:t-1]

      # Sidebar outline entry uses plan title
      entry = K.block_outline(ArchLang.ArchView, e.buf.lines, s, t)
      @test entry.title == "Flat"
      @test entry.icon == "grid-1x2"

      # Create block view, reread!, and tick until async compile completes
      v = K.block_view(e, "archlang", 1)
      @test v isa ArchLang.ArchView
      @test v.block_mode == true
      v.first, v.last = s, t
      K.reread!(v, block_body)

      compiled = wait_for(() -> v.result !== nothing && v.result.ok && v.result_version > 0;
                          on_tick=() -> K.block_tick!(v))
      @test compiled
      @test K.block_names_whole(ArchLang.ArchView) == true
      @test K.block_names_version(ArchLang.ArchView, e, 1) == v.result_version
      @test K.block_names_version(ArchLang.ArchView, e, 1) > UInt(0)

      # block_names exposes a single NamedTuple under the plan's slugified title
      bnames = K.block_names(ArchLang.ArchView, e, block_body, 1)
      @test length(bnames) == 1
      @test bnames[1][1] == "flat"
      @test occursin("area =", bnames[1][2])
      @test occursin("rooms = (living =", bnames[1][2])

      # Ladder's own inline sum evaluator evaluates flat.area, flat.rooms.living.area, length(flat.rooms), and flat.area * 2400 cleanly!
      K.inline_given!(e)
      ta_text, ta_failed = K.made(e, "flat.area", 1)
      la_text, la_failed = K.made(e, "flat.rooms.living.area", 1)
      rc_text, rc_failed = K.made(e, "length(flat.rooms)", 1)
      lw_text, lw_failed = K.made(e, "flat.rooms.living.width", 1)
      cost_text, cost_failed = K.made(e, "flat.area * 2400", 1)
      @test !ta_failed && occursin("m²", ta_text)
      @test !la_failed && occursin("m²", la_text)
      @test !rc_failed && rc_text == "3"
      @test !lw_failed && occursin("m", lw_text)
      @test !cost_failed && !isempty(cost_text)

      # Ladder's sheet evaluator works with the single structured binding
      sheet_res = tally([("Build", "flat.area / m^2 * 2400"), ("Share", "flat.rooms.living.area / flat.area"), ("Doors", "flat.doors")]; given=bnames)
      @test all(r -> !r.failed, sheet_res)

      # block_tables! populates the Rooms schedule table via page_tables(e)
      tbls = K.page_tables(e)
      room_tbl_idx = findfirst(tb -> tb.first == s && tb.last == t, tbls)
      @test room_tbl_idx !== nothing
      room_tbl = tbls[room_tbl_idx]
      @test room_tbl.headed == true
      @test room_tbl.rows[1] == ["Room", "Width", "Depth", "Area", "Doors", "Windows"]
      @test length(room_tbl.rows) == 4  # header + 3 rooms
      @test any(r -> r[1] == "Living", room_tbl.rows[2:end])

      # block_html embeds compiled SVG
      html_out = K.block_html(e, "archlang", s, t)
      @test html_out isa String
      @test occursin("<div class=\"archlang-plan\">", html_out)
      @test occursin("<svg", html_out)

      # Simulated drag commit writes edited dimension back into Markdown buffer with undo support
      @test v.on_commit_source !== nothing
      dragged_src = replace(v.source, "4600x4000" => "5000x4000")
      v.on_commit_source(dragged_src)
      @test any(l -> occursin("5000x4000", l), e.buf.lines[s+1:t-1])

      K.undo!(e.buf)
      @test any(l -> occursin("4600x4000", l), e.buf.lines[s+1:t-1])

      # Fullscreen protocol, keyboard_part, & jump_to_line! stepping down to raw Markdown
      @test K.can_fill(v) == true
      @test K.keyboard_part(v) === v.canvas
      K.full!(v, true)
      @test v.full == true && v.canvas.full == true
      jump_to_line!(v, 3)
      @test v.full == false
      @test e.plain == true
      @test e.buf.caret[1] == s + 3
      K.page_level!(e)
      @test e.plain == false

      # Duplicate room label deduplication, single-room trailing comma, and empty-title fallback in plan_block_names
      dup_res = PlanResult(
        ok=true,
        title="",
        total_area_m2=24.0,
        net_area_m2=22.0,
        room_count=2,
        rooms=[
          RoomInfo(id="b1", label="Bedroom", w=4000.0, h=3000.0, area_m2=12.0),
          RoomInfo(id="b2", label="Bedroom", w=4000.0, h=3000.0, area_m2=12.0),
        ],
      )
      dup_names = ArchLang.plan_block_names(dup_res)
      @test length(dup_names) == 1 && dup_names[1][1] == "plan"
      dup_sheet = tally([("B1", "plan.rooms.bedroom.area"), ("B2", "plan.rooms.bedroom_2.area")]; given=dup_names)
      @test all(r -> !r.failed, dup_sheet)

      one_room = PlanResult(
        ok=true,
        title="Cabin",
        total_area_m2=16.0,
        net_area_m2=14.5,
        room_count=1,
        rooms=[RoomInfo(id="main", label="Main", w=4000.0, h=4000.0, area_m2=16.0)],
      )
      one_names = ArchLang.plan_block_names(one_room)
      @test length(one_names) == 1 && one_names[1][1] == "cabin"
      one_sheet = tally([("A", "cabin.rooms.main.area"), ("N", "length(cabin.rooms)")]; given=one_names)
      @test all(r -> !r.failed, one_sheet)

      empty_rooms = PlanResult(ok=true, title="Shell", total_area_m2=0.0, net_area_m2=0.0, room_count=0, rooms=RoomInfo[])
      empty_names = ArchLang.plan_block_names(empty_rooms)
      @test length(empty_names) == 1 && empty_names[1][1] == "shell"
      empty_sheet = tally([("N", "length(shell.rooms)")]; given=empty_names)
      @test all(r -> !r.failed, empty_sheet)

      # arch_block_lang resolves ```arch accurately via :block_registry even when lines shift above
      arch_md = joinpath(dir, "short_fence.md")
      write(arch_md, "# Short\n\n```arch\n$plan_src\n```\n")
      e_short = K.build_editor(arch_md)
      s2 = findfirst(==("```arch"), e_short.buf.lines)
      t2 = findnext(==("```"), e_short.buf.lines, s2 + 1)
      v_short = K.block_view(e_short, "arch", 1)
      v_short.first, v_short.last = s2, t2
      # Insert lines above without updating v_short.first so e_short.buf.lines[v_short.first] is no longer the fence
      K.edit!(e_short.buf, (1, 0), (1, 0), "Preamble 1\nPreamble 2\nPreamble 3\n")
      @test e_short.buf.lines[v_short.first] != "```arch"
      @test ArchViewIntegration.arch_block_lang(e_short, v_short) == "arch"

      # finish_arch! in Markdown archlang block mode updates buffer cleanly without trailing blank line
      rough_md = joinpath(dir, "rough_block.md")
      write(rough_md, """
# Rough Block

```archlang
plan "RoughBlock" {
  room id=a at (0, 0) size 4000x3500 label "Living"
  room id=b right-of a size 3000x3500 label "Kitchen"
}
```
""")
      e_rmd = K.build_editor(rough_md)
      fin_md = ArchLang.finish_arch!(e_rmd)
      @test fin_md.changed == true
      s3 = findfirst(==("```archlang"), e_rmd.buf.lines)
      t3 = findnext(==("```"), e_rmd.buf.lines, s3 + 1)
      @test s3 !== nothing && t3 !== nothing
      @test !isempty(strip(e_rmd.buf.lines[t3 - 1]))  # no spurious blank line before closing fence
      @test join(e_rmd.buf.lines[s3+1:t3-1], "\n") == rstrip(fin_md.source, '\n')

      # Readonly guard in Markdown block mode does not mutate view or buffer
      e_rmd.buf.fixed = true
      v_rmd = ArchLang.active_arch_view(e_rmd)
      before_lines = copy(e_rmd.buf.lines)
      before_src = v_rmd.source
      ro_res = ArchLang.finish_arch!(e_rmd)
      @test ro_res.changed == false
      @test e_rmd.buf.lines == before_lines
      @test v_rmd.source == before_src
      e_rmd.buf.fixed = false

      # drain_cmd_deps_install! refreshes Markdown ArchView blocks in :block_registry too
      v_short.deps_ok = false
      v_short.runtime_ok = false
      lock(ArchViewIntegration.CMD_DEPS_LOCK) do
        ArchViewIntegration.CMD_DEPS_PENDING[] = (true, "ok")
      end
      ArchViewIntegration.drain_cmd_deps_install!(e_short)
      @test v_short.deps_ok === nothing || v_short.deps_ok == true
    finally
      rm(dir, recursive=true, force=true)
    end
  end

  @testset "palette commands, works_here, new_floor_plan!, finish_arch!, export_arch!" begin
    for cmd_name in (:export_arch, :lint_arch, :finish_arch, :new_floor_plan, :install_archlang_compiler)
      @test haskey(K.COMMANDS, cmd_name)
    end

    # ArchExportFormat palette protocol
    e_tmp = K.Editor()
    choices = K.choices_for(ArchLang.ArchExportFormat, e_tmp)
    @test length(choices) == 5
    @test K.typed_as(ArchLang.ArchExportFormat, "svg") == choices[1]
    @test K.typed_as(ArchLang.ArchExportFormat, "GLB") == choices[5]
    @test K.typed_as(ArchLang.ArchExportFormat, "unknown") === nothing
    @test K.worded(choices[1]) == "SVG"
    @test !isempty(K.sidenote(choices[1]))

    dir = mktempdir()
    try
      plain_md = joinpath(dir, "plain.md")
      write(plain_md, "# Just notes\n\nNo floor plans here.\n")
      e = K.build_editor(plain_md)
      @test !K.works_here(e, Val(:export_arch))
      @test !K.works_here(e, Val(:lint_arch))
      @test !K.works_here(e, Val(:finish_arch))

      # new_floor_plan! creates .arch file and opens it at :file view
      created = ArchLang.new_floor_plan!(e, "Guest Cottage")
      @test isfile(created)
      @test endswith(created, "Guest Cottage.arch")
      @test e.buf.path == created
      @test e.buf.view == :file
      @test K.works_here(e, Val(:export_arch))
      @test K.works_here(e, Val(:lint_arch))
      @test K.works_here(e, Val(:finish_arch))

      # lint_arch! shows the checks in the list of the plan's parts and compiles
      v = ArchLang.lint_arch!(e)
      @test v isa ArchLang.ArchView
      @test browsing(v) && !("Checks" in v.closed)
      @test wait_for(() -> v.result !== nothing && v.result.ok; on_tick=() -> K.EACH_FRAME[:archlang](e))

      # export_arch! exports SVG and GLB beside the .arch file
      svg_fmt = K.typed_as(ArchLang.ArchExportFormat, "svg")
      svg_out = ArchLang.export_arch!(e, svg_fmt)
      @test wait_for(() -> v.exporting == 0 && v.last_export !== nothing && v.last_export.path == svg_out;
                     on_tick=() -> K.EACH_FRAME[:archlang](e))
      @test v.last_export.ok == true
      @test isfile(svg_out) && occursin("<svg", read(svg_out, String))

      glb_fmt = K.typed_as(ArchLang.ArchExportFormat, "glb")
      glb_out = ArchLang.export_arch!(e, glb_fmt)
      @test wait_for(() -> v.exporting == 0 && v.last_export !== nothing && v.last_export.path == glb_out;
                     on_tick=() -> K.EACH_FRAME[:archlang](e))
      @test v.last_export.ok == true
      @test isfile(glb_out) && read(glb_out)[1:4] == Vector{UInt8}("glTF")

      # finish_arch! runs auto-finisher on a minimal plan missing walls/doors/windows
      rough_path = joinpath(dir, "rough.arch")
      rough_src = """
plan "Rough" {
  room id=a at (0, 0) size 4000x3500 label "Living"
  room id=b right-of a size 3000x3500 label "Kitchen"
}
"""
      write(rough_path, rough_src)
      K.open!(e, rough_path)
      v_rough = K.page_view(e, FS.File(rough_path))
      @test wait_for(() -> v_rough.result !== nothing; on_tick=() -> K.EACH_FRAME[:archlang](e))
      fin = ArchLang.finish_arch!(e)
      @test fin.changed == true
      @test fin.changes_count > 0
      @test v_rough.source == fin.source
      @test v_rough.dirty == true

      # finish_arch! in .arch :text mode edits e.buf cleanly without sticking hidden ArchView dirty
      rough_txt_path = joinpath(dir, "rough_text.arch")
      write(rough_txt_path, rough_src)
      K.open!(e, rough_txt_path)
      v_rt = K.page_view(e, FS.File(rough_txt_path))
      @test !K.page_edited(e, FS.File(rough_txt_path))
      K.file_level!(e, :text)
      @test e.buf.view == :text
      @test ArchLang.has_active_arch(e) == true
      fin_txt = ArchLang.finish_arch!(e)
      @test fin_txt.changed == true
      @test join(e.buf.lines, "\n") == fin_txt.source
      @test !K.page_edited(e, FS.File(rough_txt_path))  # hidden ArchView NOT stuck dirty!
      K.undo!(e.buf)
      @test join(e.buf.lines, "\n") == rstrip(rough_src, '\n') || join(e.buf.lines, "\n") == rough_src
      @test !K.page_edited(e, FS.File(rough_txt_path))

      # has_active_arch and active_arch_view are false/nothing in :hex and :bits views
      K.file_level!(e, :hex)
      @test e.buf.view == :hex
      @test !ArchLang.has_active_arch(e)
      @test ArchLang.active_arch_view(e) === nothing
      @test !K.works_here(e, Val(:finish_arch))
      K.file_level!(e, :bits)
      @test e.buf.view == :bits
      @test !ArchLang.has_active_arch(e)
      @test ArchLang.active_arch_view(e) === nothing

      # arch_file_preview deduplication & error stop on broken .arch file
      ArchViewIntegration.clear_preview_jobs!()
      broken_path = joinpath(dir, "broken.arch")
      broken_src = "plan \"Broken\" { room id=bad size ??? }\n"
      write(broken_path, broken_src)
      broken_o = FS.File(broken_path)
      broken_key = (broken_path, ArchEngine.source_hash(broken_src))
      notes_b = String[]
      @test K.file_preview(K.Breadcrumb(), broken_o, w -> push!(notes_b, w)) === nothing
      st1 = ArchViewIntegration.get_preview_job(broken_key)
      @test st1 isa Tuple && st1[1] === :error
      # Second call short-circuits cleanly using cached error status without retrying
      @test K.file_preview(K.Breadcrumb(), broken_o, w -> push!(notes_b, w)) === nothing
      @test ArchViewIntegration.get_preview_job(broken_key) == st1

      # arch_file_preview cache-eviction recovery: :done in PREVIEW_JOBS + evicted COMPILE_CACHE re-compiles cleanly
      valid_prev_path = joinpath(dir, "evict_prev.arch")
      valid_prev_src = ArchLang.starter_plan("Evict")
      write(valid_prev_path, valid_prev_src)
      valid_prev_o = FS.File(valid_prev_path)
      valid_prev_key = (valid_prev_path, ArchEngine.source_hash(valid_prev_src))
      notes_v1 = String[]
      node_v1 = K.file_preview(K.Breadcrumb(), valid_prev_o, w -> push!(notes_v1, w))
      @test node_v1 !== nothing
      @test ArchViewIntegration.get_preview_job(valid_prev_key) === :done
      ArchEngine.clear_caches!()
      notes_v2 = String[]
      node_v2 = K.file_preview(K.Breadcrumb(), valid_prev_o, w -> push!(notes_v2, w))
      @test node_v2 !== nothing
      @test !isempty(notes_v2) && occursin("m²", notes_v2[1])

      # lint_arch! from .arch :text view switches to :file view so user sees the checks
      K.open!(e, valid_prev_path)
      K.file_level!(e, :text)
      @test e.buf.view == :text
      v_linted = ArchLang.lint_arch!(e)
      @test e.buf.view == :file
      @test browsing(v_linted) && !("Checks" in v_linted.closed)

      # Re-entrant install_archlang_compiler! guard does not overwrite pending result or start twice
      prev_active = ArchViewIntegration.CMD_DEPS_ACTIVE[]
      prev_pending = ArchViewIntegration.CMD_DEPS_PENDING[]
      try
        ArchViewIntegration.CMD_DEPS_ACTIVE[] = true
        ArchViewIntegration.CMD_DEPS_PENDING[] = (:sentinel, "keep")
        @test ArchLang.install_archlang_compiler!(e) == false
        @test ArchViewIntegration.CMD_DEPS_PENDING[] == (:sentinel, "keep")
      finally
        ArchViewIntegration.CMD_DEPS_ACTIVE[] = prev_active
        ArchViewIntegration.CMD_DEPS_PENDING[] = prev_pending
      end

      # Read-only .arch file: arch_leave_file! and save_arch! catch write error without throwing SystemError
      ro_path = joinpath(dir, "readonly.arch")
      write(ro_path, ArchLang.starter_plan("ReadOnly"))
      chmod(ro_path, 0o444)
      try
        K.open!(e, ro_path)
        v_ro = K.page_view(e, FS.File(ro_path))
        set_source!(v_ro, replace(v_ro.source, "4600x4000" => "4800x4000"); immediate=false, from_disk=false)
        @test K.page_edited(e, FS.File(ro_path)) == true
        # save_arch! catches permission error cleanly
        @test save_arch!(v_ro) === v_ro
        # Stepping :file -> :text calls arch_leave_file! without throwing
        K.file_level!(e, :text)
        @test e.buf.view == :text
      finally
        chmod(ro_path, 0o644)
      end

      # Runtime svg_cache_dir() resolves dynamically under tempdir()
      @test startswith(svg_cache_dir(), tempdir())
    finally
      rm(dir, recursive=true, force=true)
    end
  end

  @testset "AT_QUIT stops worker cleanly" begin
    @test ArchLang.running()
    K.AT_QUIT[:archlang]()
    @test !ArchLang.running()
  end
finally
  ArchLang.stop_worker!()
end
@test !ArchLang.running()
