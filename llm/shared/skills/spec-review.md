---
name: spec-review
description: >
  Pre-implementation quality gate for a spec/plan. Reviews the newest doc in
  docs/specs or docs/plans for bugs, gaps, inconsistencies, and false assumptions
  about the codebase, then auto-fixes the doc and shows the diff. Use before
  implementation, or on "review the spec/plan", "audit the plan", /spec-review.
---

Review a spec/plan **before** implementation. The doc is under review; the code is the
reference you validate it against — raise the doc's quality, don't sync it to code.
Finding and validation go to subagents. You own: locate, merge, edit, draft options, stop.

## 1. Locate

```bash
find docs/specs docs/plans -type f -name '*.md' -print0 2>/dev/null | xargs -0 -r ls -t 2>/dev/null
```

First line is the target (or an explicit path if given). Print path + mtime. Stop if
there's nothing to review.

Then snapshot it, so the final diff shows only this run's edits even when the doc is
untracked or already had uncommitted changes. Print the snapshot path; §5 needs it.

```bash
snap=$(mktemp) && cp "<doc>" "$snap" && echo "$snap"
```

## 2. Round loop

Announce `Round N/10`. Repeat until step 3 says stop.

**a. Find** — two `general-purpose` subagents, one message, each given only the doc
path and "Read-only: don't change any file", so every round is a fresh look.
If a finder fails, retry it once before merging.

- **A — doc quality:** logic errors, contradictions, gaps (missing steps, edge cases,
  success criteria), ambiguity, unjustified scope.
- **B — codebase validation:** verify every claim about the code with Grep/Read. Bad
  file/API references, false assumptions, pattern conflicts, duplication, feasibility
  — with `file:line` evidence.

Findings return `tag` (internal | code-mismatch), `severity`, `claim` (quote + line),
`problem`, `evidence`, `fix`.

| Severity | Meaning |
|---|---|
| critical | Implementing as written produces the wrong thing or fails outright |
| major | Real gap or false assumption; implementer stalls or guesses wrong |
| minor | Wording, polish, nice-to-have detail |

**b. Merge** — dedupe by (doc line, problem), keep the higher severity, drop anything
already parked or stuck (match on the problem, since fixes move lines). Then split each
finding by trying to write a `-` con line for its fix:

- No con → **autofix**. Nothing is being decided, so fix it, however weighty it looks.
- Real con → **human-call**. Park it: don't fix, doesn't block, goes in the report.

A con is a concrete cost — invalidates sessions, touches 4 call sites, rules out an
approach the author may want. "Might not be what they meant" is not a con.

**c. Validate** — one `general-purpose` verifier per finding, **at most 8 alive at once**.
More than 8 findings → dispatch in waves of 8. A finished agent stays resident holding
its whole context until stopped, so read each wave's reports, `TaskStop` every agent in
it, and only then dispatch the next wave. Stop both finders from step a as soon as you've
read their reports, even if nothing is left to verify. Order waves by severity so
critical/major get verified first.

```
Finding: <block>   Doc: <path>
Try to refute this. Read the doc and referenced code yourself. Read-only: don't
change any file.
Default to refuted=true when evidence is thin or you can't reproduce it.
Return: refuted, corrected_severity, reason, better_fix.
```

Drop refuted findings, apply `corrected_severity`. If a verifier fails or can't be
dispatched, retry it once; still no verdict → drop the finding, don't keep it on your own
judgment, and list it in the report as unverified.
If the verifier's `better_fix` is sound, use it instead of the finder's, and rerun the
con test from step b on it: a fix with a real con becomes a human-call.

**d. Fix** — first mark stuck findings, and don't edit the doc for them. A blocking finding
is stuck when it has already been fixed twice and is back, or, in round 10, when it was
already fixed in any earlier round. It stops blocking and gets the stuck-blocker pass once
the loop ends.

Then edit the doc for every other autofix survivor, blocking and minor alike. Keep
the author's intent and structure. Doc only — no source edits, no commits.

**e. Print** — one line per fix, issue in **two sentences max**, no surrounding prose:

```
Round 1 — fixed 2, parked 1, refuted 2

✓ §Migration, L44 (critical, code-mismatch)
  Doc calls `store.migrate(schema)`, which doesn't exist. Real entry point is
  `Store::run_migrations(&mut self)` at store/migrate.rs:88.
✓ §Rollout, L91 (major, internal)
  No success criteria for the canary stage, so nothing says whether to proceed.
  Added the error-rate threshold §Metrics already assumes.
⏸ §Auth, L12 (major) — parked, see report
```

## 3. Exit

**Blocking** = surviving critical or major **autofix** findings. Parked human-calls and
stuck findings never block.

- Zero blocking in a round → done, even if minor ones were fixed. Otherwise start
  the next round — keep going until a round comes back with zero blocking.
- A finder failed twice, or a critical/major finding ended up unverified → the round isn't
  clean. If it has blocking findings, start the next round as usual, since that reruns both
  finders. With zero blocking, end the round loop, go to §4, and say in the report which
  check didn't run.
- Round 10 is the cap. Don't start round 11. Report blockers fixed in round 10 as "fixed,
  not re-checked".

**Stuck-blocker pass.** Runs once the loop ends, for every stuck finding. Autofixing it
didn't hold, so don't just list it. Work out why and turn it into a decision for the user:

1. Diagnose: read every round's finding and fix for it and name the cause. Usual
   causes: two fixes undo each other, the fix needs a decision the doc doesn't make,
   the finders keep seeing the problem in another place, or the finding is wrong but
   verifiers keep letting it through.
2. Give it the parked-finding format from §5: the cause in one line, options with
   pros and cons, and one `→` recommendation. A wrong finding gets "drop it" as an
   option. Never just say "still open".

