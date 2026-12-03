# Orders API

Handlers live in `api/orders.py` and are registered in `ROUTES`. Bodies are JSON.

## GET /orders/{id}

- 200: `{"order_id": str, "lines": [{"sku": str, "quantity": int, "line_cents": int}]}`
- 404: `{"error": "not_found"}`

## GET /orders/{id}/total

Planned.

- 200: `{"order_id": str, "total_cents": int}`, the sum of the order's `line_cents`.
- 404: `{"error": "not_found"}`
