import { redirect } from "next/navigation";
import Link from "next/link";
import { getSession } from "@/lib/session";
import SignOutButton from "@/components/SignOutButton";

export default async function AdminLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  const session = await getSession();

  if (!session || session.loginType !== "E") {
    redirect("/login");
  }

  if (!session.isAdmin) {
    redirect("/employee");
  }

  return (
    <div className="min-h-screen">
      <header className="border-b border-line bg-ink text-paper">
        <div className="mx-auto flex max-w-5xl items-center justify-between px-6 py-4">
          <div>
            <p className="text-xs text-paper/60">Suez Canal Authority Bank</p>
            <h1 className="font-display text-xl">Admin</h1>
          </div>
          <nav className="flex gap-5 text-sm">
            <Link href="/admin/customers" className="hover:text-brass-light">
              Customers
            </Link>
            <Link href="/admin/employees" className="hover:text-brass-light">
              Employees
            </Link>
            <Link href="/admin/accounts" className="hover:text-brass-light">
              Accounts
            </Link>
            <Link href="/admin/logins" className="hover:text-brass-light">
              Logins
            </Link>
            <Link href="/admin/reports" className="hover:text-brass-light">
              Reports
            </Link>
          </nav>
          <SignOutButton />
        </div>
      </header>
      <main className="mx-auto max-w-5xl px-6 py-10">{children}</main>
    </div>
  );
}
