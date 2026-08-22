import { useState } from "react";
import { Link, useNavigate } from "react-router-dom";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/contexts/AuthContext";
import { useOrg } from "@/contexts/OrgContext";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { useToast } from "@/hooks/use-toast";
import { Coffee, Building, Ticket, ArrowLeft, LogOut } from "lucide-react";

const CURRENCIES = [
  { code: "INR", label: "₹ Indian Rupee" },
  { code: "USD", label: "$ US Dollar" },
  { code: "EUR", label: "€ Euro" },
  { code: "GBP", label: "£ British Pound" },
  { code: "AED", label: "د.إ UAE Dirham" },
];

const Onboarding = () => {
  const navigate = useNavigate();
  const { toast } = useToast();
  const { signOut } = useAuth();
  const { organizations, selectOrganization, refresh, loading: orgLoading } = useOrg();

  const [name, setName] = useState("");
  const [outletName, setOutletName] = useState("");
  const [currency, setCurrency] = useState("INR");
  const [creating, setCreating] = useState(false);

  const [inviteToken, setInviteToken] = useState("");
  const [joining, setJoining] = useState(false);

  const handleCreate = async (e: React.FormEvent) => {
    e.preventDefault();
    setCreating(true);

    // One RPC, one transaction: the organization, the owner membership, the
    // default expense categories and the first outlet all land together or not
    // at all. Doing this as separate client inserts can leave an organization
    // with no members, which RLS then hides from everyone including its creator.
    const { data, error } = await supabase.rpc("create_organization", {
      _name: name,
      _outlet_name: outletName || null,
      _currency: currency,
    });
    setCreating(false);

    if (error) {
      toast({ title: "Could not create business", description: error.message, variant: "destructive" });
      return;
    }

    await refresh();
    const created = Array.isArray(data) ? data[0] : data;
    if (created?.id) selectOrganization(created.id);
    toast({ title: "Business created", description: `${name} is ready.` });
    navigate("/", { replace: true });
  };

  const handleJoin = async (e: React.FormEvent) => {
    e.preventDefault();
    setJoining(true);
    const { data, error } = await supabase.rpc("accept_invite", { _token: inviteToken.trim() });
    setJoining(false);

    if (error) {
      toast({ title: "Could not join", description: error.message, variant: "destructive" });
      return;
    }

    await refresh();
    const joined = Array.isArray(data) ? data[0] : data;
    if (joined?.id) selectOrganization(joined.id);
    toast({ title: "Joined", description: `You now have access to ${joined?.name ?? "the business"}.` });
    navigate("/", { replace: true });
  };

  return (
    <div className="min-h-screen bg-muted/30 p-4 py-10">
      <div className="mx-auto max-w-4xl space-y-6">
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-3">
            <div className="flex h-11 w-11 items-center justify-center rounded-xl bg-primary text-primary-foreground">
              <Coffee className="h-6 w-6" />
            </div>
            <div>
              <h1 className="text-xl font-bold">Set up your business</h1>
              <p className="text-sm text-muted-foreground">
                Each business keeps its own outlets, menu, sales and expenses.
              </p>
            </div>
          </div>

          {organizations.length > 0 && !orgLoading ? (
            <Button variant="ghost" asChild>
              <Link to="/">
                <ArrowLeft className="mr-2 h-4 w-4" />
                Back
              </Link>
            </Button>
          ) : (
            <Button variant="ghost" onClick={signOut}>
              <LogOut className="mr-2 h-4 w-4" />
              Sign out
            </Button>
          )}
        </div>

        <div className="grid gap-6 md:grid-cols-2">
          <Card>
            <CardHeader>
              <div className="mb-1 flex h-9 w-9 items-center justify-center rounded-lg bg-primary/10 text-primary">
                <Building className="h-5 w-5" />
              </div>
              <CardTitle>Create a business</CardTitle>
              <CardDescription>
                You become the owner and can invite your managers and staff afterwards.
              </CardDescription>
            </CardHeader>
            <CardContent>
              <form onSubmit={handleCreate} className="space-y-4">
                <div className="space-y-2">
                  <Label htmlFor="orgName">Business name</Label>
                  <Input
                    id="orgName"
                    value={name}
                    onChange={(e) => setName(e.target.value)}
                    placeholder="Sunrise Cafe"
                    required
                  />
                </div>
                <div className="space-y-2">
                  <Label htmlFor="outletName">First outlet</Label>
                  <Input
                    id="outletName"
                    value={outletName}
                    onChange={(e) => setOutletName(e.target.value)}
                    placeholder="Main Branch"
                  />
                  <p className="text-xs text-muted-foreground">
                    Defaults to the business name. You can add more outlets later.
                  </p>
                </div>
                <div className="space-y-2">
                  <Label>Currency</Label>
                  <Select value={currency} onValueChange={setCurrency}>
                    <SelectTrigger>
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      {CURRENCIES.map((c) => (
                        <SelectItem key={c.code} value={c.code}>
                          {c.label}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
                <Button type="submit" className="w-full" disabled={creating}>
                  {creating ? "Creating…" : "Create business"}
                </Button>
              </form>
            </CardContent>
          </Card>

          <Card>
            <CardHeader>
              <div className="mb-1 flex h-9 w-9 items-center justify-center rounded-lg bg-primary/10 text-primary">
                <Ticket className="h-5 w-5" />
              </div>
              <CardTitle>Join with an invite</CardTitle>
              <CardDescription>
                Paste the invite code an owner or admin sent you.
              </CardDescription>
            </CardHeader>
            <CardContent>
              <form onSubmit={handleJoin} className="space-y-4">
                <div className="space-y-2">
                  <Label htmlFor="token">Invite code</Label>
                  <Input
                    id="token"
                    value={inviteToken}
                    onChange={(e) => setInviteToken(e.target.value)}
                    placeholder="a1b2c3…"
                    required
                  />
                  <p className="text-xs text-muted-foreground">
                    Invites are tied to the email address they were sent to.
                  </p>
                </div>
                <Button type="submit" variant="outline" className="w-full" disabled={joining}>
                  {joining ? "Joining…" : "Join business"}
                </Button>
              </form>
            </CardContent>
          </Card>
        </div>
      </div>
    </div>
  );
};

export default Onboarding;
