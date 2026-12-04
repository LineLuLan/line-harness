---
name: research-flow
description: "Research a decision for Line, check the evidence, and save the answer for reuse."
verified: 2026-12
layer: utility
category: workflow
triggers: ["research", "nghien cuu", "nghiên cứu", "tim hieu", "tìm hiểu", "tim nguon", "tìm nguồn", "dao sau", "đào sâu"]
---

# Research for Line

1. **Look up first.** Run `~/.claude/bin/research-find.ps1 -Query "<key words>"`. If current claims answer the question, report their source labels and check dates, then stop unless Line asks for fresh research. Recheck any `STALE` claim at its source before using it.

2. **Frame.** Write the exact question, its scope, the decision it serves and the answer that would change that decision. Save them with `~/.claude/bin/research-add.ps1 -Kind question -Text <scoped-question> -Decision <decision-and-threshold> -Tags <tags> -Status open` and keep the returned ID.

3. **Choose the topic.** Skip this step for a narrow question. For a broad area, list three or four candidate questions and run `decide-council` with 3 seats on that list. Score each question on decision value, likely evidence, gaps in the research store and cost.

4. **Find sources.** Use `knowledge-sources` to find and label the evidence, then verify that each citation exists. Record each source with `~/.claude/bin/research-add.ps1 -Kind source`, the question ID, title, URL or local path, publication date and label. Keep each returned source ID with its excerpt.

5. **Synthesize.** Embed the selected question and dated, labeled excerpts with source IDs in the packet because the worker has no web access. Run `~/.claude/bin/codex-do.ps1 -Sandbox read-only -Model gpt-6.2-astra -Effort xhigh -Dir <repo-root> -SpecFile <packet>` to outline the answer first, then draft one section at a time.

6. **Critique.** Start a fresh `~/.claude/bin/codex-do.ps1 -Sandbox read-only -Model gpt-6.2-astra -Effort xhigh -Dir <repo-root> -SpecFile <critic-packet>` session with the draft, question and excerpts. Have the critic score each claim against a rubric for source support, currency and relevance to the decision. Drop unsupported claims or narrow and relabel them to match the evidence.

7. **Report.** Use `line-output-format` to write a local HTML report in Vietnamese and open it in the browser. Give each kept claim its evidence labels, sources and dates. Create an artifact only if Line asks in this conversation.
   Save every kept claim with `~/.claude/bin/research-add.ps1 -Kind claim -QuestionId <id> -Text <claim> -SourceIds <source-ids> -Confidence <level> -Checked <yyyy-MM-dd>`. Then close the question with `~/.claude/bin/research-add.ps1 -Kind status -QuestionId <id> -Status answered` (or `dropped` when the research is abandoned).

8. **Cost.** Put `FEATURE: research` in each worker packet before dispatch so the usage report counts the run.

## Borrowed from PaperOrchestra (reference only)

- Sketch the outline before drafting (idea from PaperOrchestra).
- Verify each citation during literature review with Semantic Scholar (idea from PaperOrchestra).
- Draft one section at a time (idea from PaperOrchestra).
- Revise from a separate critic's findings (idea from PaperOrchestra).
- Use automated reviewers to score the draft against a rubric (idea from PaperOrchestra).
