/**
 * Cafe Connect Telegram Bot — Entry Point
 * =========================================
 *
 * Listens for SALE / EXPENSE messages in a Telegram group, parses them,
 * validates totals, checks for duplicates, writes to Supabase, and replies
 * with ✅ or ⚠️.
 *
 * ENVIRONMENT VARIABLES (required)
 * ---------------------------------
 * TELEGRAM_BOT_TOKEN   — bot token from @BotFather
 * SUPABASE_URL         — e.g. https://your-project.supabase.co
 * SUPABASE_SERVICE_ROLE_KEY — service role key from Cafe Connect project
 * CAFE_ORG_ID          — uuid of the organization (business) this bot serves
 *
 * OPTIONAL
 * --------
 * ALLOWED_GROUP_IDS    — comma-separated list of allowed Telegram group IDs.
 *                        If set, messages from other groups are ignored.
 * DEFAULT_EXPENSE_CATEGORY — category name to use for expenses when no
 *                            category is specified (default: "General")
 * BOT_NAME             — display name used in console logs
 */

import TelegramBot from "node-telegram-bot-api";
import { supabase } from "./supabase.js";
import { parseAll, formatSuccessReply, formatErrorReply } from "./parser.js";

// ─── Environment ────────────────────────────────────────────────────────────

const TELEGRAM_BOT_TOKEN = process.env.TELEGRAM_BOT_TOKEN;
if (!TELEGRAM_BOT_TOKEN) {
  console.error("❌ TELEGRAM_BOT_TOKEN environment variable is required.");
  process.exit(1);
}

const BOT_NAME = process.env.BOT_NAME ?? "CafeConnectBot";

// The organization (business) this bot instance belongs to.
//
// This is required and has no default on purpose. The bot connects with the
// service role key, which bypasses row level security -- the database will not
// scope its queries for it. Without an explicit org id every read would span
// every tenant in the database and every write would land wherever the trigger
// guessed. One bot instance serves one business; run a second instance, with a
// second token and org id, to serve another.
const ORG_ID = process.env.CAFE_ORG_ID;
if (!ORG_ID) {
  console.error(
    "❌ CAFE_ORG_ID environment variable is required.\n" +
      "   Find it with: select id, name from organizations;"
  );
  process.exit(1);
}
if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(ORG_ID)) {
  console.error(`❌ CAFE_ORG_ID is not a valid uuid: ${ORG_ID}`);
  process.exit(1);
}

/** @type {Set<string>} */
const ALLOWED_GROUP_IDS = new Set(
  (process.env.ALLOWED_GROUP_IDS ?? "")
    .split(",")
    .map((id) => id.trim())
    .filter(Boolean)
);

// ─── Bot Setup ──────────────────────────────────────────────────────────────

const bot = new TelegramBot(TELEGRAM_BOT_TOKEN, { polling: true });

console.log(`🤖 ${BOT_NAME} started — polling for messages...`);

// ─── Supabase Helpers ────────────────────────────────────────────────────────

let _outletCache = { data: null, expiresAt: 0 };

async function getOutletMap() {
  const now = Date.now();
  if (_outletCache.data && _outletCache.expiresAt > now) return _outletCache.data;

  const { data, error } = await supabase
    .from("outlets")
    .select("id, name")
    .eq("org_id", ORG_ID)
    .eq("is_active", true);

  if (error || !data) {
    console.error("⚠️  Failed to fetch outlets:", error?.message);
    return new Map();
  }

  const map = new Map(data.map((o) => [o.name.toLowerCase(), o.id]));
  if (map.size > 0) _outletCache = { data: map, expiresAt: now + 5 * 60 * 1000 };
  return map;
}

let _menuItemCache = { data: null, expiresAt: 0 };

async function getMenuItemPriceMap() {
  const now = Date.now();
  if (_menuItemCache.data && _menuItemCache.expiresAt > now) return _menuItemCache.data;

  const { data, error } = await supabase
    .from("menu_items")
    .select("name, price")
    .eq("org_id", ORG_ID)
    .eq("is_active", true);

  if (error || !data) {
    console.error("⚠️  Failed to fetch menu items:", error?.message);
    return new Map();
  }

  const map = new Map(data.map((m) => [m.name.toLowerCase(), m.price]));
  if (map.size > 0) _menuItemCache = { data: map, expiresAt: now + 5 * 60 * 1000 };
  return map;
}

