import { Navigate } from "react-router-dom";
import { useOrg } from "@/contexts/OrgContext";

/**
 * Sits between authentication and the app shell: a signed-in user who does not
 * belong to a business has nothing to look at, so send them to onboarding
 * rather than to an empty dashboard.
 */
const OrgGate = ({ children }: { children: React.ReactNode }) => {
  const { orgId, loading } = useOrg();

  if (loading) {
    return (
      <div className="flex min-h-screen items-center justify-center">
        <div className="animate-spin h-8 w-8 border-4 border-primary border-t-transparent rounded-full" />
      </div>
    );
  }

  if (!orgId) return <Navigate to="/onboarding" replace />;

  return <>{children}</>;
};

export default OrgGate;
