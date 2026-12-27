---
trigger: always_on
---
# Problem-Solving: Investigate, Plan, Code

How to work through a bug, a plan or a change in ReChord, for whichever model leads.

## 1. Investigate before naming a cause

- **Label every claim** `confirmed` (seen in code, a log or on a device; cite it), `likely` (fits the evidence, not proven) or `unknown`. Never let a `likely` turn into a fact later in the plan.
- **Follow the wrong value backwards** from where the user sees it to the line that produces it: screen → state → writer → source. Read the library source when the trail enters a library; do not assume what an API does from its name.
- **Try to prove yourself wrong.** Write down what you would see if the theory were false, then look for that. Check the boring causes too: old build, different setting, a cached value.
- **Compare with what works:** the last good version, another device, another mode or screen. The difference is the lead.
- **Read logs for order and timing**, not only for errors. What happened just before, and how far apart?
- **Check whether the branch already fixes it** before fixing it again.
- **Stop when the evidence stops.** With no proven cause, add one log line that would settle it, or a guard at the exact point of failure that is labelled as a guard. Otherwise leave the code alone and say so.

## 2. Plan so that someone else could build it

Bug-fix plans start with this block. If a line cannot be filled in, investigate more or say why it is unknown.

```
Symptom:          what the user sees, and when
Evidence:         file:line, log lines, device output
Cause:            one sentence + confirmed / likely / unknown
Would disprove:   what was checked to rule the theory out
Smallest fix:     where, and why there and not at the symptom
Must not change:  the healthy path and the behaviour to protect
Not verifiable:   what tests and the emulator cannot show
```

Feature plans start with this one instead:

```
Goal:             what the user can do afterwards
Today:            how it works now (file:line)
Approach:         the chosen way, and the simpler one rejected and why
Must not change:  existing behaviour to protect
Edge cases:       offline, empty, old saved data, rotation, TV
Done when:        checks that prove it works
Your decision:    choices only the user can make, or none
```

- **Fix the kind of failure, not the instance.** Never special-case one device, vendor, account or track.
- **Fix it at the owner** of the wrong value, not in each screen that displays it.
- **Act only after something has failed**, or when the user turns it on. A healthy path should run exactly the code it ran before. For each fix, state when it runs and what happens if it does not help.
- **Trace every caller and sibling** of what you change: sibling screens and providers, `:tv`, retry and offline paths, saved settings from older versions.
- **Give exact edits** (`file:line`, functions, tests), split into parts that can each be reverted alone.
- **List what is left out and why.** Separate bugs from changes of behaviour; the second kind needs the user's decision.
- **Do not widen the scope.** Report other problems you notice instead of fixing them.

## 3. Code the smallest correct change

- Read the surrounding code first and match it. Reuse an existing helper or rule; never write a second copy of a decision.
- Put decisions in small pure functions with time and state passed in, so they can be tested without a device.
- For anything with state, walk through: called twice, called late, called for an old item, cancelled halfway, failing on the retry. Every wait and retry needs a limit and a safe ending.
- Fail towards the safe side: never lose user data, never leave the user stuck, and prefer the plain working behaviour over a clever one.
- Comments say why the code must be this way, not what it does. Correct any comment your change makes untrue.
- Remove test code, extra logs and unrelated edits before the review.

## 4. Prove it

- Write a test that **fails without the fix**. Replay the recorded order and timing when there is a log.
- Protect the healthy path with a test that passes before and after the fix.
- Treat review findings as claims: confirm each in the code, fix the real ones, and explain the ones you reject.
- If a fix does not work, go back to step 1. Do not stack a second guess on the first; remove what did not help.
- Report plainly: what was fixed, what was checked, and what was **not verified on real hardware**.

## When reviewing

Check in this order: is the cause proven, or only likely? Does the fix sit at the owner? Can a healthy path behave differently now? Which caller, retry or old saved value was missed? Would the test fail without the fix? Report only what you can back with `file:line` and a concrete failure scenario. "No defects found" is a valid result.

> Part of the ReChord docs: see the [Documentation Map](../../AGENTS.md#documentation-map).
