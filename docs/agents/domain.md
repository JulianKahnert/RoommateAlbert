# Domain Docs

How agents should consume this project's domain documentation when exploring the codebase.

The glossary and the ADRs live in the maintainer's private notes and are not part of this repository (decided 2026-10-13). Where a document names `GLOSSARY.md` or `docs/adr/`, it means those private notes. Never create either in this repo.

## Before exploring, read these

- **The glossary** (private notes, not in this repository).
- **The ADRs** (private notes, not in this repository): `CLAUDE.md` lists them under "Decisions"; read the ones that touch the area you're about to work in if you have them.

If the private notes are not on this machine, as in a cloud session, CI or a contributor's checkout, **proceed silently**. Don't flag its absence and don't write the files anywhere else.

## Writing to them

- **Glossary:** the headword is the English term from the UI and the code, with the German UI word in parentheses. The definition is German. `_Vermeiden_` lists the words to avoid, naming the type where one still stands in the code.
- **ADRs:** German, named `adr-NNN--<kurze-behauptung>.md` with the next free number, frontmatter `type: explanation` and `tags: [adr]`. The sections are those of ADR-001 to ADR-008: a TL;DR callout, then Kontext, Entscheidung, Folgen, Verworfene Alternativen, Verwandt. Add the ADR to the private notes' index and to "Decisions" in this repo's `CLAUDE.md`.

## Use the glossary's vocabulary

When your output names a domain concept (in an issue title, a refactor proposal, a hypothesis, a test name), use the term as the glossary defines it. Don't drift to synonyms it lists under `_Vermeiden_`. Several of those still name types in the code (`PhotoCandidate`, `InboxFeature`, `DeviceSwap`, `PhotoScan`); the types keep their names, new text does not use the words.

If the concept you need isn't in the glossary yet, that's a signal: either you're inventing language the project doesn't use (reconsider) or there's a real gap (note it for `/domain-modeling`).

## Specs are not ADRs

A spec says what one feature builds and is finished when its tickets close; an ADR says why the code is the way it is and stays true until it is edited. A spec yields an ADR only for a decision that is hard to reverse and binds code beyond the feature; most yield none. Specs: see `docs/agents/issue-tracker.md`.

## Flag ADR conflicts

If your output contradicts an existing ADR, surface it explicitly rather than silently overriding:

> _Contradicts ADR-004 (the user makes the assignment), but worth reopening because…_