let _categoryCache = { data: null, expiresAt: 0 };

async function getCategoryMap() {
  const now = Date.now();
  if (_categoryCache.data && _categoryCache.expiresAt > now) return _categoryCache.data;

  const { data, error } = await supabase
    .from("categories")
    .select("id, name")
    .eq("org_id", ORG_ID)
    .eq("type", "expense");

  if (error || !data) {
    console.error("⚠️  Failed to fetch categories:", error?.message);
    return new Map();
  }

  const map = new Map(data.map((c) => [c.name.toLowerCase(), c.id]));
  if (map.size > 0) _categoryCache = { data: map, expiresAt: now + 5 * 60 * 1000 };
  return map;
}

async function resolveOutletId(outletName) {
  const outlets = await getOutletMap();
  return outlets.get(outletName.toLowerCase()) ?? null;
}

async function getMenuItemPrice(itemName) {
  const menu = await getMenuItemPriceMap();
  return menu.get(itemName.toLowerCase()) ?? null;
}

async function resolveCategoryId(categoryName) {
  const categories = await getCategoryMap();

  if (categoryName) {
    const found = categories.get(categoryName.toLowerCase());
    if (found) return found;
  }

  const defaultName = (process.env.DEFAULT_EXPENSE_CATEGORY ?? "Grocery").toLowerCase();
  return categories.get(defaultName) ?? null;
}

// ─── Duplicate Detection ─────────────────────────────────────────────────────

function buildItemSignature(type, items) {
  return items
    .map((it) => {
      const name = it.itemName.toLowerCase();
      const quantity = typeof it.quantity === "number" ? it.quantity : 1;
      return type === "SALE" ? `${name}|${quantity}|${it.price}` : `${name}|${quantity}|${it.price}`;
    })
    .sort()
    .join("||");
}

function formatExpenseItem(item) {
  const quantity = typeof item.quantity === "number" ? item.quantity : 1;
  const unit = item.unit ?? "";
  return quantity === 1 && !unit
    ? `${item.itemName} @${item.price}`
    : `${item.itemName} x${quantity}${unit} @${item.price}`;
}

async function checkDuplicate(type, outletId, date, total, items, categoryId = null) {
  const sig = buildItemSignature(type, items);

  if (type === "SALE") {
    const { data: sales, error } = await supabase
      .from("sales")
      .select("id, sale_items(item_name, quantity, price)")
      .eq("org_id", ORG_ID)
      .eq("outlet_id", outletId)
      .eq("date", date)
      .eq("total_revenue", total);

    if (error || !sales) return false;

    for (const sale of sales) {
      const existingSig = buildItemSignature(
        "SALE",
        sale.sale_items.map((si) => ({
          itemName: si.item_name,
          quantity: si.quantity,
          price: si.price,
        }))
      );
      if (existingSig === sig) return true;
    }
    return false;
  } else {
    // Expenses are now stored as a single row with combined notes + total amount
    const newNotes = items.map(formatExpenseItem).join(", ");

    let query = supabase
      .from("expenses")
      .select("notes, amount")
      .eq("org_id", ORG_ID)
      .eq("outlet_id", outletId)
      .eq("date", date)
      .eq("amount", total);

    if (categoryId) query = query.eq("category_id", categoryId);

    const { data: expenses, error } = await query;

    if (error || !expenses) return false;

    return expenses.some((exp) => exp.notes === newNotes);
  }
}

// ─── Total Funds Calculator ──────────────────────────────────────────────────

async function getTotalFunds() {
  const [salesRes, expensesRes, capitalRes] = await Promise.all([
    supabase.from("sales").select("total_revenue").eq("org_id", ORG_ID),
    supabase.from("expenses").select("amount").eq("org_id", ORG_ID),
    supabase.from("capital_additions").select("amount").eq("org_id", ORG_ID),
  ]);

  const totalSales = (salesRes.data || []).reduce((s, r) => s + Number(r.total_revenue), 0);
  const totalExpenses = (expensesRes.data || []).reduce((s, r) => s + Number(r.amount), 0);
  const totalCapital = (capitalRes.data || []).reduce((s, r) => s + Number(r.amount), 0);

  return totalSales + totalCapital - totalExpenses;
}

