# Review instructions

Read by the fresh-context reviewer on every PR. You did not write this change. Report findings on the PR; don't edit the branch — the author's session applies them. Background: the handbook's [guardrails over prompts](https://github.com/rajivjc/engineering-handbook/blob/main/process/guardrails-over-prompts.md).

## What failure means here

Failure in leaps-finder means **a number on screen that doesn't follow SPEC.md exactly — an improvised formula, a rescaled score, a signal computed on an incomplete bar — or a secret committed to this public repo**. A partial scan that looks complete counts too. Any finding that could lead there is a **BLOCKER**, however small the diff.

## How to report

- Every claim about behaviour needs a file and line as evidence. "This might break X" without a line is not a finding.
- Classify each finding: **BLOCKER** (must be fixed before merge), **NIT** (worth fixing, doesn't block), **ACCEPTED** (known, deferred, with a reason). At most five NITs; style and naming are always NITs.
- If a bug is one instance of a pattern, say so and list the other places.
- Check the PR against the milestone it says it implements (SPEC.md §11 or SPEC-BACKTEST.md), and flag anything changed outside it.
- Check that new tests would fail without the change. A test that passes on the old code proves nothing.

## Where to look hardest

- When a formula changes (stochastic, Black-Scholes delta, scoring, presets, exit rules), check it against the SPEC section line by line, and that the §10 reference tests still pin it.
- When signal or bar code changes, check only completed weekly bars are used (no repaint).
- When scan or refresh code changes, check a partial failure still reports status `failed`.
- When anything touches keys or env, check the service key stays in Actions secrets only and the web app uses the anon key only.
- When display code changes, check scores are shown raw, and "not financial advice" is still on /about.

## Skip

- Lockfiles and generated files (`.next/types`).
- Anything CI already checks: ruff, eslint, types, formatting.
