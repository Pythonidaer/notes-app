# Swift Notes session workflow

## Start from the current checkpoint

1. Read [AGENTS.md](../AGENTS.md) for project instructions.
2. Check the branch, working tree, and running Notes processes. Read the current checkpoint linked from [SESSION_HANDOFF.md](SESSION_HANDOFF.md).
3. Use [README.md](../README.md) for commands and the [architecture index](architecture/README.md) to locate the relevant subsystem. Read older handoff entries for the specific behavior or prior result you need.

## Two environments

| Environment | Use |
| --- | --- |
| Notes Dev | Daily development and review with synthetic storage. |
| Local production Notes | Release checks against the actual production configuration and library, with separate approval. |

Both use the shared UI and editor. Notes Dev has its own bundle identity, sandbox, and validated fixture. The automated suite uses disposable fixture directories.

## Build and fixture reuse

- Run `npm run app:dev` to verify and activate the existing instance or build and open the remembered fixture. When reopening an unchanged signed build after quit, pass `--bundle` with the exact path. Pass `--fixture` to pin a named library during a review. The launcher checks the mapped executable and open database before returning success. If either differs, confirm saves and normally quit before switching.
- A fresh seed contains 21 synthetic notes, including a scrollable section, an archive singleton, a long title, and the existing editor and audio samples. In Comedy, search for **Train station callback** to exercise a section with one matching row. Dates are relative to fixture creation. Review the historical section by date if a fixture has aged.
- Refresh only when the fixture lacks a scenario. With Notes Dev quit, `npm run dev:prepare -- --fixture "Notes Dev Review"` adds the note-list cases once to that validated fixture if the resulting total fits within 24 notes. It preserves existing notes and recordings. Pass `--bundle` to reuse the current signed build for maintenance.
- For an existing library with no room, seed a fresh named fixture with `npm run dev:seed -- --fixture "Notes Dev Review"`, then open it using `npm run app:dev -- --fixture "Notes Dev Review" --bundle "/absolute/path/to/Notes Dev.app"`. Explicit selection is remembered. The previous fixture remains available.
- Reuse the verified instance for related UI checks. Serialize editor asset generation, builds, and tests. Run focused checks during iteration and the full serial suite once the changes settle. Reuse recorded passing results when the tested scope is unchanged.

Close a session with one short handoff checkpoint covering branch and status, verified bundle and fixture, checks run, and open decisions. Keep captures and diagnostics outside Git. Record the next task's scope so a new session can start from the checkpoint.