// ─── DB Writers ──────────────────────────────────────────────────────────────

async function verifyInsertedRows(table, ids) {
  if (ids.length === 0) return { ok: false, error: `No ${table} row IDs returned after insert` };

  const { data, error } = await supabase.from(table).select("id").eq("org_id", ORG_ID).in("id", ids);
  if (error) return { ok: false, error: `${table} verification failed: ${error.message}` };

  const foundIds = new Set((data ?? []).map((row) => row.id));
  const missingCount = ids.filter((id) => !foundIds.has(id)).length;
  if (missingCount > 0) {
    return { ok: false, error: `${table} verification failed: ${missingCount} inserted row(s) missing` };
  }

  return { ok: true };
}

async function recordSale(outletId, date, items, total) {
  const { data: sale, error: saleErr } = await supabase
    .from("sales")
    .insert({
      org_id: ORG_ID,
      outlet_id: outletId,
      date,
      total_revenue: total,
      notes: items.map(it => `${it.itemName} x${it.quantity}`).join(", "),
    })
    .select("id")
    .single();

  if (saleErr || !sale) {
    return { ok: false, error: `Sale insert failed: ${saleErr?.message}` };
  }

  const saleItemsRows = items.map((it) => ({
    org_id: ORG_ID,
    sale_id: sale.id,
    item_name: it.itemName,
    quantity: it.quantity,
    price: it.price,
  }));

  const { data: insertedItems, error: itemsErr } = await supabase
    .from("sale_items")
    .insert(saleItemsRows)
    .select("id");

  if (itemsErr || insertedItems?.length !== saleItemsRows.length) {
    await supabase.from("sales").delete().eq("org_id", ORG_ID).eq("id", sale.id);
    return {
      ok: false,
      error: `Sale items insert failed: ${itemsErr?.message ?? `expected ${saleItemsRows.length} rows, received ${insertedItems?.length ?? 0}`}`,
    };
  }

  const saleVerification = await verifyInsertedRows("sales", [sale.id]);
  const itemVerification = await verifyInsertedRows("sale_items", insertedItems.map((row) => row.id));
  if (!saleVerification.ok || !itemVerification.ok) {
    await supabase.from("sales").delete().eq("org_id", ORG_ID).eq("id", sale.id);
    return { ok: false, error: saleVerification.error ?? itemVerification.error };
  }

  return { ok: true, verifiedRows: 1 + insertedItems.length };
}

async function recordExpense(outletId, categoryId, date, items, total) {
  const notes = items.map(formatExpenseItem).join(", ");

  const { data, error } = await supabase
    .from("expenses")
    .insert({
      org_id: ORG_ID,
      outlet_id: outletId,
      category_id: categoryId,
      amount: total,
      date,
      notes,
    })
    .select("id")
    .single();

  if (error || !data) {
    return { ok: false, error: `Expense insert failed: ${error?.message ?? "no inserted row returned"}` };
  }

  const verification = await verifyInsertedRows("expenses", [data.id]);
  if (!verification.ok) return verification;

  return { ok: true, verifiedRows: 1 };
}

// ─── Message Handler ─────────────────────────────────────────────────────────

