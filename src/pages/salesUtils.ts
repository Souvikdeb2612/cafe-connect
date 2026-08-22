export interface SaleItem {
  item_name: string;
  quantity: number;
  price: number;
}

export interface Sale {
  id: string;
  outlet_id: string;
  date: string;
  total_revenue: number;
  notes: string;
  sale_items: SaleItem[];
  outlets?: { name: string };
}

export const buildSaleRows = (data: Sale[] | null | undefined, selectedOutletId: string | null) => {
  const rows = [...(data || [])];

  if (selectedOutletId === "all") {
    return rows.sort((a, b) => b.date.localeCompare(a.date));
  }

  return rows;
};

export const resolveSaleOutletId = (formOutletId: string, selectedOutletId: string | null) => {
  if (formOutletId && formOutletId !== "all") return formOutletId;
  if (selectedOutletId && selectedOutletId !== "all") return selectedOutletId;
  return "";
};

// org_id travels in the payload rather than being appended at the call site so
// that the tenant column is covered by the same unit tests as the rest of the
// payload. A trigger also stamps it server-side; sending it keeps the intent
// explicit and is required for an owner who belongs to more than one business.
export const buildSaleUpdatePayload = (
  outletId: string,
  date: string,
  totalRevenue: number,
  notes: string,
  orgId?: string | null
) => ({
  org_id: orgId,
  outlet_id: outletId,
  date,
  total_revenue: totalRevenue,
  notes,
});

export const buildSaleInsertPayload = (
  outletId: string,
  date: string,
  totalRevenue: number,
  notes: string,
  userId?: string,
  orgId?: string | null
) => ({
  ...buildSaleUpdatePayload(outletId, date, totalRevenue, notes, orgId),
  created_by: userId,
});
