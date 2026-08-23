import { useOrg } from "@/contexts/OrgContext";
import { Navigate } from "react-router-dom";

// Admin rights are per business, so they come from the org context rather than
// from the session: the same person may administer one org and be staff in
// another.
const AdminRoute = ({ children }: { children: React.ReactNode }) => {
  const { isAdmin, loading } = useOrg();

  if (loading) return null;
  if (!isAdmin) return <Navigate to="/" replace />;

  return <>{children}</>;
};

export default AdminRoute;
