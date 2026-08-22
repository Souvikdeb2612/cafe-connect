import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { BrowserRouter, Route, Routes, Navigate } from "react-router-dom";
import { Toaster as Sonner } from "@/components/ui/sonner";
import { Toaster } from "@/components/ui/toaster";
import { TooltipProvider } from "@/components/ui/tooltip";
import { AuthProvider } from "@/contexts/AuthContext";
import { OrgProvider } from "@/contexts/OrgContext";
import ProtectedRoute from "@/components/ProtectedRoute";
import OrgGate from "@/components/OrgGate";
import AdminRoute from "@/components/AdminRoute";
import AppLayout from "@/components/AppLayout";
import Login from "@/pages/Login";
import Onboarding from "@/pages/Onboarding";
import AcceptInvite from "@/pages/AcceptInvite";
import Dashboard from "@/pages/Dashboard";
import Sales from "@/pages/Sales";
import Expenses from "@/pages/Expenses";
import Outlets from "@/pages/Outlets";
import UserManagement from "@/pages/UserManagement";
import MenuItems from "@/pages/MenuItems";
import SalesIntelligence from "@/pages/SalesIntelligence";
import ExpensesIntelligence from "@/pages/ExpensesIntelligence";
import NotFound from "@/pages/NotFound";

const queryClient = new QueryClient();

const App = () => (
  <QueryClientProvider client={queryClient}>
    <AuthProvider>
      {/* OrgProvider sits above the router so the gates below, AdminRoute and
          the invite flow can all read the membership list. */}
      <OrgProvider>
        <TooltipProvider>
          <Toaster />
          <Sonner />
          <BrowserRouter>
            <Routes>
              <Route path="/login" element={<Login />} />
              <Route path="/invite/:token" element={<AcceptInvite />} />

              {/* Signed in, but not yet a member of any business. */}
              <Route
                path="/onboarding"
                element={
                  <ProtectedRoute>
                    <Onboarding />
                  </ProtectedRoute>
                }
              />

              {/* The app proper: needs a session AND a selected business. */}
              <Route
                element={
                  <ProtectedRoute>
                    <OrgGate>
                      <AppLayout />
                    </OrgGate>
                  </ProtectedRoute>
                }
              >
                <Route path="/" element={<Dashboard />} />
                <Route path="/sales" element={<Sales />} />
                <Route path="/expenses" element={<Expenses />} />
                <Route path="/groceries" element={<Navigate to="/expenses" replace />} />
                <Route path="/sales-intelligence" element={<SalesIntelligence />} />
                <Route path="/expenses-intelligence" element={<ExpensesIntelligence />} />
                <Route path="/outlets" element={<AdminRoute><Outlets /></AdminRoute>} />
                <Route path="/users" element={<AdminRoute><UserManagement /></AdminRoute>} />
                <Route path="/menu-items" element={<AdminRoute><MenuItems /></AdminRoute>} />
              </Route>

              <Route path="*" element={<NotFound />} />
            </Routes>
          </BrowserRouter>
        </TooltipProvider>
      </OrgProvider>
    </AuthProvider>
  </QueryClientProvider>
);

export default App;
