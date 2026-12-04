# ArchLang's skill for agents

These files are ArchLang's own skill for agents, copied from the npm package
[@chanmeng666/archlang](https://www.npmjs.com/package/@chanmeng666/archlang) 1.70.0
under its MIT licence (see `LICENSE`):

- `SKILL.md` is the package's `skills/archlang/SKILL.md`: how a plan is written and checked.
- `spec.md` is the package's `spec.llm.md`: the whole language on one page, which `archlang spec` prints.
- `brief-to-plan.md`, `edit-plan.md`, `export.md` and `review-plan.md` are its four task skills,
  `skills/archlang-<name>/SKILL.md`.

Ladder's agent reads them with `reference(shown, topic)`: see `../agent.jl`.

To update them, install a newer compiler in `worker/` and copy the same files again.
