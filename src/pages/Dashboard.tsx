import { useEffect, useState } from "react";
import { formatMoney, currencySymbol } from "@/lib/currency";
import { supabase } from "@/integrations/supabase/client";
import { useOutlet } from "@/contexts/OutletContext";
import { useOrg } from "@/contexts/OrgContext";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Skeleton } from "@/components/ui/skeleton";
import { Dialog, DialogContent, DialogHeader, DialogTitle, DialogFooter } from "@/components/ui/dialog";
import {
  DollarSign,
  Receipt,
  TrendingUp,
  Wallet,
  Plus,
  ChevronLeft,
  ChevronRight,
  BarChart3,
  PieChart,
} from "lucide-react";
import { XAxis, YAxis, CartesianGrid, Tooltip, ResponsiveContainer, LineChart, Line } from "recharts";
import { format, startOfMonth, endOfMonth, subMonths, addMonths, eachDayOfInterval, isBefore } from "date-fns";
import { Area, AreaChart } from "recharts";
import { toast } from "sonner";

const Dashboard = () => {
  const { selectedOutletId } = useOutlet();
  // Scope and currency both follow the selected business.
  const { orgId, organization } = useOrg();
  const [selectedMonth, setSelectedMonth] = useState(new Date());
  const [kpiLoading, setKpiLoading] = useState(false);
  const [monthSales, setMonthSales] = useState(0);
  const [monthExpenses, setMonthExpenses] = useState(0);
  const [salesCount, setSalesCount] = useState(0);
  const [expensesCount, setExpensesCount] = useState(0);
  const [monthlySales, setMonthlySales] = useState<any[]>([]);
  const [monthlyExpenses, setMonthlyExpenses] = useState<any[]>([]);
  const [dailyFunds, setDailyFunds] = useState<any[]>([]);
  const [totalFunds, setTotalFunds] = useState(0);
  const [capitalModalOpen, setCapitalModalOpen] = useState(false);
  const [capitalAmount, setCapitalAmount] = useState("");
  const [capitalNote, setCapitalNote] = useState("");
  const [submitting, setSubmitting] = useState(false);

  const isAll = selectedOutletId === "all";

  const monthStart = format(startOfMonth(selectedMonth), "yyyy-MM-dd");
  const monthEnd = format(endOfMonth(selectedMonth), "yyyy-MM-dd");
  const monthLabel = format(selectedMonth, "MMMM yyyy");

  const goToPrevMonth = () => setSelectedMonth((prev) => subMonths(prev, 1));
  const goToNextMonth = () => {
    const next = addMonths(selectedMonth, 1);
    if (format(next, "yyyy-MM") <= format(new Date(), "yyyy-MM")) setSelectedMonth(next);
  };
  const isCurrentMonth = format(selectedMonth, "yyyy-MM") === format(new Date(), "yyyy-MM");

  useEffect(() => {
    if (!orgId || !selectedOutletId) return;
    fetchTotalFunds();
    fetchKPIs();
    fetchMonthlySales();
    fetchMonthlyExpenses();
    fetchDailyFunds();
  }, [orgId, selectedOutletId, selectedMonth]);

  // Every query is scoped to the selected business first, then to the selected
  // outlet. Capital is held at business level and so is never narrowed by the
  // outlet filter -- it uses applyOrgScope directly.
  const applyOrgScope = (query: any) => query.eq("org_id", orgId);

  const applyScope = (query: any) => {
    const scoped = applyOrgScope(query);
    if (!isAll) return scoped.eq("outlet_id", selectedOutletId);
    return scoped;
  };

  const fetchTotalFunds = async () => {
    const [sales, expenses, capital] = await Promise.all([
      applyScope(supabase.from("sales").select("total_revenue")),
      applyScope(supabase.from("expenses").select("amount")),
      applyOrgScope(supabase.from("capital_additions").select("amount")),
    ]);
    const s = (sales.data || []).reduce((sum, r) => sum + Number(r.total_revenue), 0);
    const e = (expenses.data || []).reduce((sum, r) => sum + Number(r.amount), 0);
    const c = (capital.data || []).reduce((sum, r) => sum + Number(r.amount), 0);
    setTotalFunds(s - e + c);
  };

  const handleAddCapital = async () => {
    const amount = parseFloat(capitalAmount);
    if (!amount || amount <= 0) {
      toast.error("Please enter a valid amount");
      return;
    }
    setSubmitting(true);
    const { error } = await supabase.from("capital_additions").insert({
      org_id: orgId,
      amount,
      note: capitalNote || null,
    });
    setSubmitting(false);
    if (error) {
      toast.error("Failed to add capital: " + error.message);
      return;
    }
    toast.success("Capital added successfully");
    setCapitalAmount("");
    setCapitalNote("");
    setCapitalModalOpen(false);
    fetchTotalFunds();
  };

  const fetchKPIs = async () => {
    setKpiLoading(true);
    let salesQ = supabase.from("sales").select("total_revenue").gte("date", monthStart).lte("date", monthEnd);
    let expensesQ = supabase.from("expenses").select("amount").gte("date", monthStart).lte("date", monthEnd);

    const [sales, expenses] = await Promise.all([applyScope(salesQ), applyScope(expensesQ)]);
    const salesData = sales.data || [];
    const expensesData = expenses.data || [];
    setMonthSales(salesData.reduce((s, r) => s + Number(r.total_revenue), 0));
    setMonthExpenses(expensesData.reduce((s, r) => s + Number(r.amount), 0));
    setSalesCount(salesData.length);
    setExpensesCount(expensesData.length);
    setKpiLoading(false);
  };

  const fetchMonthlySales = async () => {
    const months = Array.from({ length: 6 }, (_, i) => {
      const d = subMonths(selectedMonth, 5 - i);
      return {
        start: format(startOfMonth(d), "yyyy-MM-dd"),
        end: format(endOfMonth(d), "yyyy-MM-dd"),
        label: format(d, "MMM"),
      };
    });

    const results = await Promise.all(
      months.map(async (m) => {
        let q = supabase.from("sales").select("total_revenue").gte("date", m.start).lte("date", m.end);
        const { data } = await applyScope(q);
        return { name: m.label, revenue: (data || []).reduce((s, r) => s + Number(r.total_revenue), 0) };
      }),
    );
    setMonthlySales(results);
  };

  const fetchMonthlyExpenses = async () => {
    const months = Array.from({ length: 6 }, (_, i) => {
      const d = subMonths(selectedMonth, 5 - i);
      return {
        start: format(startOfMonth(d), "yyyy-MM-dd"),
        end: format(endOfMonth(d), "yyyy-MM-dd"),
        label: format(d, "MMM"),
      };
    });

    const results = await Promise.all(
      months.map(async (m) => {
        let q = supabase.from("expenses").select("amount").gte("date", m.start).lte("date", m.end);
        const { data } = await applyScope(q);
        return { name: m.label, expenses: (data || []).reduce((s, r) => s + Number(r.amount), 0) };
      }),
    );
    setMonthlyExpenses(results);
  };

  const fetchDailyFunds = async () => {
    const beforeMonthStart = monthStart;
    const [preSales, preExpenses, preCapital] = await Promise.all([
      applyScope(supabase.from("sales").select("total_revenue").lt("date", beforeMonthStart)),
      applyScope(supabase.from("expenses").select("amount").lt("date", beforeMonthStart)),
      applyOrgScope(supabase.from("capital_additions").select("amount").lt("date", beforeMonthStart)),
    ]);
    const startingBalance =
      (preSales.data || []).reduce((s, r) => s + Number(r.total_revenue), 0) -
      (preExpenses.data || []).reduce((s, r) => s + Number(r.amount), 0) +
      (preCapital.data || []).reduce((s, r) => s + Number(r.amount), 0);

    const [mSales, mExpenses, mCapital] = await Promise.all([
      applyScope(supabase.from("sales").select("total_revenue, date").gte("date", monthStart).lte("date", monthEnd)),
      applyScope(supabase.from("expenses").select("amount, date").gte("date", monthStart).lte("date", monthEnd)),
      applyOrgScope(supabase.from("capital_additions").select("amount, date").gte("date", monthStart).lte("date", monthEnd)),
    ]);

    const dailyMap: Record<string, number> = {};
    (mSales.data || []).forEach((r) => {
      dailyMap[r.date] = (dailyMap[r.date] || 0) + Number(r.total_revenue);
    });
    (mExpenses.data || []).forEach((r) => {
      dailyMap[r.date] = (dailyMap[r.date] || 0) - Number(r.amount);
    });
    (mCapital.data || []).forEach((r) => {
      dailyMap[r.date] = (dailyMap[r.date] || 0) + Number(r.amount);
    });

    const today = new Date();
    const endDate = isBefore(endOfMonth(selectedMonth), today) ? endOfMonth(selectedMonth) : today;
    const days = eachDayOfInterval({ start: startOfMonth(selectedMonth), end: endDate });

    let cumulative = startingBalance;
    const result = days.map((d) => {
      const key = format(d, "yyyy-MM-dd");
      cumulative += dailyMap[key] || 0;
      return { name: format(d, "dd"), funds: cumulative };
    });
    setDailyFunds(result);
  };

  const profit = monthSales - monthExpenses;
  const avgSale = salesCount > 0 ? Math.round(monthSales / salesCount) : 0;
  const avgExpense = expensesCount > 0 ? Math.round(monthExpenses / expensesCount) : 0;

  const kpis = [
    { title: "Total Sales", value: monthSales, icon: DollarSign, color: "text-primary" },
    { title: "Total Expenses", value: monthExpenses, icon: Receipt, color: "text-destructive" },
    { title: "Profit", value: profit, icon: TrendingUp, color: profit >= 0 ? "text-success" : "text-destructive" },
    { title: "Avg. Sale", value: avgSale, icon: BarChart3, color: "text-primary", subtitle: `${salesCount} entries` },
    {
      title: "Avg. Expense",
      value: avgExpense,
      icon: PieChart,
      color: "text-destructive",
      subtitle: `${expensesCount} entries`,
    },
  ];

  const tooltipStyle = {
    backgroundColor: "hsl(43 33% 97%)",
    border: "1px solid hsl(40 20% 91%)",
    borderRadius: "8px",
    color: "hsl(60 4% 9%)",
    fontSize: "13px",
    boxShadow: "rgba(0,0,0,0.05) 0px 4px 24px",
  };

  return (
    <div className="space-y-8">
      {/* Header */}
      <div className="flex flex-col sm:flex-row items-start sm:items-center justify-between gap-4">
        <div>
          <h1 className="text-3xl font-serif font-semibold tracking-tight">Dashboard</h1>
          {isAll && <p className="text-sm text-muted-foreground mt-1">All Outlets</p>}
        </div>
        <button
          onClick={() => setCapitalModalOpen(true)}
          className="flex items-center gap-2.5 rounded-lg border border-border bg-card px-4 py-2.5 shadow-ring hover:shadow-ring-hover transition-shadow cursor-pointer"
          title="Total in-hand funds (all time). Click to add capital."
        >
          <Wallet className="h-4 w-4 text-primary" />
          <div className="text-left">
            <p className="text-xs text-muted-foreground leading-none mb-0.5">In-Hand Funds</p>
            <p className={`text-sm font-semibold ${totalFunds >= 0 ? "text-success" : "text-destructive"}`}>
              {formatMoney(totalFunds, organization?.currency)}
            </p>
          </div>
          <Plus className="h-3 w-3 text-muted-foreground ml-1" />
        </button>
      </div>

      {/* Month Selector */}
      <div className="flex items-center gap-3">
        <Button variant="outline" size="icon" onClick={goToPrevMonth} className="h-8 w-8 rounded-lg">
          <ChevronLeft className="h-4 w-4" />
        </Button>
        <span className="text-sm font-medium min-w-[140px] text-center text-foreground">{monthLabel}</span>
        <Button
          variant="outline"
          size="icon"
          onClick={goToNextMonth}
          disabled={isCurrentMonth}
          className="h-8 w-8 rounded-lg"
        >
          <ChevronRight className="h-4 w-4" />
        </Button>
      </div>

      {/* KPI Cards */}
      <div className="grid gap-4 grid-cols-2 sm:grid-cols-3 lg:grid-cols-5">
        {kpiLoading
          ? Array.from({ length: 5 }).map((_, i) => (
              <Card key={i} className="shadow-ring border-0">
                <CardHeader className="pb-2">
                  <Skeleton className="h-3 w-24" />
                </CardHeader>
                <CardContent>
                  <Skeleton className="h-7 w-20" />
                </CardContent>
              </Card>
            ))
          : kpis.map((kpi) => (
              <Card key={kpi.title} className="shadow-ring border-0 hover:shadow-ring-hover transition-shadow">
                <CardHeader className="flex flex-row items-center justify-between pb-2">
                  <CardTitle className="text-xs font-medium uppercase tracking-wide text-muted-foreground">
                    {kpi.title}
                  </CardTitle>
                  <kpi.icon className={`h-4 w-4 ${kpi.color} opacity-70`} />
                </CardHeader>
                <CardContent>
                  <div className="text-2xl font-serif font-semibold">{formatMoney(kpi.value, organization?.currency)}</div>
                  {"subtitle" in kpi && kpi.subtitle && (
                    <p className="text-xs text-muted-foreground mt-1">{kpi.subtitle}</p>
                  )}
                </CardContent>
              </Card>
            ))}
      </div>

      {/* Charts */}
      <div className="grid gap-6 lg:grid-cols-2">
        <Card className="shadow-ring border-0">
          <CardHeader>
            <CardTitle className="text-base font-serif">Monthly Revenue Trend</CardTitle>
          </CardHeader>
          <CardContent>
            <ResponsiveContainer width="100%" height={280}>
              <LineChart data={monthlySales}>
                <CartesianGrid strokeDasharray="3 3" stroke="hsl(40 20% 91%)" />
                <XAxis dataKey="name" stroke="hsl(48 4% 50%)" fontSize={12} />
                <YAxis stroke="hsl(48 4% 50%)" fontSize={12} />
                <Tooltip contentStyle={tooltipStyle} />
                <Line
                  type="monotone"
                  dataKey="revenue"
                  stroke="hsl(18 55% 52%)"
                  strokeWidth={2}
                  dot={{ fill: "hsl(18 55% 52%)", r: 4 }}
                />
              </LineChart>
            </ResponsiveContainer>
          </CardContent>
        </Card>

        <Card className="shadow-ring border-0">
          <CardHeader>
            <CardTitle className="text-base font-serif">Monthly Expenses Trend</CardTitle>
          </CardHeader>
          <CardContent>
            <ResponsiveContainer width="100%" height={280}>
              <LineChart data={monthlyExpenses}>
                <CartesianGrid strokeDasharray="3 3" stroke="hsl(40 20% 91%)" />
                <XAxis dataKey="name" stroke="hsl(48 4% 50%)" fontSize={12} />
                <YAxis stroke="hsl(48 4% 50%)" fontSize={12} />
                <Tooltip contentStyle={tooltipStyle} />
                <Line
                  type="monotone"
                  dataKey="expenses"
                  stroke="hsl(0 50% 45%)"
                  strokeWidth={2}
                  dot={{ fill: "hsl(0 50% 45%)", r: 4 }}
                />
              </LineChart>
            </ResponsiveContainer>
          </CardContent>
        </Card>
      </div>

      <Card className="shadow-ring border-0">
        <CardHeader>
          <CardTitle className="text-base font-serif">Daily In-Hand Funds</CardTitle>
        </CardHeader>
        <CardContent>
          <ResponsiveContainer width="100%" height={280}>
            <AreaChart data={dailyFunds}>
              <defs>
                <linearGradient id="fundsGradient" x1="0" y1="0" x2="0" y2="1">
                  <stop offset="5%" stopColor="hsl(18 55% 52%)" stopOpacity={0.2} />
                  <stop offset="95%" stopColor="hsl(18 55% 52%)" stopOpacity={0} />
                </linearGradient>
              </defs>
              <CartesianGrid strokeDasharray="3 3" stroke="hsl(40 20% 91%)" />
              <XAxis dataKey="name" stroke="hsl(48 4% 50%)" fontSize={12} />
              <YAxis stroke="hsl(48 4% 50%)" fontSize={12} />
              <Tooltip
                contentStyle={tooltipStyle}
                formatter={(value: number) => [formatMoney(value, organization?.currency), "Funds"]}
              />
              <Area
                type="monotone"
                dataKey="funds"
                stroke="hsl(18 55% 52%)"
                strokeWidth={2}
                fill="url(#fundsGradient)"
              />
            </AreaChart>
          </ResponsiveContainer>
        </CardContent>
      </Card>

      {/* Capital Modal */}
      <Dialog open={capitalModalOpen} onOpenChange={setCapitalModalOpen}>
        <DialogContent className="sm:max-w-md">
          <DialogHeader>
            <DialogTitle className="font-serif">Add Capital</DialogTitle>
          </DialogHeader>
          <div className="space-y-4 py-2">
            <div>
              <label className="text-sm font-medium text-foreground">Amount ({currencySymbol(organization?.currency)})</label>
              <Input
                type="number"
                placeholder="Enter amount"
                value={capitalAmount}
                onChange={(e) => setCapitalAmount(e.target.value)}
                min="0"
              />
            </div>
            <div>
              <label className="text-sm font-medium text-foreground">Note (optional)</label>
              <Input
                placeholder="e.g. Investor funding, personal savings"
                value={capitalNote}
                onChange={(e) => setCapitalNote(e.target.value)}
              />
            </div>
          </div>
          <DialogFooter>
            <Button variant="outline" onClick={() => setCapitalModalOpen(false)}>
              Cancel
            </Button>
            <Button onClick={handleAddCapital} disabled={submitting}>
              {submitting ? "Adding..." : "Add Capital"}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
};

export default Dashboard;
