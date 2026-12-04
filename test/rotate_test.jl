# The Rotate menu of the panel of a piece of furniture.
# Run with:
#   KIP_FROZEN=1 julia -O0 --project=/Users/jake/Desktop/JuliaLang/Ladder /Users/jake/Desktop/JuliaLang/ArchLang.lad/test/rotate_test.jl

@use Test: @testset, @test
@use "../engine" => E
@use "../inspector" apply_property_edit

const PLAN = """
plan "Flat" {
  room id=living at (0, 0) size 4.6m x 4m label "Living"
  room id=bath right-of living size 3.2m x 1.8m label "Bath"
  walls from rooms exterior 200 partition 100
  furniture toilet in bath anchor bottom-right flush size 400x650
  furniture desk in living anchor top flush size 400x1200  # Julia: width: 2 * 200 = 400
}
"""

line_of(src, word) = String(strip(only(filter(l -> occursin(word, l), split(src, '\n')))))
part(r, category) = only(filter(f -> f.category == category, r.furniture))

"`src` with the Rotate menu of the part `category` set to `deg`, and its compiled plan"
rotated(src, category, deg) = begin
  r = E.compile_sync(src)
  out = apply_property_edit(src, r, :furniture, part(r, category).id, :rotate, deg)
  r2 = E.compile_sync(out)
  @test r2.ok
  out, part(r2, category)
end

@testset "Rotate" begin
  r = E.compile_sync(PLAN)
  @test r.ok
  toilet = part(r, "toilet")
  # With no rotate clause, ArchLang turns the toilet at the bottom wall to face the room
  @test toilet.rotate == 180.0

  @testset "0° is written, so the toilet turns" begin
    src, t = rotated(PLAN, "toilet", 0)
    @test line_of(src, "toilet") == "furniture toilet in bath anchor bottom-right flush size 400x650 rotate 0"
    @test t.rotate == 0.0
  end

  @testset "The rotation it has already changes nothing" begin
    src, _ = rotated(PLAN, "toilet", 180)
    @test src == PLAN
  end

  @testset "A quarter turn swaps the sides of the size" begin
    src, t = rotated(PLAN, "toilet", 90)
    @test line_of(src, "toilet") == "furniture toilet in bath anchor bottom-right flush size 650x400 rotate 90"
    @test t.rotate == 90.0 && (t.w, t.h) == (650.0, 400.0)
    # It stays flush in its corner
    @test t.x + t.w == toilet.x + toilet.w && t.y + t.h == toilet.y + toilet.h

    # A half turn keeps the sides, and the line keeps one rotate clause
    src, t = rotated(src, "toilet", 270)
    @test line_of(src, "toilet") == "furniture toilet in bath anchor bottom-right flush size 650x400 rotate 270"
    @test t.rotate == 270.0

    src, t = rotated(src, "toilet", 180)
    @test line_of(src, "toilet") == "furniture toilet in bath anchor bottom-right flush size 400x650 rotate 180"
    @test count("rotate", line_of(src, "toilet")) == 1
  end

  @testset "The code that a comment keeps goes with its side" begin
    src, t = rotated(PLAN, "desk", 90)
    @test line_of(src, "desk") == "furniture desk in living anchor top flush size 1200x400 rotate 90  # Julia: depth: 2 * 200 = 400"
    @test (t.w, t.h) == (1200.0, 400.0)
  end
end
