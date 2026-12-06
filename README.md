# ArchLang.lad

Interactive **ArchLang** architectural floor plan extension for [Ladder](https://github.com/jkroso/Ladder).

## Features

- **First-class `.arch` files** — Opens `.arch` files directly in a live 2D/3D architectural viewer, with full Ladder view-level navigation (`⌘E` between Floor Plan, syntax-highlighted Text, Hex, and Bits) and crisp breadcrumb thumbnails.
- **Embedded Markdown blocks** — Write ```` ```archlang ```` or ```` ```arch ```` fenced blocks inside any Markdown document, or insert a starter plan via **Insert → Floor Plan**.
- **Interactive 2D & 3D Views** — Pan/zoom 2D architectural SVG plans with hover inspection, double-click jump-to-source, and drag-to-resize room handles that surgically rewrite `size WxH` expressions (preserving units and `⌘Z` undo). Switch to **3D** for on-demand interactive glTF/GLB previews.
- **Live Lint & Room Inspector** — Inspect errors, warnings, and room schedules directly in slide-out drawers with click-to-jump navigation.
- **Ladder Sheets, Inline Sums & Tables** — Compiled ```` ```archlang ```` blocks expose all live metrics under a single `NamedTuple` named after the plan title (e.g. `studio` for `plan "Studio"`): `studio.area`, `studio.net_area`, `studio.doors`, `studio.windows`, and `studio.rooms.<room>.(area|net_area|width|depth|doors|windows)` for inline sums (e.g. `` !`studio.area` ``) and `sheet` blocks, plus a structured room schedule table for charts and queries.
- **Works with Ladder's agent** — When the window shows a plan, the agent beside it gets functions that read the plan (`plan`, `rooms`, `openings`, `furniture`, `walls`, `checks`, `parameters`, `source`) and change it in the window as the Properties panel does (`size!`, `property!`, `remove!`, `set!`, `finish!`, …), with `⌘Z` to take each change back. `reference(shown)` gives the agent ArchLang's own skill and its one-page language spec: see `agent.jl`. `skill/` is a copy of those files from `@chanmeng666/archlang` 1.71.1 (MIT). To update it, copy the same files from a newer `worker/node_modules`: see `skill/README.md`.
- **Exports & Commands** — Command palette support for **Export Arch** (`SVG`, `DXF`, `PDF`, `PNG`, `GLB`), **Lint Arch**, **Finish Arch** (auto-fixer), **New Floor Plan**, and **Install ArchLang Compiler**.
- **Zero-cost startup** — The persistent Node.js/Bun compiler worker spawns lazily on the first `.arch` file or `archlang` block, never at Ladder startup.

## Thermal model (experimental)

`thermal.jl` turns a compiled plan into a thermal network: one temperature for each room, and a path for heat through each wall, window, door, roof and floor. It is the physics of Dyad's [ThermalHouseDemo](https://github.com/DyadLang/DyadDemos/tree/main/ThermalHouseDemo), with a lump for each room, and it reproduces that demo's recorded result. It needs no solver package. Ladder's window does not show it yet.

```julia
house = House(compile_sync(source))            # or House(plan; construction=Construction(wall=0.3))
design_load(house; inside=20, outside=5)       # the heater each room needs, in W
winter = DesignDay(latitude=-37.8, day=172, low=5, high=13)
run = simulate(house, winter; warmup=8, heat_to=20, gains=4.0)
run.temperature                                # °C, a row for each minute and a column for each room
energy(run).heating                            # kWh of heat for the day
```

`Construction` holds the insulation, glass, air leaks and stored heat. `DesignDay` is one clear day that repeats, and `Steady` is one outdoor temperature. The plan gives the rest: room sizes and heights, shared and outside walls, openings, which way each window faces (`north`), and the eave above it (`roof overhang`).

## A year in EnergyPlus (experimental)

`energyplus.jl` writes a compiled plan as an [EnergyPlus](https://energyplus.net) model, runs a year of weather through it, and returns the result as one object. EnergyPlus is the US Department of Energy's building energy program. It must be installed: the code looks for it in `ENV["ENERGYPLUS"]`, on the `PATH`, and in the Applications folders.

```julia
year = energyplus(source, "Melbourne.epw"; climate_zone=6)  # the plan's text and a weather file
loads(year)             # (heating, cooling) in MJ for each m² of heated and cooled floor
year.heating            # MJ for the year, an entry for each room
year.temperature        # °C, a row for each hour and a column for each room
year.notes              # what the model had to guess
year.folder             # EnergyPlus's own files: eplustbl.htm is its report
passes(year, reference) # is each load no more than the reference house's?
```

The model has a zone for each room, a roof space over the ceilings, a concrete slab on the ground with each room's floor covering, eaves that shade the windows, and windows that open when the room is warm and the outside air is cooler.

The model runs the house the way Australia's National Construction Code 2022 sets out in H6V2, "Verification using a reference building": its thermostat settings, hours of heating and cooling, occupants, and heat from lights, cooking and appliances. That method compares the house as designed with a reference house. The reference house has the same plan and the code's own insulation and glazing. A building surveyor must accept the method, and NSW does not use it. EnergyPlus is not NatHERS software, so it gives no star rating.

A plan sets its own fabric with parameters that have the names of `Fabric`'s fields, like `let wall_r = 2.5` and `let window_u = 4.0`. The weather file and the climate zone are not part of the plan. A room's `uses` say whether the code counts it as a bedroom, another habitable room, or a room with no heating.

### The reference house

`reference.jl` works out the reference house from the tables of the ABCB Housing Provisions 2022, Parts 13.2 and 13.3. It covers climate zone 7 only, for a house of one storey on a slab.

```julia
v = verify(source, "Canberra.epw")  # runs the house as designed and the reference house
v.heating, v.cooling                # is each load no more than the reference house's?
v.passes                            # true when both are
v.fabric                            # the reference house's insulation and glazing
loads(v.designed), loads(v.reference)
```

`report("house.md", source, "Canberra.epw")` runs both houses and writes a page for a building surveyor. The page has the result, the site, what each house is built from and where the code gives each reference value, the glazing sums with a row for each window, each room's loads, and the choices that the code leaves open. A folder beside the page gets the model that EnergyPlus got and EnergyPlus's own report, for each house.

Check the tables in `reference.jl` against the code before you rely on a result. The file's comments say which choices are mine and not the code's, such as one glass for every window of the reference house.

### In a Ladder page

A page with a weather file gives its plan a year. The plan then has `heating` and `cooling` for the page's sums, in MJ for the year. So does each room.

````
```sheet
Weather file = "canberra.epw"
Climate zone = 7
Each m2 = house.heating / house.heated_area
Passes = house.heating <= house.reference.heating && house.cooling <= house.reference.cooling
```
````

`examples/year.md` is the example house with its year. Its weather comes from the web, through a `load` block.

- `Weather file` is the path of a weather file in EnergyPlus's EPW format, from the page's folder.
- With no `Weather file`, the weather is what the page's first `load` block with a weather file's web address gets: `from: https://…/Canberra.epw`.
- `Climate zone` is the code's climate zone. With climate zone 7, the plan also has `reference.heating` and `reference.cooling`.
- A sheet can also set any field of `Fabric` by name (`Wall r`, `Ceiling r`, `Window u`, `Window shgc`, `Slab`, `Air changes`, …), with units (`2.5m²*K/W`, `4.0W/m²/K`, `100mm`, `0.75/hr`) or plain SI numbers.
- EnergyPlus runs in the background when the plan or one of these values changes. The plan keeps its last loads until the new ones arrive.

## Installation in Ladder

1. Open Ladder's command palette (`⌘⇧P`) and run **Install Extension**.
2. Choose **ArchLang.lad** (`jkroso/ArchLang.lad`), or add it under `## Extensions` in your Ladder `startup.md`.

## Requirements

- **Node.js** (or **Bun**) available in `PATH`, `/opt/homebrew/bin`, or `/usr/local/bin`.
- Worker npm dependencies (`@chanmeng666/archlang` and `@chanmeng666/archlang-3d`) in `worker/node_modules`. If not yet installed, click **Install ArchLang Compiler** in the banner or run the **Install ArchLang Compiler** command from the command palette.
