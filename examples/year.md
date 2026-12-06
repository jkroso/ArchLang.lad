# The example house, with its year

The `load` block below gets a year of Canberra's weather from the web, so the plan has a year of heating and cooling. EnergyPlus runs it in the background, and it must be installed: get it from [energyplus.net](https://energyplus.net). The sums fill in after about 20 seconds the first time. Change the plan or a value in the sheets, and the sums change when the new year has run.

## Where the house is

The weather is a file in EnergyPlus's EPW format. This one is a typical year at Canberra Airport, from EnergyPlus's own store of weather files. A plan takes its weather from the first `load` block on the page that gets such a file.

```load
from: https://energyplus-weather.s3.amazonaws.com/southwest_pacific_wmo_region_5/AUS/AUS_ACT.Canberra.Airport.949260_RMY/AUS_ACT.Canberra.Airport.949260_RMY.epw
collapsed: yes
```

`Climate zone` is the building code's climate zone. Climate zone 7 also runs the code's reference house, which gives the plan `reference.heating` and `reference.cooling`.

```sheet
Climate zone = 7
```

## What the house is built from

Each row gives one of the house's insulation or glass values. Take a row out, and the house uses the example value.

```sheet
Wall r =      2.5m²*K/W
Ceiling r =   4.0m²*K/W
Window u =    4.0W/m²/K
Window shgc = 0.6
```

## The year

```sheet
Heating =           house.heating in kWh
Cooling =           house.cooling in kWh
Heated floor =      house.heated_area
Heating each m2 =   heating / house.heated_area
Cooling each m2 =   cooling / house.heated_area
Reference heating = house.reference.heating / house.heated_area
Reference cooling = house.reference.cooling / house.heated_area
Living room =       house.rooms.living.heating
```

```check
house.heating <= house.reference.heating
house.cooling <= house.reference.cooling
```
## Plan

