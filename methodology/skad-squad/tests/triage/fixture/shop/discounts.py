"""Discount helpers."""


def discounted_cents(price_cents, percent):
    """Price after a percentage discount, in cents."""
    return price_cents * (100 - percent) // 100
