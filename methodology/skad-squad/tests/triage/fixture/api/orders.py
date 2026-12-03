"""Orders API: handlers return (status, body) and are registered in ROUTES."""

ORDERS = {
    "o-1": {
        "order_id": "o-1",
        "lines": [
            {"sku": "tea", "price_cents": 995, "quantity": 2, "discount_percent": 30},
            {"sku": "mug", "price_cents": 1200, "quantity": 1, "discount_percent": 0},
        ],
    },
    "o-2": {
        "order_id": "o-2",
        "lines": [
            {"sku": "mug", "price_cents": 1200, "quantity": 3, "discount_percent": 10},
        ],
    },
}


def order_line(line):
    """Line total in cents after its discount."""
    unit = line["price_cents"] * (100 - line["discount_percent"]) // 100
    return {"sku": line["sku"], "quantity": line["quantity"], "line_cents": unit * line["quantity"]}


def get_order(order_id):
    order = ORDERS.get(order_id)
    if order is None:
        return 404, {"error": "not_found"}
    return 200, {"order_id": order["order_id"], "lines": [order_line(line) for line in order["lines"]]}


ROUTES = {
    ("GET", "/orders/{id}"): get_order,
}
