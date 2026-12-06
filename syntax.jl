# ArchLang syntax highlighting vocabulary derived from `@chanmeng666/archlang` KEYWORDS.

const ARCHLANG_CONTROL = """
plan component let theme title style import for if while else set strip level zone place axes
schedule legend site notes keep
"""

const ARCHLANG_ELEMENTS = """
wall room door window opening furniture dim column stair elevator escalator roof void outdoor
fence walls section
"""

const ARCHLANG_ATTRIBUTES = """
units grid paper scale north dims accTitle accDescr material angle at size polygon circle arc
radius width thickness label hinge swing slide open offset text close id flight landing winders
project drawn_by date number revision from as right-of left-of below above align gap uses floor
rotate against segment side on into near anchor inset flush mirror height faces clear dir street
hemisphere overhang rail boundary sill head except between and axis around facing containing
equal depth stacked levels fixed status sheet slab look datum ground
"""

const ARCHLANG_KEYWORDS = join((strip(ARCHLANG_CONTROL), strip(ARCHLANG_ELEMENTS), strip(ARCHLANG_ATTRIBUTES)), " ")

const ARCHLANG_LITERALS = String(strip("""
up down left right in out inward outward mm true false top middle bottom center corner centered
start end top-left top-right bottom-left bottom-right auto overall rooms openings all net cw ccw
major hinged sliding barn bifold pocket double glazed_sliding casement tilt tilt_turn A4 A3 A2
A1 A0 landscape portrait hidden living kitchen dining bedroom bath wc hall circulation storage
utility office entry south east west none front sides lawn planting paving deck gravel water
driveway patio balcony sand soil picket panel post garage hard soft advisory existing demolish
new
"""))

"Build a `Ladder.Language` definition for ArchLang (`.arch`, `archlang`, `arch`)."
archlang_language(Ladder) = Ladder.Language(ARCHLANG_KEYWORDS, ARCHLANG_LITERALS; comment="#", quotes="\"")

export ARCHLANG_KEYWORDS, ARCHLANG_LITERALS, archlang_language
