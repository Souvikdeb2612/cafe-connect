import { NavLink, useLocation } from "react-router-dom";
import { useAuth } from "@/contexts/AuthContext";
import { useOrg } from "@/contexts/OrgContext";
import OutletSelector from "./OutletSelector";
import {
  LayoutDashboard,
  DollarSign,
  Receipt,
  Building2,
  Users,
  LogOut,
  Coffee,
  Menu,
  X,
  UtensilsCrossed,
  BarChart3,
  PieChart,
} from "lucide-react";
import { Button } from "@/components/ui/button";
import { useState } from "react";
import { cn } from "@/lib/utils";

const navItems = [
  { to: "/", icon: LayoutDashboard, label: "Dashboard" },
  { to: "/sales", icon: DollarSign, label: "Sales" },
  { to: "/expenses", icon: Receipt, label: "Expenses" },
];

const intelligenceItems = [
  { to: "/sales-intelligence", icon: BarChart3, label: "Sales Insights" },
  { to: "/expenses-intelligence", icon: PieChart, label: "Expense Insights" },
];

const adminItems = [
  { to: "/outlets", icon: Building2, label: "Outlets" },
  { to: "/users", icon: Users, label: "Users" },
  { to: "/menu-items", icon: UtensilsCrossed, label: "Items & Categories" },
];

const AppSidebar = () => {
  const { signOut, user } = useAuth();
  // Admin rights are per business, so they come from the org context rather
  // than from the session.
  const { isAdmin, organization, role } = useOrg();
  const [open, setOpen] = useState(false);
  const location = useLocation();

  const linkClass = (path: string) =>
    cn(
      "flex items-center gap-3 rounded-lg px-3 py-2.5 text-sm font-medium transition-all",
      location.pathname === path
        ? "bg-primary/10 text-primary shadow-ring"
        : "text-muted-foreground hover:bg-secondary hover:text-foreground"
    );

  const sidebarContent = (
    <div className="flex h-full flex-col">
      <div className="flex items-center gap-2.5 px-4 py-5 border-b border-border">
        <div className="flex h-9 w-9 items-center justify-center rounded-lg bg-primary text-primary-foreground">
          <Coffee className="h-5 w-5" />
        </div>
        <span className="text-lg font-serif font-semibold text-foreground">Cafe Manager</span>
      </div>

      {/* The business name, not a switcher: an account belongs to exactly one
          organization and knows nothing of any other. */}
      {organization && (
        <div className="px-4 pt-4">
          <div className="truncate text-sm font-medium text-foreground">{organization.name}</div>
          <div className="text-xs capitalize text-muted-foreground">{role?.replace("_", " ")}</div>
        </div>
      )}

      <div className="px-2 py-4">
        <OutletSelector />
      </div>

      <nav className="flex-1 space-y-1 px-2">
        {navItems.map((item) => (
          <NavLink key={item.to} to={item.to} className={linkClass(item.to)} onClick={() => setOpen(false)}>
            <item.icon className="h-4 w-4" />
            {item.label}
          </NavLink>
        ))}

        <div className="my-3 border-t border-border" />
        <p className="px-3 pb-1 text-xs font-semibold uppercase tracking-wider text-muted-foreground/60">
          Intelligence
        </p>
        {intelligenceItems.map((item) => (
          <NavLink key={item.to} to={item.to} className={linkClass(item.to)} onClick={() => setOpen(false)}>
            <item.icon className="h-4 w-4" />
            {item.label}
          </NavLink>
        ))}

        {isAdmin && (
          <>
            <div className="my-3 border-t border-border" />
            <p className="px-3 pb-1 text-xs font-semibold uppercase tracking-wider text-muted-foreground/60">
              Admin
            </p>
            {adminItems.map((item) => (
              <NavLink key={item.to} to={item.to} className={linkClass(item.to)} onClick={() => setOpen(false)}>
                <item.icon className="h-4 w-4" />
                {item.label}
              </NavLink>
            ))}
          </>
        )}
      </nav>

      <div className="border-t border-border p-3">
        <div className="mb-2 truncate px-3 text-xs text-muted-foreground">{user?.email}</div>
        <button
          onClick={signOut}
          className="flex w-full items-center gap-3 rounded-lg px-3 py-2 text-sm text-muted-foreground hover:bg-secondary hover:text-foreground transition-colors"
        >
          <LogOut className="h-4 w-4" />
          Sign Out
        </button>
      </div>
    </div>
  );

  return (
    <>
      <Button
        variant="ghost"
        size="icon"
        className="fixed top-3 left-3 z-50 md:hidden"
        onClick={() => setOpen(!open)}
      >
        {open ? <X className="h-5 w-5" /> : <Menu className="h-5 w-5" />}
      </Button>

      {open && (
        <div className="fixed inset-0 z-40 bg-foreground/20 md:hidden" onClick={() => setOpen(false)} />
      )}

      <aside
        className={cn(
          "fixed inset-y-0 left-0 z-40 w-64 bg-card border-r border-border transition-transform md:translate-x-0 md:static md:z-auto md:h-screen md:sticky md:top-0 shadow-whisper overflow-y-auto",
          open ? "translate-x-0" : "-translate-x-full"
        )}
      >
        {sidebarContent}
      </aside>
    </>
  );
};

export default AppSidebar;
