import { useOrg } from "@/contexts/OrgContext";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Building } from "lucide-react";
import { Link } from "react-router-dom";
import { Plus } from "lucide-react";

const OrgSwitcher = () => {
  const { organizations, orgId, selectOrganization, role } = useOrg();

  // A single-business account gets a label, not a control it never needs.
  if (organizations.length <= 1) {
    const only = organizations[0];
    if (!only) return null;
    return (
      <div className="px-2">
        <div className="flex items-center gap-2 rounded-md bg-secondary px-3 py-2">
          <Building className="h-4 w-4 shrink-0 text-muted-foreground" />
          <div className="min-w-0 flex-1">
            <div className="truncate text-sm font-medium text-foreground">{only.name}</div>
            <div className="text-xs capitalize text-muted-foreground">{role?.replace("_", " ")}</div>
          </div>
        </div>
        <Link
          to="/onboarding"
          className="mt-1 flex items-center gap-2 px-3 py-1.5 text-xs text-muted-foreground hover:text-foreground"
        >
          <Plus className="h-3 w-3" />
          Add another business
        </Link>
      </div>
    );
  }

  return (
    <div className="px-2">
      <Select value={orgId ?? ""} onValueChange={selectOrganization}>
        <SelectTrigger className="w-full bg-sidebar-accent border-sidebar-border text-sidebar-foreground">
          <Building className="h-4 w-4 mr-2 shrink-0" />
          <SelectValue placeholder="Select business" />
        </SelectTrigger>
        <SelectContent>
          {organizations.map((o) => (
            <SelectItem key={o.id} value={o.id}>
              {o.name}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
      <Link
        to="/onboarding"
        className="mt-1 flex items-center gap-2 px-3 py-1.5 text-xs text-muted-foreground hover:text-foreground"
      >
        <Plus className="h-3 w-3" />
        Add another business
      </Link>
    </div>
  );
};

export default OrgSwitcher;
