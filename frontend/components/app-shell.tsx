"use client";

import Link from "next/link";
import { usePathname, useRouter } from "next/navigation";
import { useCallback, useEffect, useRef, useState, useSyncExternalStore, type ReactNode } from "react";
import { BoxIcon, ChevronLeftIcon, ChevronRightIcon, CloseIcon, DashboardIcon, FileIcon, FileSearchIcon, HelpIcon, MenuIcon, SparkIcon, TableIcon, TruckIcon, UsersIcon, SettingsIcon } from "./icons";
import { BrandLogo } from "./brand-logo";
import { BusinessProvider, useBusiness } from "./business-switch";
import { ChangePasswordForm } from "./users/change-password-form";
import { NotificationBell } from "./notification-bell";
import { DeereSyncPopup } from "./deere-sync-popup";
import { useSession } from "./session";
import { ToastProvider } from "./toast";
import { Skeleton } from "./ui/skeleton";
import { can, homePath, type Section } from "@/lib/permissions";
import type { User } from "@/lib/types";
import { useDismiss } from "./use-dismiss";
import { Alert } from "./ui/feedback";
import { UserMenu } from "./user-menu";

// Each page's section (Users → a user → Permissions); Users itself is for admins only; Help is for everyone (it shows
// each user the topics of their sections).
// RFQs is for the users given RFQ access only (Users → Permissions), admins included only when ticked: Deere RFQ data
// must not be visible to anyone else.
// Ask AI shows when the assistant is set up and the user can see some data it reads (user.assistant).
const NAV: { href: string; label: string; icon: typeof DashboardIcon; match: (p: string) => boolean; section?: Section; everyone?: boolean; rfq?: boolean; assistant?: boolean }[] = [
  { href: "/", label: "Dashboard", icon: DashboardIcon, match: (p: string) => p === "/", section: "dashboard" },
  { href: "/orders", label: "Orders", icon: TableIcon, match: (p: string) => p.startsWith("/orders") || p.startsWith("/uploads"), section: "orders" },
  { href: "/products", label: "Products", icon: BoxIcon, match: (p: string) => p.startsWith("/products"), section: "products" },
  { href: "/purchase-orders", label: "Purchase orders", icon: FileIcon, match: (p: string) => p.startsWith("/purchase-orders"), section: "orders" },
  { href: "/invoices", label: "Invoices", icon: FileIcon, match: (p: string) => p.startsWith("/invoices"), section: "orders" },
  { href: "/vendors", label: "Vendors", icon: TruckIcon, match: (p: string) => p.startsWith("/vendors"), section: "vendors" },
  { href: "/rfqs", label: "RFQs", icon: FileSearchIcon, match: (p: string) => p.startsWith("/rfqs"), rfq: true },
  { href: "/assistant", label: "Ask AI", icon: SparkIcon, match: (p: string) => p.startsWith("/assistant"), assistant: true },
  { href: "/users", label: "Users", icon: UsersIcon, match: (p: string) => p.startsWith("/users") },
  { href: "/settings", label: "Admin Settings", icon: SettingsIcon, match: (p: string) => p.startsWith("/settings"), section: "settings" },
  { href: "/help", label: "Help", icon: HelpIcon, match: (p: string) => p.startsWith("/help"), everyone: true },
];
const allowed = (user: User, item: (typeof NAV)[number]) =>
  item.everyone ? true : item.rfq ? user.rfq_access : item.assistant ? user.assistant : item.section ? can(user, item.section) : user.role === "admin";

// The desktop sidebar folds to an icon rail; the choice is remembered in this browser, expanded until folded.
// Read after hydration (the server renders it expanded), so the first paint always matches.
const SIDEBAR_KEY = "sash.sidebar";
let railed: boolean | null = null;
const railListeners = new Set<() => void>();

function getRailed() {
  if (railed === null) {
    try {
      railed = window.localStorage.getItem(SIDEBAR_KEY) === "collapsed";
    } catch {
      railed = false; // storage blocked: expanded
    }
  }
  return railed;
}

function setRailed(next: boolean) {
  railed = next;
  try {
    window.localStorage.setItem(SIDEBAR_KEY, next ? "collapsed" : "expanded");
  } catch {
    // storage blocked: the choice lasts for this page only
  }
  railListeners.forEach((listener) => listener());
}

function subscribeRailed(listener: () => void) {
  railListeners.add(listener);
  return () => { railListeners.delete(listener); };
}

