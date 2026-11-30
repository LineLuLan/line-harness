| Tier | Layers |
| --- | --- |
| Skip (under ~20 lines of config, typo, docs) | 3 |
| Standard-A / Standard-B | 1 + 3 (`codex-review.ps1 -SkipModel`); layer 2 optional over ~150 lines, logged |
| Important (multi-file, API contract, shared module) | 1 + 2 (`gpt-6.2-astra`, mandatory; a Fable subagent only if Astra is FAIL or UNKNOWN) + 3 |
| Critical (security, payment, auth, migration) | 1 + 2 (`gpt-6.2-astra` for the design, the code and every re-review; one Fable subagent on the final diff after Astra PASS) + 3 + Line approves in writing |