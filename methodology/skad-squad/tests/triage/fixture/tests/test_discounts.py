import unittest

from shop.discounts import discounted_cents


class DiscountedCentsTest(unittest.TestCase):
    def test_twenty_percent(self):
        self.assertEqual(discounted_cents(1000, 20), 800)

    def test_no_discount(self):
        self.assertEqual(discounted_cents(995, 0), 995)


if __name__ == "__main__":
    unittest.main()