// The business view (All / DTP / GMBH, top bar) wraps the whole app.
export function AppShell({ children }: { children: ReactNode }) {
  return <BusinessProvider><Shell>{children}</Shell></BusinessProvider>;
}

function Shell({ children }: { children: ReactNode }) {
  const { view: business } = useBusiness();
  const { user, loading, signOut } = useSession();
  const router = useRouter();
  const pathname = usePathname();
  // A settings page (/settings/<page>) and Help open as their own window: no app menu or top bar (they have their own).
  const fullWindow = /^\/settings\/[^/]+/.test(pathname) || pathname.startsWith("/help");
  const [drawerOpen, setDrawerOpen] = useState(false);
  const drawer = useRef<HTMLDivElement>(null);
  const closeDrawer = useCallback(() => setDrawerOpen(false), []);
  useDismiss(drawer, drawerOpen, closeDrawer);
  const collapsed = useSyncExternalStore(subscribeRailed, getRailed, () => false);
  // The desktop sidebar's width, for what is laid out next to it (the side panel's dim backdrop starts after it):
  // 4rem folded, 15rem open, none on full-window pages.
  useEffect(() => {
    document.documentElement.style.setProperty("--sidebar-width", fullWindow ? "0px" : collapsed ? "4rem" : "15rem");
  }, [collapsed, fullWindow]);

  useEffect(() => {
    if (!loading && !user) router.replace("/login");
  }, [loading, user, router]);

  const ready = !loading && !!user;
  // A page the user has no access to (permission "none") sends them to the first one they have.
  const page = NAV.find((item) => item.match(pathname));
  const blocked = ready && !!page && !allowed(user, page);
  const home = ready ? homePath(user) : null;
  useEffect(() => {
    if (blocked && home) router.replace(home);
  }, [blocked, home, router]);
  const manager = user?.role === "warehouse_manager";
  // No menu until the session is known, so a signed-out visitor never sees other pages' links.
  const items = !ready ? [] : NAV.filter((item) => allowed(user, item));
  const current = items.find((item) => item.match(pathname));

  // An account created or reset by an admin chooses its own password before anything else.
  if (ready && user.must_change_password) {
    return <RequiredPasswordChange name={user.name} onSignOut={() => { void signOut().then(() => router.replace("/login")); }} />;
  }

  // `rail`: the folded desktop sidebar, icons only (the label stays for screen readers and shows on hover).
  const nav = (rail = false) => (
    <nav className="space-y-1">
      {items.map(({ href, label, icon: Icon, match }) => {
        const active = match(pathname);
        return (
          <Link key={href} href={href} onClick={closeDrawer} aria-current={active ? "page" : undefined} title={rail ? label : undefined}
                className={`relative flex items-center gap-2.5 rounded-md py-2 text-base transition-all duration-150 ${rail ? "justify-center px-2" : "px-3"} ${
                  active
                    ? "bg-nav-raised font-semibold text-white"
                    : "font-normal text-nav-text hover:bg-white/5 hover:text-white"
                }`}>
            <span className={`flex h-6 w-6 items-center justify-center rounded-md transition-colors ${
              active ? "text-white" : "text-nav-text/70"
            }`}>
              <Icon size={15} />
            </span>
            <span className={rail ? "sr-only" : undefined}>{label}</span>
          </Link>
        );
      })}
    </nav>
  );

  if (fullWindow && ready && !blocked) {
    return <ToastProvider><main className="min-h-screen px-4 py-5 sm:px-6">{children}</main></ToastProvider>;
  }

  return (
    <ToastProvider>
      <div className="min-h-screen lg:flex">
        <aside className={`hidden shrink-0 overflow-hidden whitespace-nowrap border-r border-nav-line bg-nav transition-[width] duration-200 lg:sticky lg:top-0 lg:flex lg:h-screen lg:flex-col ${
          collapsed ? "w-16" : "w-60"
        }`}>
          {/* The fold button sits in the logo bar, where it is seen at once; folded, it takes the logo's place. */}
          <div className={`flex h-14 items-center gap-2 border-b border-nav-line bg-nav ${collapsed ? "justify-center px-2" : "justify-between pl-4 pr-3"}`}>
            {!collapsed && <Brand />}
            <button type="button" onClick={() => setRailed(!collapsed)} aria-label={collapsed ? "Expand sidebar" : "Collapse sidebar"}
                    title={collapsed ? "Expand sidebar" : "Collapse sidebar"}
                    className="flex h-9 w-9 shrink-0 items-center justify-center rounded-md text-neutral-200 ring-1 ring-white/20 transition-colors hover:bg-white/10 hover:text-white">
              {collapsed ? <ChevronRightIcon size={18} /> : <ChevronLeftIcon size={18} />}
            </button>
          </div>
          <div className="flex-1 px-3 py-4">{nav(collapsed)}</div>
        </aside>

        {drawerOpen && (
          <div className="fixed inset-0 z-40 animate-fade-in bg-ink/25 lg:hidden">
            <div ref={drawer} className="h-full w-72 animate-slide-in border-r border-nav-line bg-nav shadow-modal">
              <div className="flex h-14 items-center justify-between border-b border-nav-line bg-nav px-4">
                <Brand />
                <button onClick={closeDrawer} aria-label="Close menu" className="rounded p-1 text-neutral-400 hover:bg-white/10 hover:text-white"><CloseIcon size={18} /></button>
              </div>
              <div className="px-3 py-4">{nav()}</div>
            </div>
          </div>
        )}

        <div className="flex min-w-0 flex-1 flex-col">
          <header className="sticky top-0 z-30 flex h-14 items-center gap-3 border-b border-nav-line bg-nav px-4 text-white sm:px-6">
            <button onClick={() => setDrawerOpen(true)} aria-label="Open menu"
                    className="-ml-1 rounded-md p-1.5 text-neutral-300 hover:bg-white/10 hover:text-white lg:hidden">
              <MenuIcon />
            </button>
            <div className="lg:hidden"><Brand compact /></div>
            <p className="hidden text-base font-medium text-neutral-300 lg:block">{current?.label}</p>
            <div className="ml-auto flex items-center gap-1">
              {ready ? (
                <>
                  {!manager && <NotificationBell />}
                  {!manager && <div className="mx-1 h-6 w-px bg-white/15" />}
                  <UserMenu />
                </>
              ) : (
                <>
                  <div className="h-8 w-8 animate-shimmer rounded-md bg-white/10" />
                  <div className="mx-1 h-6 w-px bg-white/15" />
                  <div className="h-8 w-36 animate-shimmer rounded-md bg-white/10" />
                </>
              )}
            </div>
          </header>
          {/* For the people who look after the John Deere sync: its status, and the SMS OTP box when it waits for one. */}
          {ready && user.deere_sync_alerts && <DeereSyncPopup />}
          <main className="flex-1 px-4 py-5 sm:px-6">
            {/* Keyed by path (and business view) so each page fades in, and reloads its data for another business. */}
            <div key={`${pathname}:${business}`} className="animate-fade-in">
              {ready && !blocked ? children : ready && !home ? (
                <Alert title="No access yet">Your account has no pages yet. Ask an admin to give you access in Users.</Alert>
              ) : (
                <div role="status" aria-label="Loading">
                  <Skeleton className="h-7 w-48" />
                  <Skeleton className="mt-3 h-4 w-96 max-w-full" />
                  <Skeleton className="mt-8 h-40 w-full rounded-lg" />
                </div>
              )}
            </div>
          </main>
        </div>
      </div>
    </ToastProvider>
  );
}

function RequiredPasswordChange({ name, onSignOut }: { name: string; onSignOut: () => void }) {
  return (
    <div className="flex min-h-screen items-center justify-center bg-canvas px-4 py-10">
      <div className="w-full max-w-md">
        <BrandLogo tone="dark" size="md" />
        <div className="mt-6 rounded-xl border border-line bg-surface p-6 shadow-card sm:p-8">
          <h1 className="text-xl font-semibold tracking-tight text-ink">Choose your password</h1>
          <p className="mt-1.5 text-sm text-ink-muted">
            Welcome, {name}. You signed in with a temporary password from your administrator. Choose your own
            password to continue.
          </p>
          <div className="mt-6"><ChangePasswordForm submitLabel="Save and continue" /></div>
        </div>
        <button type="button" onClick={onSignOut} className="mt-4 text-sm text-ink-muted hover:text-ink">Sign out</button>
      </div>
    </div>
  );
}

function Brand({ compact = false }: { compact?: boolean }) {
  return (
    <Link href="/" aria-label="SASH home" className="flex items-center">
      <BrandLogo tone="light" size={compact ? "sm" : "md"} />
    </Link>
  );
}
