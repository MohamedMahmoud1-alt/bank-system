import { redirect, notFound } from "next/navigation";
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
  AccountStatus: string;
  OpenedDate: string;
  PrimaryCustomerName: string;
};

type TransactionRow = {
  TransactionID: number;
  TransactionTypeName: string;
  TransactionDate: string;
  Amount: number;
  NewBalance: number;
  Description: string | null;
  IsSuccessful: boolean;
};

async function getAccount(accountId: number): Promise<AccountRow | null> {
  const pool = await getPool();
  const result = await pool
    .request()
    .input("AccountID", sql.Int, accountId).query<AccountRow>(`
      SELECT AccountID, CurrentBalance, AccountTypeName, AccountStatus, OpenedDate, PrimaryCustomerName
      FROM vw_AccountDetails
      WHERE AccountID = @AccountID
    `);
  return result.recordset[0] ?? null;
}

async function getTransactions(accountId: number): Promise<TransactionRow[]> {
  const pool = await getPool();
  const result = await pool
    .request()
    .input("AccountID", sql.Int, accountId).query<TransactionRow>(`
      SELECT TOP 50 TransactionID, TransactionTypeName, TransactionDate, Amount, NewBalance, Description, IsSuccessful
      FROM vw_TransactionHistory
      WHERE AccountID = @AccountID
      ORDER BY TransactionDate DESC, TransactionID DESC
    `);
  return result.recordset;
}

export default async function AccountDetailPage({
  params,
}: {
  params: { id: string };
}) {
  const session = await getSession();
  if (!session) redirect("/login");

  const accountId = Number(params.id);
  if (!Number.isInteger(accountId)) notFound();

  const pool = await getPool();

  if (session.loginType === "C") {
    const owns = await pool
      .request()
      .input("AccountID", sql.Int, accountId)
      .input("CustomerID", sql.Int, session.customerId).query(`
        SELECT 1 FROM CustomerAccount
        WHERE AccountID = @AccountID AND CustomerID = @CustomerID AND IsActive = 1
      `);
    if (owns.recordset.length === 0) notFound();
  }

  const account = await getAccount(accountId);
  if (!account) notFound();

  const transactions = await getTransactions(accountId);

  return (
    <div className="mx-auto max-w-3xl px-6 py-12">
      <header className="mb-8 flex items-start justify-between">
        <div>
          <Link href={session.loginType === "E" ? "/employee" : "/dashboard"} className="text-sm text-canal">
            ← Back
          </Link>
          <h1 className="mt-2 font-display text-3xl text-ink">
            {account.AccountTypeName} · #{account.AccountID}
          </h1>
          <p className="text-sm text-ink-muted">
            {account.PrimaryCustomerName} · {account.AccountStatus} · opened{" "}
            {new Date(account.OpenedDate).toLocaleDateString("en-GB")}
          </p>
        </div>
        <SignOutButton />
      </header>

      <div className="mb-10 border-y border-line py-6">
        <p className="text-sm text-ink-muted">Current balance</p>
        <p className="tabular font-display text-4xl text-ink">
          EGP{" "}
          {Number(account.CurrentBalance).toLocaleString("en-US", {
            minimumFractionDigits: 2,
          })}
        </p>
      </div>

      <div className="mb-8 flex gap-3">
        <Link href={`/transfer?from=${account.AccountID}`} className="btn-primary">
          Transfer
        </Link>
        <Link href={`/transfer?deposit=${account.AccountID}`} className="btn-secondary">
          Deposit
        </Link>
        <Link href={`/transfer?withdraw=${account.AccountID}`} className="btn-secondary">
          Withdraw
        </Link>
      </div>

      <h2 className="mb-3 text-sm text-ink-muted">Recent activity</h2>
      <div>
        {transactions.length === 0 && (
          <p className="text-sm text-ink-muted">No transactions yet.</p>
        )}
        {transactions.map((t) => {
          const isCredit = Number(t.Amount) >= 0;
          return (
            <div key={t.TransactionID} className="ledger-row">
              <span>
                <span className="block text-ink">
                  {t.Description || t.TransactionTypeName}
                </span>
                <span className="block text-xs text-ink-muted">
                  {new Date(t.TransactionDate).toLocaleString("en-GB")}
                  {!t.IsSuccessful && " · failed"}
                </span>
              </span>
              <span className={`tabular ${isCredit ? "text-canal" : "text-brick"}`}>
                {isCredit ? "+" : ""}
                {Number(t.Amount).toLocaleString("en-US", { minimumFractionDigits: 2 })}
              </span>
              <span className="tabular text-ink-muted">
                {Number(t.NewBalance).toLocaleString("en-US", { minimumFractionDigits: 2 })}
              </span>
            </div>
          );
        })}
      </div>
    </div>
  );
}
