<!-- Intent: retain just the first line of each top-level bullet. -->
# Access

## Purpose

Control store access.

## Business Rules

- A store has one owner.
  continued text
- Refunds need admin.

## Key Files

- `src/modules/access/access.controller.ts` uses `requireRole`.

## Verification

- `src/ignored.ts`
