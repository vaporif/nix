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
Finding and validation go to subagents. You own: locate, merge, edit, stop.

## 1. Locate

```bash
find docs/specs docs/plans -type f -name '*.md' -print0 2>/dev/null | xargs -0 ls -t 2>/dev/null
```

First line is the target (or an explicit path if given). Print path + mtime. Stop if
there's nothing to review.

## 2. Round loop

Announce `Round N/10`. Repeat until step 3 says stop.

**a. Find** — two `general-purpose` subagents, one message, each given only the doc
path so every round is a fresh look.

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
already parked. Then split each finding by trying to write a `-` con line for its fix:

- No con → **autofix**. Nothing is being decided, so fix it, however weighty it looks.
- Real con → **human-call**. Park it: don't fix, doesn't block, goes in the report.

A con is a concrete cost — invalidates sessions, touches 4 call sites, rules out an
approach the author may want. "Might not be what they meant" is not a con.

**c. Validate** — one `general-purpose` verifier per finding, **at most 8 alive at once**.
More than 8 findings → dispatch in waves of 8. A finished agent stays resident holding
its whole context until stopped, so read each wave's reports, `TaskStop` every agent in
it, and only then dispatch the next wave. Stop both finders from step a before the first
wave. Order waves by severity so critical/major get verified first.

```
Finding: <block>   Doc: <path>
Try to refute this. Read the doc and referenced code yourself.
Default to refuted=true when evidence is thin or you can't reproduce it.
Return: refuted, corrected_severity, reason, better_fix.
```

Drop refuted findings, apply `corrected_severity`. A finding you couldn't dispatch a
verifier for gets dropped, not kept on your own judgment.

**d. Fix** — edit the doc for every autofix survivor, blocking and minor alike. Keep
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

**Blocking** = surviving critical or major **autofix** findings. Parked human-calls
never block.

- Zero blocking in a round → done, even if minor ones were fixed. Otherwise start
  the next round — keep going until a round comes back with zero critical/major.
- Round 10 is the cap. Don't start round 11; run the stuck-blocker pass below.
- Reappears after being fixed twice → mark it stuck now, stop autofixing it, and
  give it the stuck-blocker pass at the end.

**Stuck-blocker pass.** Step d has already fixed everything it could, so a blocker
still open here keeps coming back. Don't just list it. Work out why and turn it into
a decision for the user:

1. Diagnose: read every round's finding and fix for it and name the cause. Usual
   causes: two fixes undo each other, the fix needs a decision the doc doesn't make,
   the finders keep seeing the problem in another place, or the finding is wrong but
   verifiers keep letting it through.
2. Give it the parked-finding format from §4: the cause in one line, options with
   pros and cons, and one `→` recommendation. A wrong finding gets "drop it" as an
   option. Never just say "still open".

## 4. Report

`git diff` of the doc, then stuck blockers (cause + options, from the stuck-blocker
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

## Red flags

- Skipping the verifier because a finding "is obviously right" — unverified findings
  are how a review corrupts a good doc.
- Finding it yourself instead of dispatching. Your context is polluted by the fixes you
  just made.
- More than 8 agents alive at once. A round with 24 findings is 3 waves, each reaped
  before the next, not 24 resident agents that eat the machine.
- Editing source files.
- Looping past round 10. Unresolved blockers are a valid outcome.
- Auto-fixing a human-call to reach a clean round. Deciding something the author didn't
  is worse than leaving the doc wrong.
