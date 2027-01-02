# Latency budget

Kestrel should feel instant. A change that makes it safer or smarter still has to fit inside these limits.

| What | Limit |
| --- | --- |
| Extra work on the device for a normal step | 10 ms median, 30 ms at the 95th percentile |
| Extra AI turns or screen looks when a task goes normally | None |
| Time to the first action | No measurable increase |
| Time to finish a real task | Within 3% of the build before it, allowing for noise |

Only a step that failed, or whose result is unknown, may cost more. There, one extra look is cheaper than a wrong answer.

## How to check

- Compare the old and new builds on the same computer, in the same sitting, with the same tasks and model. Shuffle the order, because the first runs after a launch are slower.
- Measure steps without the AI first. Model time varies by seconds and hides a few milliseconds.
- When a difference looks real, run the new build again without the change before blaming it.
- Report the median and the 95th percentile, how many runs there were, and how many tasks passed. Say what wasn't measured.
- Do a new check while Kestrel is already waiting for something, such as the pause before a click. Give any check that asks another app a question a time limit.
