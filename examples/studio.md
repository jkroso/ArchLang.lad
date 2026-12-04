# Studio Floor Plan

Click any room below and drag its right or bottom edge handle to resize it live, switch between **2D** and **3D** views, or press `⌘E` to edit the raw ArchLang source.

```archlang
# ArchLang floor plan
plan "Studio" {
  room id=living at (0, 0) size 4.6m x 4m label "Living"
  room id=kitchen right-of living size 3.2m x 2.2m label "Kitchen"
  room id=bath below kitchen align left size 3.2m x 1.8m label "Bath"
  walls from rooms exterior 200 partition 100
  door on living.bottom at center width 900 swing inward
  opening between living and kitchen at center width 1400
  door between living and bath at center width 800
  window on living.top at center width 1800
  window on kitchen.top at center width 1200
  furniture sofa in living anchor left flush size 900x2000 rotate 270
  furniture counter in kitchen anchor right flush size 600x1400 rotate 90
  furniture kitchen_sink in kitchen anchor top flush size 600x500
  furniture stove in kitchen anchor bottom flush size 600x600 rotate 180
  furniture shower in bath anchor top-right flush size 900x900
  furniture toilet in bath anchor bottom flush size 400x650 rotate 180
  furniture sink in bath anchor top flush size 550x450
}
```

Total floor area: !`studio.area` across !`length(studio.rooms)` rooms (Living: !`studio.rooms.living.area`, Kitchen: !`studio.rooms.kitchen.area`, Bath: !`studio.rooms.bath.area`).

```julia
studio
```
## Cost Estimate

```sheet
Build rate =     2800AUD/m^2
Living fitout =  studio.rooms.living.area * Build rate
Kitchen fitout = studio.rooms.kitchen.area * 3600AUD/m^2
Bath fitout =    studio.rooms.bath.area * 4200AUD/m^2
Total estimate = Living fitout + Kitchen fitout + Bath fitout
```