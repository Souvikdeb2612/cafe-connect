import { useEffect, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { useOrg } from "@/contexts/OrgContext";
import { useOutlet } from "@/contexts/OutletContext";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Store } from "lucide-react";

interface Outlet {
  id: string;
  name: string;
}

const OutletSelector = () => {
  const { orgId } = useOrg();
  const { selectedOutletId, setSelectedOutletId } = useOutlet();
  const [outlets, setOutlets] = useState<Outlet[]>([]);

  useEffect(() => {
    if (!orgId) {
      setOutlets([]);
      return;
    }

    let cancelled = false;
    const fetchOutlets = async () => {
      // RLS already restricts this to the caller's organizations; the explicit
      // filter keeps a multi-business owner from seeing both businesses'
      // outlets in one list.
      const { data } = await supabase
        .from("outlets")
        .select("id, name")
        .eq("org_id", orgId)
        .eq("is_active", true)
        .order("name");

      if (cancelled) return;
      setOutlets(data || []);

      // Only default the selection when there isn't a valid one for this org.
      if (!selectedOutletId || (selectedOutletId !== "all" && !(data || []).some((o) => o.id === selectedOutletId))) {
        setSelectedOutletId("all");
      }
    };

    fetchOutlets();
    return () => {
      cancelled = true;
    };
  }, [orgId]);

  if (outlets.length === 0) return null;

  return (
    <div className="px-2">
      <Select value={selectedOutletId || ""} onValueChange={setSelectedOutletId}>
        <SelectTrigger className="w-full bg-sidebar-accent border-sidebar-border text-sidebar-foreground">
          <Store className="h-4 w-4 mr-2 shrink-0" />
          <SelectValue placeholder="Select outlet" />
        </SelectTrigger>
        <SelectContent>
          <SelectItem value="all">All Outlets</SelectItem>
          {outlets.map((o) => (
            <SelectItem key={o.id} value={o.id}>{o.name}</SelectItem>
          ))}
        </SelectContent>
      </Select>
    </div>
  );
};

export default OutletSelector;
