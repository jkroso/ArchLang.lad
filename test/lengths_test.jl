@use Test: @testset, @test
@use "../lengths" Typed read_length set_length length_code size_spans clause_span julia_code archlang kept_codes keep_code

const PLAN = """
plan "Lengths" {
  room id=living at (0, 0) size 4.6m x 4m label "Living"
  window on living.top at center width 1200
  furniture sofa in living anchor left flush size 900x2000 rotate 270
}
"""

"Where the statement whose line has `words` is: from and to, counted from 0, as ArchLang gives a span"
span_of(src, words) = begin
  r = findfirst(words, src)
  from = first(r) - 1
  while from > 0 && src[from] != '\n'; from -= 1 end
  to = something(findnext('\n', src, first(r)), ncodeunits(src) + 1) - 1
  (from, to)
end

line_with(src, words) = only(l for l in split(src, '\n') if occursin(words, l))

@testset "lengths are Julia code" begin
  @testset "what typed code puts in the file" begin
    # ArchLang reads these as the same length, so the file keeps the code
    @test read_length("1.2m") == Typed("1.2m", nothing, 1200.0)
    @test read_length("900mm") == Typed("900mm", nothing, 900.0)
    @test read_length("1m + 20cm") == Typed("1m + 20cm", nothing, 1200.0)
    @test read_length("(1m + 2m)/2") == Typed("(1m + 2m)/2", nothing, 1500.0)
    @test read_length("sqrt(2)*1m").text == "sqrt(2)*1m"
    # ArchLang's text isn't what was typed, so a comment keeps the code
    @test read_length("1m+20cm") == Typed("1m + 20cm", nothing, 1200.0)
    @test read_length("6inch") == Typed("6in", nothing, 152.4)
    @test read_length("7ft + 1inch") == Typed("7ft + 1in", nothing, 2159.0)
    @test read_length("2*m") == Typed("2m", "2*m", 2000.0)
    # ArchLang reads it another way, or can't read it: the file gets the number
    @test read_length("2 + 3cm") == Typed("50", "2 + 3cm", 50.0)
    @test read_length("π*300mm") == Typed("942.5", "π*300mm", 300π)
    @test read_length("1km") == Typed("1000000", "1km", 1e6)
    # Code that isn't a length says why
    @test startswith(read_length("2 +"), "ParseError")
    @test startswith(read_length("\"x\""), "Needs a length")
    @test startswith(read_length(""), "Type a length")
    # As in Julia, a number with no unit isn't a length
    @test read_length("900") == "Needs a unit, like 900mm"
  end

  @testset "ArchLang's text as Julia code" begin
    @test julia_code("6in") == "6inch"
    @test julia_code("12ft6in") == "(12ft + 6inch)"
    @test julia_code("1m + 20cm") == "1m + 20cm"
    @test archlang(Meta.parse("1.2m*3")).text == "1.2m*3"
    @test archlang(Meta.parse("-(1m + 2m)")).text == "-(1m + 2m)"
    @test archlang(Meta.parse("1m - (2m - 1m)")).text == "1m - (2m - 1m)"
    @test archlang(Meta.parse("foo(1m)")) === nothing
  end

  @testset "where a length is in a statement" begin
    s, e = span_of(PLAN, "window on")
    sp = clause_span(PLAN, s, e, "width")
    @test PLAN[sp[1]+1:sp[2]] == "1200"
    s, e = span_of(PLAN, "furniture sofa")
    w, h = size_spans(PLAN, s, e)
    @test PLAN[w[1]+1:w[2]] == "900" && PLAN[h[1]+1:h[2]] == "2000"
    s, e = span_of(PLAN, "room id=living")
    w, h = size_spans(PLAN, s, e)
    @test PLAN[w[1]+1:w[2]] == "4.6m" && PLAN[h[1]+1:h[2]] == "4m"
    # A sum ends where a clause's word follows a number
    src = replace(PLAN, "width 1200" => "width 1m + 20cm sill 3ft")
    s, e = span_of(src, "window on")
    sp = clause_span(src, s, e, "width")
    @test src[sp[1]+1:sp[2]] == "1m + 20cm"
    sp = clause_span(src, s, e, "sill")
    @test src[sp[1]+1:sp[2]] == "3ft"
    @test clause_span(src, s, e, "head") === nothing
  end

  @testset "the file keeps the code" begin
    s, e = span_of(PLAN, "window on")
    src = set_length(PLAN, s, e, "width", :width, read_length("2 + 3cm"))
    @test line_with(src, "window on") == "  window on living.top at center width 50  # Julia: width: 2 + 3cm = 50"
    s, e = span_of(src, "window on")
    @test length_code(src, s, e, "width", :width) == "2 + 3cm"
    # A second length joins the comment, and a clause that wasn't there is added
    src = set_length(src, s, e, "head", :head, read_length("2 + 2m"))
    @test line_with(src, "window on") == "  window on living.top at center width 50 head 4000  # Julia: width: 2 + 3cm = 50; head: 2 + 2m = 4000"
    s, e = span_of(src, "window on")
    @test length_code(src, s, e, "head", :head) == "2 + 2m"
    @test length_code(src, s, e, "sill", :sill) === nothing
    # A length that ArchLang reads as it is takes its code out of the comment
    src = set_length(src, s, e, "width", :width, read_length("1.2m"))
    @test line_with(src, "window on") == "  window on living.top at center width 1.2m head 4000  # Julia: head: 2 + 2m = 4000"
    s, e = span_of(src, "window on")
    src = set_length(src, s, e, "head", :head, read_length("2100mm"))
    @test line_with(src, "window on") == "  window on living.top at center width 1.2m head 2100mm"
    # A length changed by hand shows the file's own text, and not the comment's code
    hand = replace(PLAN, "width 1200" => "width 70  # Julia: width: 2 + 3cm = 50")
    s, e = span_of(hand, "window on")
    @test length_code(hand, s, e, "width", :width) == "70mm"
    # A comment of the person's own stays
    own = replace(PLAN, "width 1200" => "width 1200  # over the sink")
    s, e = span_of(own, "window on")
    own = set_length(own, s, e, "width", :width, read_length("2 + 3cm"))
    @test line_with(own, "window on") == "  window on living.top at center width 50  # over the sink; Julia: width: 2 + 3cm = 50"
    s, e = span_of(own, "window on")
    own = set_length(own, s, e, "width", :width, read_length("1m"))
    @test line_with(own, "window on") == "  window on living.top at center width 1m  # over the sink"
  end

  @testset "a side of a size" begin
    s, e = span_of(PLAN, "furniture sofa")
    src = set_length(PLAN, s, e, :w, :width, read_length("1m - 10cm"))
    @test occursin("size 1m - 10cm x 2000 rotate 270", src)
    s, e = span_of(src, "furniture sofa")
    @test length_code(src, s, e, :w, :width) == "1m - 10cm"
    @test length_code(src, s, e, :h, :depth) == "2000mm"
    # Two plain numbers stay as tight as they were
    s, e = span_of(PLAN, "furniture sofa")
    @test occursin("size 950x2000 rotate", set_length(PLAN, s, e, :w, :width, Typed("950", nothing, 950.0)))
    s, e = span_of(PLAN, "room id=living")
    src = set_length(PLAN, s, e, :h, :depth, read_length("2 + 3cm"))
    @test line_with(src, "room id=living") == "  room id=living at (0, 0) size 4.6m x 50 label \"Living\"  # Julia: depth: 2 + 3cm = 50"
  end

  @testset "the comment's own parts" begin
    @test kept_codes("# Julia: width: 2 + 3cm = 50; sill: 3ft = 914.4") ==
      ("#", ["width" => ("2 + 3cm", "50"), "sill" => ("3ft", "914.4")])
    @test kept_codes("# a note") == ("# a note", Pair{String,Tuple{String,String}}[])
    # A comment that keeps nothing more goes, with the spaces before it
    src = "a width 50  # Julia: width: 2 + 3cm = 50\n"
    @test keep_code(src, 9, :width, nothing, "") == "a width 50\n"
  end
end
