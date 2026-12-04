# ArchLang.lad

Interactive **ArchLang** architectural floor plan extension for [Ladder](https://github.com/jkroso/Ladder).

## Features

- **First-class `.arch` files** — Opens `.arch` files directly in a live 2D/3D architectural viewer, with full Ladder view-level navigation (`⌘E` between Floor Plan, syntax-highlighted Text, Hex, and Bits) and crisp breadcrumb thumbnails.
- **Embedded Markdown blocks** — Write ```` ```archlang ```` or ```` ```arch ```` fenced blocks inside any Markdown document, or insert a starter plan via **Insert → Floor Plan**.
- **Interactive 2D & 3D Views** — Pan/zoom 2D architectural SVG plans with hover inspection, double-click jump-to-source, and drag-to-resize room handles that surgically rewrite `size WxH` expressions (preserving units and `⌘Z` undo). Switch to **3D** for on-demand interactive glTF/GLB previews.
- **Live Lint & Room Inspector** — Inspect errors, warnings, and room schedules directly in slide-out drawers with click-to-jump navigation.
- **Ladder Sheets, Inline Sums & Tables** — Compiled ```` ```archlang ```` blocks expose all live metrics under a single `NamedTuple` named after the plan title (e.g. `studio` for `plan "Studio"`): `studio.area`, `studio.net_area`, `studio.doors`, `studio.windows`, and `studio.rooms.<room>.(area|net_area|width|depth|doors|windows)` for inline sums (e.g. `` !`studio.area` ``) and `sheet` blocks, plus a structured room schedule table for charts and queries.
- **Works with Ladder's agent** — When the window shows a plan, the agent beside it gets functions that read the plan (`plan`, `rooms`, `openings`, `furniture`, `walls`, `checks`, `parameters`, `source`) and change it in the window as the Properties panel does (`size!`, `property!`, `remove!`, `set!`, `finish!`, …), with `⌘Z` to take each change back. `reference(shown)` gives the agent ArchLang's own skill and its one-page language spec: see `agent.jl`. `skill/` is a copy of those files from `@chanmeng666/archlang` 1.70.0 (MIT). To update it, copy the same files from a newer `worker/node_modules`: see `skill/README.md`.
- **Exports & Commands** — Command palette support for **Export Arch** (`SVG`, `DXF`, `PDF`, `PNG`, `GLB`), **Lint Arch**, **Finish Arch** (auto-fixer), **New Floor Plan**, and **Install ArchLang Compiler**.
- **Zero-cost startup** — The persistent Node.js/Bun compiler worker spawns lazily on the first `.arch` file or `archlang` block, never at Ladder startup.

## Installation in Ladder

1. Open Ladder's command palette (`⌘⇧P`) and run **Install Extension**.
2. Choose **ArchLang.lad** (`jkroso/ArchLang.lad`), or add it under `## Extensions` in your Ladder `startup.md`.

## Requirements

- **Node.js** (or **Bun**) available in `PATH`, `/opt/homebrew/bin`, or `/usr/local/bin`.
- Worker npm dependencies (`@chanmeng666/archlang` and `@chanmeng666/archlang-3d`) in `worker/node_modules`. If not yet installed, click **Install ArchLang Compiler** in the banner or run the **Install ArchLang Compiler** command from the command palette.
