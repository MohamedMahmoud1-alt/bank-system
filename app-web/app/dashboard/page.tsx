import { redirect } from "next/navigation";
import Link from "next/link";
import { getSession } from "@/lib/session";
import { getPool, sql } from "@/lib/db";
import SignOutButton from "@/components/SignOutButton";

// Azure SQL Serverless can take longer than Vercel's default timeout to wake
// from auto-pause; give this page the full 60s Hobby-plan allowance.
export const maxDuration = 60;

type AccountRow = {
  AccountID: number;
  CurrentBalance: number;
  AccountTypeName: string;
  StatusName: string;
  RelationshipType: string;
};

async function getAccounts(customerId: number): Promise<AccountRow[]> {
  const pool = await getPool();
  const result = await pool
    .request()
    .input("CustomerID", sql.Int, customerId).query<AccountRow>(`
      SELECT a.AccountID, a.CurrentBalance, at.AccountTypeName, ast.StatusName, ca.RelationshipType
      FROM Account a
      INNER JOIN CustomerAccount ca ON a.AccountID = ca.AccountID
      INNER JOIN AccountType at ON a.AccountTypeID = at.AccountTypeID
      INNER JOIN AccountStatus ast ON a.AccountStatusID = ast.AccountStatusID
      WHERE ca.CustomerID = @CustomerID AND ca.IsActive = 1
      ORDER BY a.AccountID
    `);
  return result.recordset;
}

export default async function DashboardPage() {
  const session = await getSession();
  if (!session || session.loginType !== "C" || !session.customerId) {
    redirect("/login");
  }

  const accounts = await getAccounts(session.customerId!);
  const total = accounts.reduce((sum, a) => sum + Number(a.CurrentBalance), 0);

  return (
    <div className="mx-auto max-w-3xl px-6 py-12">
      <header className="mb-10 flex items-start justify-between">
        <div>
          <p className="text-sm text-ink-muted">Suez Canal Authority Bank</p>
          <h1 className="font-display text-3xl text-ink">Your accounts</h1>
        </div>
        <SignOutButton />
      </header>

      <div className="mb-10 border-y border-line py-6">
        <p className="text-sm text-ink-muted">Total across all accounts</p>
        <p className="tabular font-display text-4xl text-ink">
          EGP {total.toLocaleString("en-US", { minimumFractionDigits: 2 })}
        </p>
      </div>

      <div className="mb-8">
        {accounts.length === 0 && (
          <p className="text-sm text-ink-muted">No accounts on record yet.</p>
        )}
        {accounts.map((a) => (
          <Link
            key={a.AccountID}
            href={`/accounts/${a.AccountID}`}
            className="ledger-row group hover:bg-paper-surface"
          >
            <span>
              <span className="block text-ink">{a.AccountTypeName}</span>
              <span className="block text-xs text-ink-muted">
                #{a.AccountID} · {a.RelationshipType} · {a.StatusName}
              </span>
            </span>
            <span className="tabular text-ink group-hover:text-canal">
              EGP{" "}
              {Number(a.CurrentBalance).toLocaleString("en-US", {
                minimumFractionDigits: 2,
              })}
            </span>
            <span className="text-canal">View →</span>
          </Link>
        ))}
      </div>

      <Link href="/transfer" className="btn-primary">
        Move money
      </Link>
    </div>
  );
}
