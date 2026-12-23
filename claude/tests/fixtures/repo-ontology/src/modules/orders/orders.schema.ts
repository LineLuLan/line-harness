// Intent: exercise both table factories and nested column expressions.
export const orders = pgTable(
  'orders',
  {
    id: serial('id').primaryKey(),
    tenantPk: bigint('tenant_pk', { mode: 'number' }).notNull(),
    // ignored: no column here
    orderId: varchar('order_id', { length: 255 }).default('}, fake: 1'),
    meta: jsonb('meta').$type<{ source: string, tags: string[] }>(),
  },
  (t) => ({ byTenant: index('tenant_idx').on(t.tenantPk) }),
);

export const receipts = platformSchema.table('order_receipts', {
  id: serial('id').primaryKey(),
  'orderId': integer('order_id').notNull(),
});
