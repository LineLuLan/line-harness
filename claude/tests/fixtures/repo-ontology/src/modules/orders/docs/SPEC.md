<!-- Intent: distinguish numbered rules and key file cells from prose. -->
# Orders

## Purpose

Track orders
and their receipts.

Another paragraph.

## Business Rules

1. Orders belong to a tenant.
   - Nested detail.
2. Receipts reference orders.

## Key Files

| File | Role |
| --- | --- |
| `src/modules/orders/orders.schema.ts` | Tables used by `src/index.ts`. |
