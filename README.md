# VisiDeck engine

The headless document model for VisiDeck, written in Odin on top of
[Dagda](https://github.com/dagda-framework/dagda)'s core identity types.

## What is here

`deck/` is an in-memory deck of two slides, each owning one title. It is the
model a canvas, an outline and a local driver are meant to share; none of those
front ends is in this repository yet.

- **Identity.** Slides and titles get their IDs once. Reordering slides never
  changes them. A title is discovered by its slide ID and the role
  `slide.title`.
- **Revisions.** Each title has its own revision. A proposal goes stale only
  when that same title really changes, and a stale rejection reports the
  current revision to retry against.
- **Preview.** A preview is an owned copy of the proposed text. The deck keeps
  no record of it, so discarding it changes nothing.
- **Authors and origin.** Every change records an author and, separately,
  whether a human or an agent produced it. An agent acting for an author shares
  that author's undo history.
- **Undo.** Undo is per author. It is refused when another change has since
  landed on the same title, so it never overwrites someone else's work.

Ownership of every returned string is documented on the type that carries it in
`deck/deck.odin`.

`edit_bridge/` exposes each title’s `replace_text` action through Dagda. Preview checks the current title revision and text validity. Commit checks again before recording a change.

## Test

The tests need an Odin compiler matching the one Dagda pins (`dagda.lock` in the
Dagda repository; `dev-2026-11a` for the revision used here).

```sh
./scripts/test.sh
```

The script clones Dagda at the pinned commit into `.deps/dagda` and runs the
native suites in `tests/deck` and `tests/edit_bridge`. Two environment variables adjust it:

| Variable | Meaning |
|---|---|
| `ODIN` | Compiler to run. Defaults to `odin` on `PATH`. |
| `DAGDA_REPO` | Where to clone Dagda from. Defaults to the public repository; a local clone works too. |

The Dagda commit is pinned in `scripts/dagda.sh`.
