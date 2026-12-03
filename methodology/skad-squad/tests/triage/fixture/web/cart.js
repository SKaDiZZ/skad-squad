// Price after a percentage discount, in cents.
export function discounted(priceCents, percent) {
  return Math.floor(priceCents * (100 - percent) / 100);
}
