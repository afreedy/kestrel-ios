# Numbered controls and guides, 1 January 2027

**No overall completion gain.** With both features the mock Mac completed 71/75 versus 72/75 at baseline. Windows completed 75/75 either way, with fewer reported problems (26 versus 34). In the six Mac file moves with controls enabled, wrong-folder drops fell from four before the prompt change to zero after. All six finished correctly on the rerun. This small repeat is specific to dragging.

## Mocked desktop

Same planner build for all four setups, Sonnet via Claude Code at low effort, three rounds of 25 tasks per setup per platform. The desktop and its hands are simulated locally. The executor includes the verification changes in every setup. The benchmark cannot measure the effect of those changes against a previous release.

| Platform | Setup | Done | Wrong actions | Unasked changes | Recoveries | Median s | p90 s | First line s | Plans/task | New input | Cached | Output |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| mac | baseline | 72/75 | 20 | 0 | 20 | 4.1 | 5.9 | 1.26 | 2.0 | 2275 | 12644 | 177 |
| mac | controls | 69/75 | 16 | 0 | 16 | 3.8 | 6.0 | 1.26 | 2.0 | 2426 | 13603 | 177 |
| mac | guides | 69/75 | 24 | 0 | 24 | 5.6 | 19.1 | 1.39 | 2.1 | 2346 | 13372 | 181 |
| mac | both | 71/75 | 20 | 0 | 20 | 3.5 | 5.5 | 1.28 | 1.9 | 2510 | 13080 | 175 |
| windows | baseline | 75/75 | 34 | 0 | 31 | 3.7 | 7.8 | 1.41 | 2.3 | 2735 | 13445 | 227 |
| windows | controls | 75/75 | 25 | 0 | 24 | 2.7 | 6.4 | 1.27 | 2.0 | 2583 | 12792 | 218 |
| windows | guides | 75/75 | 30 | 0 | 28 | 4.1 | 10.6 | 1.73 | 2.1 | 2523 | 12728 | 201 |
| windows | both | 75/75 | 26 | 0 | 24 | 3.8 | 16.0 | 1.58 | 2.1 | 1490 | 14463 | 198 |

**How to read the table.** Wrong actions are problem reports to the next plan (failed, unconfirmed or no effect). They can include a correct action that lacked confirmation and miss a mistake with no follow-up. Recoveries count plans receiving at least one such report, regardless of whether the next attempt succeeded. Unasked changes are separate end-state checks. Times cover all tasks including failures. First line is the median across plans with a recorded time. Token counts are means per task, with cache writes included in new input. Cut-off output without a usage record is estimated by length.

**Limits.** The tasks and mock screen were frozen in `6083467`. Earlier runs exposed a wrong-folder drag, so these repeats measure a revised prompt on already seen tasks. The general change asks for labels at both ends of a drag when available. No task text or scoring was changed. Interrupted partial desktop batches were excluded and repeated in full. Runs shared the host with builds and other tests, and cache reuse differed by run. Timing differences cannot establish a speedup.

The mock Mac shows 14:30 even with 24-hour time off (mac-02). On mac-13, two successive URL actions can leave only the second site open while the planner says both tabs opened. Both tasks remain in the scores.

## iPhone simulator

| Platform | Setup | Done | Wrong actions | Unasked changes | Recoveries | Median s | p90 s | First line s | Plans/task | New input | Cached | Output |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| iphone | both | 9/11 | 21 | — | 21 | 25.9 | 34.0 | 1.68 | 3.9 | 6162 | 16265 | 654 |

Only the first 11 tasks have end-state records (iphone-05 and iphone-09 failed). The next run was interrupted in Safari. There is no paired baseline, no iPad result and no simulator evidence of a completion gain.

## Physical devices

**Windows PC.** A separate destination check opened 68 guide addresses. Kestrel confirmed 64 by page title and, where required, parent section. Bluetooth, Installed apps, Email & accounts and Developer settings remained unverified. An intentionally nonexistent address left Settings on the previous page and was also unverified. These are Kestrel's classifications on one PC, without independent scoring of each page. This probe uses no model and changes no preferences.

**iPhone.** A separate read-only check used the branch's Swift guide lookup and numbered target resolver on a Mac with live accessibility rows from a USB-connected iPhone. The device tool performed the navigation. Accessibility → Motion reached Reduce Motion. The original Auto-Lock guide incorrectly pointed to Appearance. Inspection located the row in Display & Brightness, and the corrected guide resolved it against those captured controls. The shared iPad card received the same correction without physical iPad verification. No preferences were changed. This check did not run the autonomous planner or measure task completion.
