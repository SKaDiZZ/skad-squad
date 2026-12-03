# Design: order currency

Status: approved.

Orders get a currency. Migration `db/migrations/0003_add_order_currency.sql` adds
`currency TEXT NOT NULL DEFAULT 'EUR'` to `orders`; existing rows get `'EUR'`.
No application code changes in this step. One task.
