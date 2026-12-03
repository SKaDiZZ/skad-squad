import unittest

from api.orders import ROUTES, get_order


class GetOrderTest(unittest.TestCase):
    def test_found(self):
        status, body = get_order("o-2")
        self.assertEqual(status, 200)
        self.assertEqual(body["lines"], [{"sku": "mug", "quantity": 3, "line_cents": 3240}])

    def test_not_found(self):
        self.assertEqual(get_order("missing"), (404, {"error": "not_found"}))

    def test_registered(self):
        self.assertIs(ROUTES[("GET", "/orders/{id}")], get_order)


if __name__ == "__main__":
    unittest.main()
