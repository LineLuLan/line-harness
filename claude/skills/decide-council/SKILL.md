---
name: decide-council
description: "Run the judge council when Line asks Claude to choose among options."
verified: 2026-12
layer: utility
category: workflow
triggers: ["thay toi quyet", "thay tôi quyết", "ban quyet di", "bạn quyết đi", "quyet giup", "quyết giúp", "chon giup toi", "chọn giúp tôi", "decide for me", "you decide"]
---

# Decide for Line

1. **Check the approval gate.** If the decision involves a push, deploy, release, deletion, money, secrets, auth or a review-gate change, stop. Ask Line to decide.

2. **Write the options file.** Use a new input path for each run. Start with a short context paragraph. State the facts and label their evidence.
   Give 2 to 4 options. Start each with `## Option N: <name>`. Describe each option without a recommendation.
   Count the words in each option body. Keep the longest within 20% of the shortest. For example, if the shortest has 100 words, use at most 120.
   The verbosity check returns `NO-CONSENSUS` when the leading option is the longest and its lead is small.

3. **Choose the seats.** Use 5 if the decision is hard to undo, costs more than one day of work, crosses repos, or Line calls it big. Otherwise use 3.

4. **Run the council.** Set the seat count, task tier (`Standard`, `Important` or `Critical`), input path and report path. Omit `-AuthorModel`.

   ```powershell
   powershell -NoProfile -File ~/.claude/bin/judge-council.ps1 -Mode options -Seats <3|5> -Tier <tier> -InputFile <file> -OutFile <report>
   ```

5. **Read the report.**
   - **Winning option ID.** Act on that option. Tell Line its ID and each option's total. For a five-seat run, report the top risks from the critic and Fable seats using their evidence and blockers. Say if a seat gave no risk or was dropped.
   - Report token cost from `tokens` in the matching `~/.claude/state/judge-runs.jsonl` row. Match `inputFile` to this run's input path. If usage is missing, report it as unavailable.
   - **`NO-CONSENSUS`.** Show Line the top two options, their totals and any criteria marked `disputed`. Give one recommendation and ask Line to choose.

6. **Record the decision** in the newest handoff once the choice is final.

**Measured cost.** On 2026-12-04, one five-seat run took 59 s and used about 453k input tokens and 23k output tokens.
