import { useCallback, useEffect, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/contexts/AuthContext";
import { useOrg, OrgRole } from "@/contexts/OrgContext";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { Dialog, DialogContent, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { useToast } from "@/hooks/use-toast";
import { Badge } from "@/components/ui/badge";
import { Checkbox } from "@/components/ui/checkbox";
import { Copy, UserPlus, Trash2, ShieldAlert } from "lucide-react";

interface Member {
  user_id: string;
  role: OrgRole;
  full_name: string;
  email: string;
  outlet_ids: string[];
}

interface Outlet {
  id: string;
  name: string;
}

interface Invite {
  id: string;
  email: string;
  role: string;
  token: string;
  outlet_ids: string[];
  accepted_at: string | null;
  expires_at: string;
}

const ASSIGNABLE_ROLES: { value: OrgRole; label: string; hint: string }[] = [
  { value: "owner", label: "Owner", hint: "Full control, including billing and deleting the business" },
  { value: "admin", label: "Admin", hint: "Manage outlets, menu, members and capital" },
  { value: "outlet_manager", label: "Outlet Manager", hint: "Record sales, expenses and groceries" },
  { value: "staff", label: "Staff", hint: "Record sales at assigned outlets" },
];

const UserManagement = () => {
  const { toast } = useToast();
  const { user } = useAuth();
  const { orgId, organization, isAdmin, role: myRole, refresh: refreshOrgs } = useOrg();

  const [members, setMembers] = useState<Member[]>([]);
  const [outlets, setOutlets] = useState<Outlet[]>([]);
  const [invites, setInvites] = useState<Invite[]>([]);
  const [loading, setLoading] = useState(true);

  const [dialogOpen, setDialogOpen] = useState(false);
  const [selected, setSelected] = useState<Member | null>(null);
  const [newRole, setNewRole] = useState<OrgRole>("staff");
  const [selectedOutlets, setSelectedOutlets] = useState<string[]>([]);

  const [inviteEmail, setInviteEmail] = useState("");
  const [inviteRole, setInviteRole] = useState<OrgRole>("staff");
  const [inviteOutlets, setInviteOutlets] = useState<string[]>([]);
  const [inviting, setInviting] = useState(false);

  const fetchAll = useCallback(async () => {
    if (!orgId) return;
    setLoading(true);

    const [{ data: memberRows }, { data: outletRows }, { data: assignments }, { data: inviteRows }] =
      await Promise.all([
        supabase.from("org_members").select("user_id, role").eq("org_id", orgId),
        supabase.from("outlets").select("id, name").eq("org_id", orgId).order("name"),
        supabase.from("user_outlets").select("user_id, outlet_id").eq("org_id", orgId),
        supabase
          .from("org_invites")
          .select("id, email, role, token, outlet_ids, accepted_at, expires_at")
          .eq("org_id", orgId)
          .is("accepted_at", null)
          .order("created_at", { ascending: false }),
      ]);

    // org_members references auth.users rather than profiles, so PostgREST
    // cannot embed the profile -- fetch the names in a second round trip.
    const ids = (memberRows || []).map((m) => m.user_id);
    const { data: profiles } = ids.length
      ? await supabase.from("profiles").select("id, full_name, email").in("id", ids)
      : { data: [] as any[] };

    setMembers(
      (memberRows || []).map((m) => {
        const profile = (profiles || []).find((p: any) => p.id === m.user_id);
        return {
          user_id: m.user_id,
          role: m.role as OrgRole,
          full_name: profile?.full_name || "",
          email: profile?.email || "",
          outlet_ids: (assignments || [])
            .filter((a) => a.user_id === m.user_id)
            .map((a) => a.outlet_id),
        };
      })
    );
    setOutlets(outletRows || []);
    setInvites(inviteRows || []);
    setLoading(false);
  }, [orgId]);

  useEffect(() => {
    fetchAll();
  }, [fetchAll]);

  const handleManage = (m: Member) => {
    setSelected(m);
    setNewRole(m.role);
    setSelectedOutlets(m.outlet_ids);
    setDialogOpen(true);
  };

  const handleSave = async () => {
    if (!selected || !orgId) return;

    const { error: roleError } = await supabase
      .from("org_members")
      .update({ role: newRole })
      .eq("org_id", orgId)
      .eq("user_id", selected.user_id);

    if (roleError) {
      // Most likely the last-owner guard in the database.
      toast({ title: "Could not change role", description: roleError.message, variant: "destructive" });
      return;
    }

    // Replace the outlet assignment set. Admins and owners ignore it anyway --
    // they can reach every outlet in the business.
    await supabase.from("user_outlets").delete().eq("org_id", orgId).eq("user_id", selected.user_id);
    if (selectedOutlets.length > 0 && newRole !== "owner" && newRole !== "admin") {
      const { error } = await supabase.from("user_outlets").insert(
        selectedOutlets.map((oid) => ({ org_id: orgId, user_id: selected.user_id, outlet_id: oid }))
      );
      if (error) {
        toast({ title: "Could not save outlets", description: error.message, variant: "destructive" });
        return;
      }
    }

    setDialogOpen(false);
    toast({ title: "Member updated" });
    fetchAll();
    // Own role may have changed, which changes what this session may do.
    if (selected.user_id === user?.id) refreshOrgs();
  };

  const handleRemove = async (m: Member) => {
    if (!orgId) return;
    if (!window.confirm(`Remove ${m.full_name || m.email} from ${organization?.name}?`)) return;

    await supabase.from("user_outlets").delete().eq("org_id", orgId).eq("user_id", m.user_id);
    const { error } = await supabase
      .from("org_members")
      .delete()
      .eq("org_id", orgId)
      .eq("user_id", m.user_id);

    if (error) {
      toast({ title: "Could not remove member", description: error.message, variant: "destructive" });
      return;
    }
    toast({ title: "Member removed" });
    fetchAll();
  };

  const handleInvite = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!orgId) return;
    setInviting(true);

    const { data, error } = await supabase
      .from("org_invites")
      .insert({
        org_id: orgId,
        email: inviteEmail.trim().toLowerCase(),
        role: inviteRole,
        outlet_ids: inviteOutlets,
        invited_by: user?.id,
      })
      .select("token")
      .single();

    setInviting(false);
    if (error) {
      toast({ title: "Could not create invite", description: error.message, variant: "destructive" });
      return;
    }

    await copyInviteLink(data.token);
    setInviteEmail("");
    setInviteOutlets([]);
    fetchAll();
  };

  const copyInviteLink = async (token: string) => {
    const link = `${window.location.origin}/invite/${token}`;
    try {
      await navigator.clipboard.writeText(link);
      toast({ title: "Invite link copied", description: "Send it to the person you invited." });
    } catch {
      // Clipboard is unavailable over plain http and in some browsers; showing
      // the link beats silently doing nothing.
      toast({ title: "Invite link", description: link });
    }
  };

  const handleRevoke = async (invite: Invite) => {
    const { error } = await supabase.from("org_invites").delete().eq("id", invite.id);
    if (error) {
      toast({ title: "Could not revoke", description: error.message, variant: "destructive" });
      return;
    }
    toast({ title: "Invite revoked" });
    fetchAll();
  };

  const toggle = (list: string[], setList: (v: string[]) => void, id: string) =>
    setList(list.includes(id) ? list.filter((x) => x !== id) : [...list, id]);

  // Only an owner may hand over ownership.
  const roleOptions = ASSIGNABLE_ROLES.filter((r) => r.value !== "owner" || myRole === "owner");

  if (!isAdmin) {
    return (
      <Card>
        <CardContent className="flex flex-col items-center gap-3 py-12 text-center">
          <ShieldAlert className="h-8 w-8 text-muted-foreground" />
          <div>
            <p className="font-medium">Admins only</p>
            <p className="text-sm text-muted-foreground">
              Ask an owner or admin of {organization?.name} to manage members.
            </p>
          </div>
        </CardContent>
      </Card>
    );
  }

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-bold">Team</h1>
        <p className="text-sm text-muted-foreground">
          People with access to {organization?.name}. Members of other businesses are never visible here.
        </p>
      </div>

      <Card>
        <CardContent className="p-0">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Name</TableHead>
                <TableHead>Email</TableHead>
                <TableHead>Role</TableHead>
                <TableHead>Outlets</TableHead>
                <TableHead className="w-32" />
              </TableRow>
            </TableHeader>
            <TableBody>
              {loading ? (
                <TableRow>
                  <TableCell colSpan={5} className="py-8 text-center text-muted-foreground">Loading…</TableCell>
                </TableRow>
              ) : members.length === 0 ? (
                <TableRow>
                  <TableCell colSpan={5} className="py-8 text-center text-muted-foreground">No members yet</TableCell>
                </TableRow>
              ) : (
                members.map((m) => (
                  <TableRow key={m.user_id}>
                    <TableCell className="font-medium">
                      {m.full_name || "—"}
                      {m.user_id === user?.id && (
                        <span className="ml-2 text-xs text-muted-foreground">(you)</span>
                      )}
                    </TableCell>
                    <TableCell>{m.email}</TableCell>
                    <TableCell>
                      <Badge variant={m.role === "owner" || m.role === "admin" ? "default" : "secondary"}>
                        {m.role.replace("_", " ")}
                      </Badge>
                    </TableCell>
                    <TableCell className="text-sm text-muted-foreground">
                      {m.role === "owner" || m.role === "admin"
                        ? "All"
                        : m.outlet_ids.length === 0
                          ? "All (none assigned)"
                          : outlets.filter((o) => m.outlet_ids.includes(o.id)).map((o) => o.name).join(", ")}
                    </TableCell>
                    <TableCell className="space-x-1">
                      <Button variant="outline" size="sm" onClick={() => handleManage(m)}>Manage</Button>
                      {m.user_id !== user?.id && (
                        <Button variant="ghost" size="icon" onClick={() => handleRemove(m)}>
                          <Trash2 className="h-4 w-4" />
                        </Button>
                      )}
                    </TableCell>
                  </TableRow>
                ))
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle className="text-lg">Invite someone</CardTitle>
          <CardDescription>
            The invite can only be redeemed by the email address you enter here.
          </CardDescription>
        </CardHeader>
        <CardContent>
          <form onSubmit={handleInvite} className="space-y-4">
            <div className="grid gap-4 md:grid-cols-2">
              <div className="space-y-2">
                <Label htmlFor="inviteEmail">Email</Label>
                <Input
                  id="inviteEmail"
                  type="email"
                  value={inviteEmail}
                  onChange={(e) => setInviteEmail(e.target.value)}
                  placeholder="manager@example.com"
                  required
                />
              </div>
              <div className="space-y-2">
                <Label>Role</Label>
                <Select value={inviteRole} onValueChange={(v) => setInviteRole(v as OrgRole)}>
                  <SelectTrigger><SelectValue /></SelectTrigger>
                  <SelectContent>
                    {ASSIGNABLE_ROLES.filter((r) => r.value !== "owner").map((r) => (
                      <SelectItem key={r.value} value={r.value}>{r.label}</SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
            </div>

            {inviteRole !== "admin" && outlets.length > 0 && (
              <div className="space-y-2">
                <Label>Outlets</Label>
                <div className="flex flex-wrap gap-3">
                  {outlets.map((o) => (
                    <label key={o.id} className="flex items-center gap-2 text-sm">
                      <Checkbox
                        checked={inviteOutlets.includes(o.id)}
                        onCheckedChange={() => toggle(inviteOutlets, setInviteOutlets, o.id)}
                      />
                      {o.name}
                    </label>
                  ))}
                </div>
                <p className="text-xs text-muted-foreground">
                  Leave empty to grant access to every outlet.
                </p>
              </div>
            )}

            <Button type="submit" disabled={inviting}>
              <UserPlus className="mr-2 h-4 w-4" />
              {inviting ? "Creating…" : "Create invite & copy link"}
            </Button>
          </form>
        </CardContent>
      </Card>

      {invites.length > 0 && (
        <Card>
          <CardHeader>
            <CardTitle className="text-lg">Pending invites</CardTitle>
          </CardHeader>
          <CardContent className="p-0">
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Email</TableHead>
                  <TableHead>Role</TableHead>
                  <TableHead>Expires</TableHead>
                  <TableHead className="w-32" />
                </TableRow>
              </TableHeader>
              <TableBody>
                {invites.map((i) => (
                  <TableRow key={i.id}>
                    <TableCell>{i.email}</TableCell>
                    <TableCell><Badge variant="secondary">{i.role.replace("_", " ")}</Badge></TableCell>
                    <TableCell className="text-sm text-muted-foreground">
                      {new Date(i.expires_at).toLocaleDateString()}
                    </TableCell>
                    <TableCell className="space-x-1">
                      <Button variant="ghost" size="icon" onClick={() => copyInviteLink(i.token)}>
                        <Copy className="h-4 w-4" />
                      </Button>
                      <Button variant="ghost" size="icon" onClick={() => handleRevoke(i)}>
                        <Trash2 className="h-4 w-4" />
                      </Button>
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          </CardContent>
        </Card>
      )}

      <Dialog open={dialogOpen} onOpenChange={setDialogOpen}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Manage {selected?.full_name || selected?.email}</DialogTitle>
          </DialogHeader>
          <div className="space-y-4">
            <div className="space-y-2">
              <Label>Role</Label>
              <Select value={newRole} onValueChange={(v) => setNewRole(v as OrgRole)}>
                <SelectTrigger><SelectValue /></SelectTrigger>
                <SelectContent>
                  {roleOptions.map((r) => (
                    <SelectItem key={r.value} value={r.value}>{r.label}</SelectItem>
                  ))}
                </SelectContent>
              </Select>
              <p className="text-xs text-muted-foreground">
                {ASSIGNABLE_ROLES.find((r) => r.value === newRole)?.hint}
              </p>
            </div>

            {newRole !== "owner" && newRole !== "admin" && (
              <div className="space-y-2">
                <Label>Assigned outlets</Label>
                <div className="max-h-48 space-y-2 overflow-auto">
                  {outlets.map((o) => (
                    <label key={o.id} className="flex items-center gap-2 text-sm">
                      <Checkbox
                        checked={selectedOutlets.includes(o.id)}
                        onCheckedChange={() => toggle(selectedOutlets, setSelectedOutlets, o.id)}
                      />
                      {o.name}
                    </label>
                  ))}
                </div>
                <p className="text-xs text-muted-foreground">
                  With none assigned, this member can see every outlet in the business.
                </p>
              </div>
            )}

            <Button onClick={handleSave} className="w-full">Save changes</Button>
          </div>
        </DialogContent>
      </Dialog>
    </div>
  );
};

export default UserManagement;
