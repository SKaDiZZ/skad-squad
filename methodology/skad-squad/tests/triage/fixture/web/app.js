import { discounted } from "./cart.js";

let currency = "EUR";

export function setCurrency(code) {
  currency = code;
  document.documentElement.dataset.currency = currency;
}

document.querySelector("#currency-select").addEventListener("change", (event) => {
  setCurrency(event.target.value);
});

for (const item of document.querySelectorAll("#products li")) {
  item.title = `Member price: ${discounted(Number(item.dataset.priceCents), 10)} cents`;
}
