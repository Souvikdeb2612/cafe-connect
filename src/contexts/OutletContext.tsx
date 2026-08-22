import { createContext, useContext, useEffect, useState, ReactNode } from "react";
import { useOrg } from "@/contexts/OrgContext";

interface OutletContextType {
  selectedOutletId: string | null;
  setSelectedOutletId: (id: string | null) => void;
}

const OutletContext = createContext<OutletContextType | undefined>(undefined);

// Outlet ids belong to one organization, so the remembered selection is keyed
// per organization. A single shared key would carry an outlet across an org
// switch, leaving every page filtering on an outlet the new org cannot see --
// which reads to the user as "all my data vanished".
const storageKey = (orgId: string | null) =>
  orgId ? `cafe_selected_outlet:${orgId}` : null;

export const OutletProvider = ({ children }: { children: ReactNode }) => {
  const { orgId } = useOrg();
  const [selectedOutletId, setSelectedOutletIdState] = useState<string | null>(null);

  useEffect(() => {
    const key = storageKey(orgId);
    setSelectedOutletIdState(key ? localStorage.getItem(key) : null);
  }, [orgId]);

  const setSelectedOutletId = (id: string | null) => {
    const key = storageKey(orgId);
    if (key) {
      if (id) localStorage.setItem(key, id);
      else localStorage.removeItem(key);
    }
    setSelectedOutletIdState(id);
  };

  return (
    <OutletContext.Provider value={{ selectedOutletId, setSelectedOutletId }}>
      {children}
    </OutletContext.Provider>
  );
};

export const useOutlet = () => {
  const context = useContext(OutletContext);
  if (!context) throw new Error("useOutlet must be used within OutletProvider");
  return context;
};