```archlang
# ArchLang floor plan — Three-Bedroom H-Plan Courtyard Dwelling
plan "House" {
  # ---- parameters: the Brief sheet on the page gives each one its value -----
  let bedroom_width  = 3.1m
  let wall_height    = 2.7m
  let exterior_wall  = 200mm
  let partition_wall = 110mm
  let eaves          = 600mm
  let deck_depth     = 2.4m

  units mm
  height wall_height
  grid 10
  paper A2 landscape
  scale 1:50
  north up
  dims auto all
  schedule rooms
  legend

  site { street south hemisphere south }

  # ---- west pavilion: parents' retreat & laundry (x: 0..4.4m, y: 0..9.7m) ---
  room id=master    at (0, 0)                      size 4.4m x 4.5m label "Master Bedroom" uses bedroom
  room id=ensuite   below master    align left     size 2.4m x 2.8m label "Ensuite"        uses bath
  room id=west_hall right-of ensuite align top     size 2.0m x 1.4m label "Master Hall"    uses hall circulation
  room id=wir       below west_hall align left     size 2.0m x 1.4m label "Walk-in Robe"   uses storage
  room id=laundry   below ensuite   align left     size 4.4m x 2.4m label "Laundry"        uses utility

  # ---- central bridge: living, kitchen & entry (x: 4.4..11.4m, y: 2.1..8.5m)
  room id=living    at (4.4m, 2.1m)                size 7.0m x 3.8m label "Living"         uses living dining
  room id=kitchen   below living    align left     size 4.4m x 2.6m label "Kitchen"        uses kitchen
  room id=entry     right-of kitchen align top     size 2.6m x 2.6m label "Entry"          uses entry

  # ---- east pavilion: secondary bedrooms, bath & study (from x: 11.4m, two bedrooms wide)
  room id=bed2      at (11.4m, 0)                  size bedroom_width x 4.5m     label "Bedroom 2" uses bedroom
  room id=bed3      right-of bed2   align top      size bedroom_width x 4.5m     label "Bedroom 3" uses bedroom
  room id=hall      below bed2      align left     size 2 * bedroom_width x 1.4m label "East Hall" uses hall circulation
  room id=bath      below hall      align left     size bedroom_width x 3.8m     label "Main Bath" uses bath
  room id=study     right-of bath   align top      size bedroom_width x 3.8m     label "Study"     uses office

  # ---- framed courtyards ----------------------------------------------------
  outdoor id=deck  deck  at (4.5m, 2.0m - deck_depth) size 6.8m x deck_depth label "Alfresco Courtyard"
  outdoor id=porch patio at (4.5m, 8.6m)              size 6.8m x 1.3m       label "Arrival Court"

  # ---- walls & eaves --------------------------------------------------------
  walls from rooms exterior exterior_wall partition partition_wall
  roof overhang eaves

  # ---- doors & openings -----------------------------------------------------
  door id=d_front   on entry.bottom  at center          width 1000 swing into entry
  door id=d_deck    sliding on living.top at 2200 from start width 2600 slide right

  opening id=o_entry     between entry   and living    at center width 1400
  opening id=o_kitchen   between kitchen and living    at center width 2600
  opening id=o_west_hall between living  and west_hall at center width 1000
  opening id=o_east_hall between living  and hall      at center width 1000

  door id=d_master  between west_hall and master  at 700 from end   width 850 hinge left  swing into master
  door id=d_ensuite between west_hall and ensuite at center         width 800 hinge right swing into ensuite
  opening id=o_wir  between west_hall and wir     at center         width 900
  door id=d_laundry bifold between kitchen and laundry at center    width 800

  door id=d_bed2    between hall and bed2  at 750 from start width 850 hinge left  swing into bed2
  door id=d_bed3    between hall and bed3  at 750 from start width 850 hinge left  swing into bed3
  door id=d_bath    between hall and bath  at 800 from end   width 800 hinge left  swing into bath
  door id=d_study   between hall and study at 800 from start width 850 hinge left  swing into study

  # ---- windows --------------------------------------------------------------
  # North facade & Alfresco Courtyard
  window on master.top    at center          width 1600
  window on master.left   at 1150 from start width 1200
  window on master.right  at 1050 from start width 1200
  window on living.top    at 5400 from start width 1800
  window on bed2.top      at center          width 1400
  window on bed2.left     at 1050 from start width 1200
  window on bed3.top      at center          width 1400
  window on bed3.right    at 1450 from start width 1400

  # East, South & West facades
  window on hall.right     at center          width 900
  window on study.right    at center          width 1400
  window on study.bottom   at center          width 1400
  window on bath.bottom    at center          width 1000 sill 1400
  window on kitchen.bottom at 1200 from start width 1200 sill 1200
  window on laundry.bottom at center          width 1200 sill 1200
  window on laundry.left   at center          width 1000 sill 1200
  window on ensuite.left   at center          width 900  sill 1400

  # Courtyard window dimensions (recessed courtyard faces outside outer auto-chains)
  dim (4400, 450)->(4400, 1650)   offset 0
  dim (11400, 1650)->(11400, 450) offset 0

  # ---- furniture: living, kitchen & entry -----------------------------------
  furniture id=tv tv_unit against living.left offset 1200 size 1600x450
  furniture sofa          at (6600, 2600) size 900x2000 facing tv in living
  furniture id=t_dining table at (8700, 3500) size 1800x950 in living label "Dining"
  furniture chair    at (8950, 2900) size 450x450 facing t_dining in living
  furniture chair    at (9800, 2900) size 450x450 facing t_dining in living
  furniture chair    at (8950, 4550) size 450x450 facing t_dining in living
  furniture chair    at (9800, 4550) size 450x450 facing t_dining in living

  furniture kitchen_sink against kitchen.bottom offset 1250 size 900x600
  furniture counter      against kitchen.bottom offset 2050 size 700x600
  furniture stove        against kitchen.bottom offset 2700 size 600x600
  furniture counter      against kitchen.bottom offset 3300 size 600x600
  furniture fridge       against kitchen.right  offset 550  size 750x700
  furniture pantry       against kitchen.right  offset 1400 size 750x600

  furniture shoe_cabinet against entry.right    offset 1300 size 1100x350

  # ---- furniture: west pavilion (master suite & laundry) --------------------
  furniture double_bed against master.left offset 2700 size 1800x2000
  furniture nightstand against master.left offset 1450 size 500x450
  furniture nightstand against master.left offset 3950 size 500x450
  furniture dresser    against master.right offset 2900 size 1300x500

  furniture shower  in ensuite anchor bottom-left  flush size 900x900
  furniture wc      against ensuite.bottom offset 1500 size 400x700
  furniture basin   against ensuite.top    offset 1100 size 1100x500

  furniture wardrobe against wir.bottom offset 1000 size 1600x500

  furniture washer       against laundry.bottom offset 1000 size 600x600
  furniture dryer        against laundry.bottom offset 1600 size 600x600
  furniture laundry_sink against laundry.bottom offset 2200 size 600x600
  furniture counter      against laundry.bottom offset 3250 size 1500x600

  # ---- furniture: east pavilion (bedrooms, bath & study) --------------------
  furniture bed        against bed2.right  offset 2100 size 1500x2000
  furniture nightstand against bed2.right  offset 1000 size 450x450
  furniture wardrobe   against bed2.left   offset 2800 size 1400x600

  furniture bed        against bed3.left   offset 2100 size 1500x2000
  furniture nightstand against bed3.left   offset 1000 size 450x450
  furniture wardrobe   against bed3.right  offset 3350 size 1600x600

  furniture bathtub in bath anchor bottom-left  flush size 1700x750
  furniture shower  in bath anchor bottom-right flush size 900x900
  furniture basin   against bath.left  offset 1400 size 1100x500
  furniture wc      against bath.right offset 1600 size 400x700

  furniture id=study_desk desk against study.right offset 1900 size 1600x750
  furniture chair              at (study.right - 1550, 7575) size 450x450 facing study_desk in study
  furniture bookshelf       against study.left  offset 2200 size 1400x400

  title {
    project "3-Bed H-Plan Dwelling"
  }
}
```
