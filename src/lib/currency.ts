/**
 * Currency formatting keyed off the selected organization.
 *
 * Each business picks its own currency at setup, so the symbol cannot be
 * hardcoded once tenants share the app.
 */
const SYMBOLS: Record<string, string> = {
  INR: "₹",
  USD: "$",
  EUR: "€",
  GBP: "£",
  AED: "د.إ",
};

export const currencySymbol = (code?: string | null) => SYMBOLS[code ?? "INR"] ?? code ?? "₹";

export const formatMoney = (value: number | string | null | undefined, code?: string | null) => {
  const n = Number(value ?? 0);
  return `${currencySymbol(code)}${(Number.isFinite(n) ? n : 0).toLocaleString()}`;
};
