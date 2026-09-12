"use client";

import { useState, useEffect, Suspense } from "react";
import { useRouter, useSearchParams } from "next/navigation";

type Mode = "transfer" | "deposit" | "withdraw";

type Account = {
  AccountID: number;
  CurrentBalance: number;
  AccountTypeName: string;
};

function MoveMoneyForm() {
  const router = useRouter();
  const params = useSearchParams();

  const initialMode: Mode = params.get("deposit")
    ? "deposit"
    : params.get("withdraw")
      ? "withdraw"
      : "transfer";

  const [mode, setMode] = useState<Mode>(initialMode);
  const [accounts, setAccounts] = useState<Account[]>([]);
  const [fromAccountId, setFromAccountId] = useState(
    params.get("from") || params.get("deposit") || params.get("withdraw") || "",
  );
  const [toAccountId, setToAccountId] = useState("");
  const [amount, setAmount] = useState("");
  const [description, setDescription] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [success, setSuccess] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);

  useEffect(() => {
    fetch("/api/accounts")
      .then((r) => r.json())
      .then((data) => {
        if (data.accounts) setAccounts(data.accounts);
      });
  }, []);

  async function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    setSubmitting(true);
    setError(null);
    setSuccess(null);

    const endpoint = mode === "transfer" ? "/api/transfer" : `/api/${mode}`;
    const body =
      mode === "transfer"
        ? {
            fromAccountId: Number(fromAccountId),
            toAccountId: Number(toAccountId),
            amount: Number(amount),
            description,
          }
        : {
            accountId: Number(fromAccountId),
            amount: Number(amount),
            description,
          };

    try {
      const res = await fetch(endpoint, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(body),
      });
      const data = await res.json();

      if (!res.ok) {
        setError(data.error ?? "The transaction could not be completed.");
        return;
      }

      setSuccess("Done. Balances have been updated.");
      setAmount("");
      setDescription("");
      router.refresh();
    } finally {
      setSubmitting(false);
    }
  }

  return (
    <div className="mx-auto max-w-md px-6 py-12">
      <a href="/dashboard" className="text-sm text-canal">
        ← Back
      </a>
      <h1 className="mb-8 mt-2 font-display text-3xl text-ink">Move money</h1>

      <div className="mb-8 flex gap-1 border-b border-line">
        {(["transfer", "deposit", "withdraw"] as Mode[]).map((m) => (
          <button
            key={m}
            onClick={() => setMode(m)}
            className={`px-4 py-2 text-sm capitalize ${
              mode === m
                ? "border-b-2 border-brass text-ink"
                : "text-ink-muted hover:text-ink"
            }`}
          >
            {m}
          </button>
        ))}
      </div>

      <form onSubmit={handleSubmit}>
        <div className="mb-4">
          <label className="field-label" htmlFor="fromAccount">
            {mode === "transfer" ? "From account" : "Account"}
          </label>
          <select
            id="fromAccount"
            className="field-input"
            value={fromAccountId}
            onChange={(e) => setFromAccountId(e.target.value)}
            required
          >
            <option value="">Select an account</option>
            {accounts.map((a) => (
              <option key={a.AccountID} value={a.AccountID}>
                #{a.AccountID} — {a.AccountTypeName} — EGP{" "}
                {Number(a.CurrentBalance).toLocaleString("en-US", {
                  minimumFractionDigits: 2,
                })}
              </option>
            ))}
          </select>
        </div>

        {mode === "transfer" && (
          <div className="mb-4">
            <label className="field-label" htmlFor="toAccount">
              To account
            </label>
            <input
              id="toAccount"
              className="field-input"
              placeholder="Account number"
              value={toAccountId}
              onChange={(e) => setToAccountId(e.target.value)}
              required
            />
          </div>
        )}

        <div className="mb-4">
          <label className="field-label" htmlFor="amount">
            Amount (EGP)
          </label>
          <input
            id="amount"
            type="number"
            step="0.01"
            min="0.01"
            className="field-input tabular"
            value={amount}
            onChange={(e) => setAmount(e.target.value)}
            required
          />
          {mode === "transfer" && (
            <p className="mt-1.5 text-xs text-ink-muted">
              A transfer fee applies and is deducted from the source account.
            </p>
          )}
        </div>

        <div className="mb-6">
          <label className="field-label" htmlFor="description">
            Note (optional)
          </label>
          <input
            id="description"
            className="field-input"
            value={description}
            onChange={(e) => setDescription(e.target.value)}
          />
        </div>

        {error && (
          <p className="mb-4 rounded-sm bg-brick-dim px-3.5 py-2.5 text-sm text-brick">
            {error}
          </p>
        )}
        {success && (
          <p className="mb-4 rounded-sm bg-canal-dim px-3.5 py-2.5 text-sm text-canal">
            {success}
          </p>
        )}

        <button type="submit" className="btn-primary w-full" disabled={submitting}>
          {submitting ? "Processing…" : `Confirm ${mode}`}
        </button>
      </form>
    </div>
  );
}

export default function TransferPage() {
  return (
    <Suspense fallback={null}>
      <MoveMoneyForm />
    </Suspense>
  );
}
