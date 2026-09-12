"use client";

import { useState, useEffect, FormEvent } from "react";
import { useParams } from "next/navigation";
import Link from "next/link";

type Customer = {
  CustomerID: number;
  FirstName: string;
  LastName: string;
  DateOfBirth: string;
  Email: string;
  PhoneNumber: string;
  AddressLine1: string;
  AddressLine2: string | null;
  City: string;
  Country: string;
  PostalCode: string | null;
  IsActive: boolean;
};

type Account = {
  AccountID: number;
  CurrentBalance: number;
  AccountTypeName: string;
  StatusName: string;
  RelationshipType: string;
};

type AccountType = { AccountTypeID: number; AccountTypeName: string };

export default function AdminCustomerDetailPage() {
  const params = useParams<{ id: string }>();
  const [customer, setCustomer] = useState<Customer | null>(null);
  const [accounts, setAccounts] = useState<Account[]>([]);
  const [accountTypes, setAccountTypes] = useState<AccountType[]>([]);
  const [nationalId, setNationalId] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [success, setSuccess] = useState<string | null>(null);
  const [savingInfo, setSavingInfo] = useState(false);
  const [openingAccount, setOpeningAccount] = useState(false);
  const [newAccountTypeId, setNewAccountTypeId] = useState("");

  async function load() {
    const res = await fetch(`/api/admin/customers/${params.id}`);
    const data = await res.json();
    if (res.ok) {
      setCustomer(data.customer);
      setAccounts(data.accounts);
    }
  }

  useEffect(() => {
    load();
    fetch("/api/admin/account-types")
      .then((r) => r.json())
      .then((d) => d.accountTypes && setAccountTypes(d.accountTypes));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [params.id]);

  async function handleSave(e: FormEvent) {
    e.preventDefault();
    if (!customer) return;
    setSavingInfo(true);
    setError(null);
    setSuccess(null);
    try {
      const res = await fetch(`/api/admin/customers/${params.id}`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          firstName: customer.FirstName,
          lastName: customer.LastName,
          dateOfBirth: customer.DateOfBirth?.slice(0, 10),
          email: customer.Email,
          phoneNumber: customer.PhoneNumber,
          addressLine1: customer.AddressLine1,
          addressLine2: customer.AddressLine2,
          city: customer.City,
          country: customer.Country,
          postalCode: customer.PostalCode,
        }),
      });
      const data = await res.json();
      if (!res.ok) {
        setError(data.error ?? "Could not save changes.");
        return;
      }
      setSuccess("Saved.");
      load();
    } finally {
      setSavingInfo(false);
    }
  }

  async function toggleActive() {
    if (!customer) return;
    setError(null);
    const res = await fetch(`/api/admin/customers/${params.id}`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ isActive: !customer.IsActive }),
    });
    const data = await res.json();
    if (!res.ok) {
      setError(data.error ?? "Could not update status.");
      return;
    }
    load();
  }

  async function revealNationalId() {
    setError(null);
    const res = await fetch(`/api/admin/customers/${params.id}/national-id`);
    const data = await res.json();
    if (!res.ok) {
      setError(data.error ?? "Could not retrieve National ID.");
      return;
    }
    setNationalId(data.nationalId);
  }

  async function handleOpenAccount(e: FormEvent) {
    e.preventDefault();
    setOpeningAccount(true);
    setError(null);
    try {
      const res = await fetch(`/api/admin/customers/${params.id}/accounts`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ accountTypeId: Number(newAccountTypeId) }),
      });
      const data = await res.json();
      if (!res.ok) {
        setError(data.error ?? "Could not open account.");
        return;
      }
      setNewAccountTypeId("");
      load();
    } finally {
      setOpeningAccount(false);
    }
  }

  if (!customer) {
    return <p className="text-sm text-ink-muted">Loading…</p>;
  }

  return (
    <div>
      <Link href="/admin/customers" className="text-sm text-canal">
        ← Back to customers
      </Link>

      <div className="mb-8 mt-2 flex items-start justify-between">
        <div>
          <h2 className="font-display text-2xl text-ink">
            {customer.FirstName} {customer.LastName}
          </h2>
          <p className="text-sm text-ink-muted">
            #{customer.CustomerID} · {customer.IsActive ? "Active" : "Inactive"}
          </p>
        </div>
        <button className="btn-secondary" onClick={toggleActive}>
          {customer.IsActive ? "Deactivate" : "Activate"}
        </button>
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

      <div className="mb-10 border border-line p-6">
        <div className="mb-4 flex items-center justify-between">
          <h3 className="text-sm text-ink-muted">National ID</h3>
          {nationalId ? (
            <span className="tabular text-ink">{nationalId}</span>
          ) : (
            <button className="btn-secondary text-xs" onClick={revealNationalId}>
              Reveal (logged)
            </button>
          )}
        </div>

        <form onSubmit={handleSave} className="grid grid-cols-2 gap-4">
          <div>
            <label className="field-label">First name</label>
            <input
              className="field-input"
              value={customer.FirstName}
              onChange={(e) => setCustomer({ ...customer, FirstName: e.target.value })}
            />
          </div>
          <div>
            <label className="field-label">Last name</label>
            <input
              className="field-input"
              value={customer.LastName}
              onChange={(e) => setCustomer({ ...customer, LastName: e.target.value })}
            />
          </div>
          <div>
            <label className="field-label">Email</label>
            <input
              className="field-input"
              value={customer.Email}
              onChange={(e) => setCustomer({ ...customer, Email: e.target.value })}
            />
          </div>
          <div>
            <label className="field-label">Phone number</label>
            <input
              className="field-input"
              value={customer.PhoneNumber}
              onChange={(e) => setCustomer({ ...customer, PhoneNumber: e.target.value })}
            />
          </div>
          <div>
            <label className="field-label">Address line 1</label>
            <input
              className="field-input"
              value={customer.AddressLine1}
              onChange={(e) => setCustomer({ ...customer, AddressLine1: e.target.value })}
            />
          </div>
          <div>
            <label className="field-label">Address line 2</label>
            <input
              className="field-input"
              value={customer.AddressLine2 ?? ""}
              onChange={(e) => setCustomer({ ...customer, AddressLine2: e.target.value })}
            />
          </div>
          <div>
            <label className="field-label">City</label>
            <input
              className="field-input"
              value={customer.City}
              onChange={(e) => setCustomer({ ...customer, City: e.target.value })}
            />
          </div>
          <div>
            <label className="field-label">Country</label>
            <input
              className="field-input"
              value={customer.Country}
              onChange={(e) => setCustomer({ ...customer, Country: e.target.value })}
            />
          </div>
          <div className="col-span-2">
            <button type="submit" className="btn-primary" disabled={savingInfo}>
              {savingInfo ? "Saving…" : "Save changes"}
            </button>
          </div>
        </form>
      </div>

      <h3 className="mb-3 text-sm text-ink-muted">Accounts</h3>
      <div className="mb-8">
        {accounts.map((a) => (
          <div key={a.AccountID} className="ledger-row">
            <span>
              <span className="block text-ink">{a.AccountTypeName}</span>
              <span className="block text-xs text-ink-muted">
                #{a.AccountID} · {a.RelationshipType} · {a.StatusName}
              </span>
            </span>
            <span className="tabular text-ink">
              EGP {Number(a.CurrentBalance).toLocaleString("en-US", { minimumFractionDigits: 2 })}
            </span>
            <Link href={`/admin/accounts/${a.AccountID}`} className="text-canal">
              Manage →
            </Link>
          </div>
        ))}
        {accounts.length === 0 && (
          <p className="text-sm text-ink-muted">No accounts yet.</p>
        )}
      </div>

      <form onSubmit={handleOpenAccount} className="flex items-end gap-3">
        <div>
          <label className="field-label">Open a new account</label>
          <select
            className="field-input"
            value={newAccountTypeId}
            onChange={(e) => setNewAccountTypeId(e.target.value)}
            required
          >
            <option value="">Select account type</option>
            {accountTypes.map((t) => (
              <option key={t.AccountTypeID} value={t.AccountTypeID}>
                {t.AccountTypeName}
              </option>
            ))}
          </select>
        </div>
        <button type="submit" className="btn-primary" disabled={openingAccount}>
          {openingAccount ? "Opening…" : "Open account"}
        </button>
      </form>
    </div>
  );
}
