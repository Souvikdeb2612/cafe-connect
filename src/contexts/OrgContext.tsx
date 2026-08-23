import { createContext, useCallback, useContext, useEffect, useState, ReactNode } from "react";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/contexts/AuthContext";

export type OrgRole = "owner" | "admin" | "outlet_manager" | "staff";

export interface Organization {
  id: string;
  name: string;
  slug: string;
  currency: string;
  role: OrgRole;
  member_count: number;
  created_at: string;
}

interface OrgContextType {
  organization: Organization | null;
  orgId: string | null;
  role: OrgRole | null;
  /** owner or admin: may manage outlets, menu, members, capital. */
  isAdmin: boolean;
  /** owner, admin or outlet_manager: may record expenses and groceries. */
  canWrite: boolean;
  loading: boolean;
  refresh: () => Promise<void>;
}

const OrgContext = createContext<OrgContextType | undefined>(undefined);

/**
 * The one business this account belongs to.
 *
 * Each organization has its own owner and staff, and none of them knows the
 * others exist -- so there is no switcher, no selection, and nothing to
 * remember between sessions. A user belongs to exactly one organization, which
 * the database enforces with a unique index on org_members(user_id); the two
 * provisioning RPCs refuse a second membership with a message rather than
 * letting one appear that the app could not reach.
 */
export const OrgProvider = ({ children }: { children: ReactNode }) => {
  const { user, loading: authLoading } = useAuth();
  const [organization, setOrganization] = useState<Organization | null>(null);
  const [loading, setLoading] = useState(true);

  const refresh = useCallback(async () => {
    if (!user) {
      setOrganization(null);
      setLoading(false);
      return;
    }

    // A SECURITY DEFINER function rather than a plain select: the app needs the
    // membership and its member count before it knows which org it is in.
    const { data, error } = await supabase.rpc("my_organization");
    if (error) {
      console.error("failed to load organization", error);
      setOrganization(null);
      setLoading(false);
      return;
    }

    const rows = (data || []) as Organization[];
    setOrganization(rows[0] ?? null);
    setLoading(false);
  }, [user]);

  useEffect(() => {
    if (authLoading) return;
    setLoading(true);
    refresh();
  }, [authLoading, refresh]);

  const role = organization?.role ?? null;

  return (
    <OrgContext.Provider
      value={{
        organization,
        orgId: organization?.id ?? null,
        role,
        isAdmin: role === "owner" || role === "admin",
        canWrite: role === "owner" || role === "admin" || role === "outlet_manager",
        loading: loading || authLoading,
        refresh,
      }}
    >
      {children}
    </OrgContext.Provider>
  );
};

export const useOrg = () => {
  const context = useContext(OrgContext);
  if (!context) throw new Error("useOrg must be used within an OrgProvider");
  return context;
};
