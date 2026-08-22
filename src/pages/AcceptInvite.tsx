import { useEffect, useRef, useState } from "react";
import { Navigate, useNavigate, useParams } from "react-router-dom";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/contexts/AuthContext";
import { useOrg } from "@/contexts/OrgContext";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Coffee } from "lucide-react";
import { Link } from "react-router-dom";

/**
 * Landing page for an invite link. Redeems the token, then drops the user into
 * the business they were invited to.
 */
const AcceptInvite = () => {
  const { token } = useParams<{ token: string }>();
  const navigate = useNavigate();
  const { user, loading: authLoading } = useAuth();
  const { refresh, selectOrganization } = useOrg();
  const [error, setError] = useState<string | null>(null);
  const attempted = useRef(false);

  useEffect(() => {
    if (authLoading || !user || !token || attempted.current) return;
    attempted.current = true;

    (async () => {
      const { data, error } = await supabase.rpc("accept_invite", { _token: token });
      if (error) {
        setError(error.message);
        return;
      }
      await refresh();
      const joined = Array.isArray(data) ? data[0] : data;
      if (joined?.id) selectOrganization(joined.id);
      navigate("/", { replace: true });
    })();
  }, [authLoading, user, token, refresh, selectOrganization, navigate]);

  if (authLoading) return null;

  // Send the user to sign in first, remembering where they were headed.
  if (!user) return <Navigate to={`/login?invite=${token}`} replace />;

  return (
    <div className="flex min-h-screen items-center justify-center bg-muted/30 p-4">
      <Card className="w-full max-w-md">
        <CardHeader className="space-y-2 text-center">
          <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-xl bg-primary text-primary-foreground">
            <Coffee className="h-6 w-6" />
          </div>
          <CardTitle>{error ? "Invite could not be used" : "Joining business…"}</CardTitle>
          <CardDescription>{error ?? "One moment."}</CardDescription>
        </CardHeader>
        {error && (
          <CardContent>
            <Button asChild className="w-full">
              <Link to="/onboarding">Go to setup</Link>
            </Button>
          </CardContent>
        )}
      </Card>
    </div>
  );
};

export default AcceptInvite;