## 4. Challenge the options

Runs after the round loop, once the doc has stopped changing.

First re-check every parked and stuck finding against the final doc, because later fixes
move lines and can resolve it. Find the passage its `claim` quotes, update the line number,
and drop the finding if the problem is gone, listing it in the report as resolved.

For each one left, draft the options and a `→` recommendation in the §5 format, but don't
print them yet.

- **critical / major** → the draft has to survive its own challenge loop first.
- **minor** → no loop. It goes to the report marked `not challenged`.

One challenge = one fresh `general-purpose` agent for one finding, attacking from one
angle. Never reuse an agent or tell it the round number, the hold count, or what earlier
challengers said. Start with the failure angle and switch angle after every counted
result, so two holds in a row always come from both. After a discarded result, repeat
the same angle.

- **Failure angle:** "Break the candidate: gaps, edge cases, failure and recovery paths,
  concurrency, security, data migration, compatibility, testability, operating cost.
  Skip what doesn't apply to this project."
- **Alternatives angle:** "Find something better than the candidate: another listed
  option, a hybrid, a new option, something the codebase already has, or doing nothing.
  Prefer the simplest that leaves no gap and fits existing patterns."

```
Finding: <block>   Doc: <path>
Options: <A, B, ... with pros and cons>   Candidate: <X, with reason>
Your angle: <failure or alternatives text>
Read the doc, the referenced code, and the project's docs and conventions yourself.
Check that the listed pros and cons are true. Read-only: don't change any file.
Two things can beat or amend the candidate: a problem that affects correctness,
reliability, or a stated requirement, or a clearly simpler option that gives up none of
those. Style, taste, and speculative needs can't. "Holds" is a valid and common result;
don't invent a flaw to have something to report.
Return: verdict (holds | amend | replace), best option in full with pros and cons,
evidence (file:line or a concrete failure scenario), corrections to other options.
```

| Result | Do | Holds in a row |
|---|---|---|
| holds | Apply corrections to the other options | +1 |
| amend: same option, changed to close a gap or simplify it | Update the option | reset to 0 |
| replace: a different option wins | Swap the recommendation; keep the old one listed with the con that beat it | reset to 0 |
| amend/replace without evidence, or the agent failed | Discard the result | unchanged |

Stop challenging a finding at the first of:

- **Settled**: 2 holds in a row, one from each angle.
- **Unsettled, flip-flop**: the lead has gone back to an earlier option twice
  (A → B → A → B). More rounds won't decide it; it's a real trade-off.
- **Unsettled, cap**: 5 challenges, discarded ones included. Never start a 6th.

Challenges for one finding run one after another, since each needs the previous result.
Different findings run in parallel, under the same limit of 8 alive: read the reports,
`TaskStop` those agents, then dispatch the next wave.

Print one line per finding when its loop ends:

```
§Auth, L12 — settled after 4 challenges (A → B, B amended, held 2x)
```

**Cross-check.** Each finding was decided alone, so the recommendations can still clash.
With 2 or more of them, minor ones included, dispatch one last `general-purpose` agent
after every loop has ended:

```
Doc: <path>   Recommendations: <every finding with its options and recommended one>
Assume all recommendations are adopted together. Find pairs that contradict each other,
or where one breaks an assumption another relies on. Read the doc and code yourself.
Read-only: don't change any file. "No conflicts" is a valid result.
Return per conflict: the findings, the evidence (file:line or a concrete failure
scenario), and the combination of listed options that works together.
```

Run it once. A conflict doesn't reopen any loop or change a recommendation; it goes in
the report for the user to settle. Drop conflicts without evidence. If the agent fails,
say in the report that the cross-check didn't run.

The options are still the user's decision. Don't edit the doc with a winner.

## 5. Report

Print this only after every §4 loop and the cross-check have ended.

`diff -u "<snapshot>" "<doc>"`, then stuck blockers (cause + options, from the stuck-blocker
pass), then the parked human-calls — the point of the whole run:

```
§Auth, L12 (major) — Spec assumes stateless sessions, but auth/session.rs:31 stores
them in Redis.

  A. Keep Redis, drop the stateless claim
     + No code change, ships as-is
     - Horizontal scaling still needs sticky sessions
  B. Move to signed tokens, rewrite §Auth
     + Matches the spec's intent
     - Touches 4 call sites, invalidates existing sessions

→ Recommend A: the stateless claim is incidental here, and B is its own piece of work.
```

Every parked finding and stuck blocker gets options, pros, cons, and one `→` recommendation. A
recommendation without a stated reason isn't one.

Mark an unsettled finding `UNSETTLED after N challenges` in its heading, and say why in one
line: which options kept beating each other and what fact or preference would decide it,
what kept being amended, or how many challenges failed or were discarded.

Put cross-check conflicts above the findings they affect, since they change how to pick:

```
⚠ §Auth, L12 (A) conflicts with §Deploy, L70 (B) — B removes the Redis instance A needs.
  Works together: §Auth A + §Deploy A.
```

## Red flags

- Skipping the verifier because a finding "is obviously right" — unverified findings
  are how a review corrupts a good doc.
- Finding it yourself instead of dispatching. Your context is polluted by the fixes you
  just made.
- Printing critical or major options before their challenge loop ends, or judging "it
  holds" yourself instead of dispatching a challenger.
- Presenting an unsettled recommendation as if it had held twice.
- More than 8 agents alive at once. A round with 24 findings is 3 waves, each reaped
  before the next, not 24 resident agents that eat the machine.
- Editing source files.
- Looping past round 10. Unresolved blockers are a valid outcome.
- Auto-fixing a human-call to reach a clean round. Deciding something the author didn't
  is worse than leaving the doc wrong.
