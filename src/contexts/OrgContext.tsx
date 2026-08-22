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
  organizations: Organization[];
  organization: Organization | null;
  orgId: string | null;
  role: OrgRole | null;
  /** owner or admin: may manage outlets, menu, members, capital. */
  isAdmin: boolean;
  /** owner, admin or outlet_manager: may record expenses and groceries. */
  canWrite: boolean;
  loading: boolean;
  selectOrganization: (id: string) => void;
  refresh: () => Promise<void>;
}

const STORAGE_KEY = "cafe.selectedOrgId";

const OrgContext = createContext<OrgContextType | undefined>(undefined);

export const OrgProvider = ({ children }: { children: ReactNode }) => {
  const { user, loading: authLoading } = useAuth();
  const [organizations, setOrganizations] = useState<Organization[]>([]);
  const [orgId, setOrgId] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);

  const refresh = useCallback(async () => {
    if (!user) {
      setOrganizations([]);
      setOrgId(null);
      setLoading(false);
      return;
    }

    // my_organizations() is a SECURITY DEFINER function rather than a plain
    // select: the app needs the membership list before an organization is
    // selected, and member counts across every org at once.
    const { data, error } = await supabase.rpc("my_organizations");
    if (error) {
      console.error("failed to load organizations", error);
      setOrganizations([]);
      setLoading(false);
      return;
    }

    const orgs = (data || []) as Organization[];
    setOrganizations(orgs);

    // Keep the stored choice only while it is still a real membership --
    // otherwise a removed member would keep querying an org they have lost.
    const stored = localStorage.getItem(STORAGE_KEY);
    const valid = stored && orgs.some((o) => o.id === stored) ? stored : orgs[0]?.id ?? null;
    setOrgId(valid);
    if (valid) {
      localStorage.setItem(STORAGE_KEY, valid);
    } else {
      localStorage.removeItem(STORAGE_KEY);
    }

    setLoading(false);
  }, [user]);

  useEffect(() => {
    if (authLoading) return;
    setLoading(true);
    refresh();
  }, [authLoading, refresh]);

  const selectOrganization = useCallback((id: string) => {
    setOrgId(id);
    localStorage.setItem(STORAGE_KEY, id);
  }, []);

  const organization = organizations.find((o) => o.id === orgId) ?? null;
  const role = organization?.role ?? null;

  return (
    <OrgContext.Provider
      value={{
        organizations,
        organization,
        orgId,
        role,
        isAdmin: role === "owner" || role === "admin",
        canWrite: role === "owner" || role === "admin" || role === "outlet_manager",
        loading: loading || authLoading,
        selectOrganization,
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
