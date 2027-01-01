# The held-out benchmark

100 requests, 25 each for iPhone, iPad, Mac and Windows: settings, files, browsing, several apps at once, app menus and recovery. They were written and committed before the planner was changed, and none of them was used to write or tune a guide.

**Don't tune for these.** A fix has to make sense without them. `frozen.sha256` holds the checksums of the tasks and of the pretend desktop. A task that turns out to be impossible stays in the results as such, and a fix to the harness is written down below.

| Part | iPhone, iPad | Mac, Windows |
| --- | --- | --- |
| Planner, prompts, list, guides | the app's own | the app's own |
| Hands | the app's own, through XCUITest | pretend |
| Screen | Apple's apps in a simulator | `World.swift` draws it |
| Counts as | simulator | mocked |

Nothing here uses a real iPhone, iPad, Mac desktop or PC, so a result from here is never one of those.

## The four setups

The same build runs all four. `arms.mjs` sits between the app and the model and takes out what a setup doesn't have: the list of controls, the guides, and the rules about either.

`baseline` neither · `controls` the numbered list · `guides` the guides · `both`

The executor is the same in all of them, so `baseline` isn't an older release.

## What is counted

- **Done**: every check of the task holds at the end. Checks look at the result, never at the way there.
- **Wrong actions**: steps reported as not done, sent but not confirmed, or without any effect. For the pretend desktop also changes nobody asked for.
- **Recoveries**: plans made after a step went wrong.
- **Latency**: request to end, and to the first line of each plan.
- **Tokens**: as the service reports them, cached input apart.

`solve.py` shows that each Mac and Windows task can be done and isn't done to begin with.

## Changes to the harness since the freeze

None.
