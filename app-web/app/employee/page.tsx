"use client";

import { useState } from "react";
import Link from "next/link";
import SignOutButton from "@/components/SignOutButton";

type Account = {
  AccountID: number;
  AccountTypeName: string;
  AccountStatus: string;
  CurrentBalance: number;
  PrimaryCustomerName: string;
  CustomerPhone: string;
};

export default function EmployeeConsolePage() {
  const [query, setQuery] = useState("");
  const [account, setAccount] = useState<Account | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);

  async function handleSearch(e: React.FormEvent) {
    e.preventDefault();
    setLoading(true);
    setError(null);
    setAccount(null);

    try {
      const res = await fetch(`/api/employee/lookup?accountId=${encodeURIComponent(query)}`);
      const data = await res.json();

      if (!res.ok) {
        setError(data.error ?? "Account not found.");
        return;
      }

      setAccount(data.account);
    } finally {
      setLoading(false);
    }
  }

  return (
    <div className="mx-auto max-w-2xl px-6 py-12">
      <header className="mb-10 flex items-start justify-between">
        <div>
          <p className="text-sm text-ink-muted">Suez Canal Authority Bank</p>
          <h1 className="font-display text-3xl text-ink">Teller console</h1>
        </div>
        <SignOutButton />
      </header>

      <form onSubmit={handleSearch} className="mb-8 flex gap-2">
        <input
          className="field-input"
          placeholder="Account number"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          required
        />
        <button type="submit" className="btn-primary shrink-0" disabled={loading}>
          {loading ? "Looking up…" : "Look up"}
        </button>
      </form>

      {error && (
        <p className="mb-6 rounded-sm bg-brick-dim px-3.5 py-2.5 text-sm text-brick">
          {error}
        </p>
      )}

      {account && (
        <div className="border border-line p-6">
          <p className="text-xs text-ink-muted">
            #{account.AccountID} · {account.AccountTypeName} · {account.AccountStatus}
          </p>
          <p className="mb-1 font-display text-2xl text-ink">
            {account.PrimaryCustomerName}
          </p>
          <p className="mb-4 text-sm text-ink-muted">{account.CustomerPhone}</p>

          <p className="tabular mb-6 font-display text-3xl text-ink">
            EGP{" "}
            {Number(account.CurrentBalance).toLocaleString("en-US", {
              minimumFractionDigits: 2,
            })}
          </p>

          <div className="flex gap-3">
            <Link href={`/accounts/${account.AccountID}`} className="btn-secondary">
              View statement
            </Link>
            <Link href={`/transfer?deposit=${account.AccountID}`} className="btn-secondary">
              Deposit
            </Link>
            <Link href={`/transfer?withdraw=${account.AccountID}`} className="btn-secondary">
              Withdraw
            </Link>
            <Link href={`/transfer?from=${account.AccountID}`} className="btn-secondary">
              Transfer
            </Link>
          </div>
        </div>
      )}
    </div>
  );
}
