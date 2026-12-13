## Swift API design rules

- **Review the call site.** Read a representative use before finalizing a name or signature. A reader should be able to tell what the call does, what each argument means, and whether it changes state.
- **Name values for their role.** Use names like `selectedPhoto` and `destinationURL`. Use `UpperCamelCase` for types and protocols and `lowerCamelCase` for methods, properties, variables, and enum cases. Use familiar terms consistently across the UI and code.
- **Make actions and queries read naturally.** Use an imperative verb for side effects, as in `saveLibrary()`. Use a noun phrase for a value-producing query when it fits, as in `photoCount(in:)`. Make Boolean queries read as assertions, as in `isEmpty` or `contains(photo)`. Start factory method names with `make`, as in `makeThumbnail()`.
- **Make mutation visible in paired names.** Follow Swift’s `sort()` / `sorted()` and `reverse()` / `reversed()` patterns when offering both an in-place operation and a version that returns a new value.
- **Choose argument labels at the call site.** Label arguments that have distinct roles, as in `movePhoto(from:to:)`. Omit a label when the argument naturally completes the method name, as in `remove(photo)`, or when the arguments have interchangeable roles, as in `min(a, b)`. Use descriptive internal parameter names, too.
- **Keep related APIs consistent.** Use the same base name for overloads that perform the same essential operation. Clarify ambiguous overloads with labels such as `append(contentsOf:)`. Put defaulted parameters near the end when practical. Label tuple members and name closure parameters in API signatures when they communicate a role.
- **Make cost and behavior discoverable.** Prefer methods and properties on the type that owns the behavior. Document the complexity of computed properties that take more than constant time. Use `///` for public APIs and internal declarations whose behavior needs explanation. Start with a one-line summary and document relevant side effects, errors, return values, or assumptions.

Source: https://www.swift.org/documentation/api-design-guidelines/

## Working with me

- Handle routine operations yourself within the approved development scope. Use local automation for process inspection, launch, activation, normal quit, relaunch, and navigation, including opening the audio sidebar and transcript view.
- Announce when UI interaction starts and when it stops. Clearly distinguish working, waiting for me, and done.
- Ask for manual help only when a concrete blocker requires it. Explain the action needed and why.
- When a screenshot cannot show a UI transition or timing issue, ask me to press **⌘⇧5** and record the relevant area. Tell me the starting state, the action to take, and the ending state to capture. I can attach the short recording or a GIF.
- Bring Cursor to the foreground with available local automation when finished or waiting for my response. If visual review requires Notes to stay visible, say so.
- These preferences do not expand production-data access or authorize publishing.

### Notes Dev reviews

- Before launching, identify running Notes Dev processes, their actual executable paths, and the databases they have open. Reuse and activate the matching review instance. Avoid duplicate instances and concurrent review processes using the same fixture.
- Verify that the running executable matches the intended build. Use the supported Notes Dev launcher and pass the exact signed bundle and validated fixture name for review relaunches. The launcher activates an existing instance only when its executable and database match. For an approved switch, confirm saves and normally quit the current instance before launching the chosen build and fixture.
- After confirming saves, normally quit obsolete review instances you started. Preserve unrelated user-started instances, pending edits, and existing production and storage boundaries.
- At visual handoff, identify the review build and fixture and leave the intended note visible. Record temporary paths, PIDs, note IDs, and session outcomes in `docs/SESSION_HANDOFF.md`.

### Session startup

Read [Session workflow](docs/WORKFLOW.md) and the current entry linked at the top of [Session handoff](docs/SESSION_HANDOFF.md). Open the relevant architecture section and older handoff entries when needed for the task. Reuse the confirmed Notes Dev instance for UI investigation. Run the full serial suite once after product behavior settles.