bot.on("message", async (msg) => {
  if (!msg.text || !msg.chat) return;

  const chatId = String(msg.chat.id);
  const text = msg.text.trim();

  if (ALLOWED_GROUP_IDS.size > 0 && !ALLOWED_GROUP_IDS.has(chatId)) return;
  if (text.length < 10) return;

  const firstWord = text.split(/\s/)[0].toUpperCase();
  if (firstWord !== "SALE" && firstWord !== "EXPENSE" && firstWord !== "GROCERY") return;

  console.log(`\n📥 [${new Date().toISOString()}] ${msg.chat.title ?? "DM"} / ${msg.from?.first_name}: ${text.slice(0, 80)}`);

  const parsedResults = parseAll(text);

  for (const parsed of parsedResults) {
    if (!parsed.valid) {
      await bot.sendMessage(msg.chat.id, formatErrorReply(parsed), { reply_to_message_id: msg.message_id });
      continue;
    }

    const outletId = await resolveOutletId(parsed.outletName);

    if (!outletId) {
      const knownOutlets = await getOutletMap();
      const names = Array.from(knownOutlets.keys()).join(", ") || "(none)";
      await bot.sendMessage(msg.chat.id, formatErrorReply({
        valid: false,
        error: `Unknown outlet: "${parsed.outletName}"`,
        details: `Known outlets: ${names}. Check spelling or add it in Cafe Connect first.`,
      }), { reply_to_message_id: msg.message_id });
      continue;
    }

    if (parsed.type === "SALE") {
      const unknownItems = [];
      for (const item of parsed.items) {
        const price = await getMenuItemPrice(item.itemName);
        if (price === null) unknownItems.push(item.itemName);
      }

      if (unknownItems.length > 0) {
        await bot.sendMessage(msg.chat.id, formatErrorReply({
          valid: false,
          error: `Unknown item(s): "${unknownItems.join(", ")}"`,
          details: "Add these items to Menu Items in Cafe Connect before logging this sale.",
        }), { reply_to_message_id: msg.message_id });
        continue;
      }
    }

    let categoryId = null;
    if (parsed.type !== "SALE") {
      const categories = await getCategoryMap();
      categoryId = parsed.type === "GROCERY"
        ? categories.get("grocery") ?? null
        : await resolveCategoryId(parsed.categoryName);
      if (!categoryId) {
        const names = Array.from(categories.keys()).join(", ") || "(none)";
        const hint = parsed.type === "GROCERY"
          ? 'Required expense category "Grocery" was not found.'
          : parsed.categoryName
            ? `Unknown category: "${parsed.categoryName}".`
            : "No category specified and no default found.";
        await bot.sendMessage(msg.chat.id, formatErrorReply({
          valid: false,
          error: hint,
          details: `Known categories: ${names}.\nAdd "category: [name]" after the header, or add categories in Cafe Connect.`,
        }), { reply_to_message_id: msg.message_id });
        continue;
      }
    }

    const isDuplicate = await checkDuplicate(
      parsed.type,
      outletId,
      parsed.date,
      parsed.parsedTotal,
      parsed.items,
      categoryId
    );

    if (isDuplicate) {
      await bot.sendMessage(msg.chat.id, "⚠️ Duplicate entry detected — this data was already logged.", { reply_to_message_id: msg.message_id });
      continue;
    }

    let recordResult;
    if (parsed.type === "SALE") {
      recordResult = await recordSale(outletId, parsed.date, parsed.items, parsed.parsedTotal);
    } else {
      recordResult = await recordExpense(outletId, categoryId, parsed.date, parsed.items, parsed.parsedTotal);
    }

    if (!recordResult.ok) {
      await bot.sendMessage(msg.chat.id, formatErrorReply({
        valid: false,
        error: "Database write failed",
        details: recordResult.error,
      }), { reply_to_message_id: msg.message_id });
      continue;
    }

    let fundsText = "";
    try {
      const totalFunds = await getTotalFunds();
      fundsText = `\n\n💰 Updated Funds: ₹${totalFunds.toLocaleString("en-IN")}`;
    } catch (e) {
      console.error("⚠️  Failed to fetch total funds:", e.message);
    }

    await bot.sendMessage(msg.chat.id, formatSuccessReply(parsed) + fundsText, { reply_to_message_id: msg.message_id });
    console.log(`✅ [${new Date().toISOString()}] ${parsed.type} recorded — ${parsed.outletName} (${parsed.date}) — ₹${parsed.parsedTotal} — ${recordResult.verifiedRows} row(s) verified`);
  }
});

// ─── Error Handling ─────────────────────────────────────────────────────────

bot.on("polling_error", (err) => console.error("❌ Telegram polling error:", err.message));
bot.on("error", (err) => console.error("❌ Bot error:", err.message));

const shutdown = () => { console.log("\n👋 Shutting down..."); bot.stopPolling(); process.exit(0); };
process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);
