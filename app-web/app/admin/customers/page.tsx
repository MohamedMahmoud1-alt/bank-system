"use client";

import { useState, useEffect, FormEvent } from "react";
import Link from "next/link";

type Customer = {
  CustomerID: number;
  FirstName: string;
  LastName: string;
  Email: string;
  PhoneNumber: string;
  City: string;
  Country: string;
  IsActive: boolean;
};

const emptyForm = {
  firstName: "",
  lastName: "",
  dateOfBirth: "",
  email: "",
  phoneNumber: "",
  addressLine1: "",
  addressLine2: "",
  city: "",
  country: "",
  postalCode: "",
  nationalId: "",
};

export default function AdminCustomersPage() {
  const [customers, setCustomers] = useState<Customer[]>([]);
  const [search, setSearch] = useState("");
  const [showForm, setShowForm] = useState(false);
  const [form, setForm] = useState(emptyForm);
  const [error, setError] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);

  async function loadCustomers(q: string) {
    const res = await fetch(`/api/admin/customers?search=${encodeURIComponent(q)}`);
    const data = await res.json();
    if (res.ok) setCustomers(data.customers);
  }

  useEffect(() => {
    loadCustomers(search);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  async function handleSearch(e: FormEvent) {
    e.preventDefault();
    loadCustomers(search);
  }

  async function handleCreate(e: FormEvent) {
    e.preventDefault();
    setSubmitting(true);
    setError(null);
    try {
      const res = await fetch("/api/admin/customers", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(form),
      });
      const data = await res.json();
      if (!res.ok) {
        setError(data.error ?? "Could not create customer.");
        return;
      }
      setForm(emptyForm);
      setShowForm(false);
      loadCustomers(search);
    } finally {
      setSubmitting(false);
    }
  }

  return (
    <div>
      <div className="mb-8 flex items-center justify-between">
        <h2 className="font-display text-2xl text-ink">Customers</h2>
        <button className="btn-primary" onClick={() => setShowForm((s) => !s)}>
          {showForm ? "Cancel" : "New customer"}
        </button>
      </div>

      {showForm && (
        <form onSubmit={handleCreate} className="mb-10 border border-line p-6">
          <div className="mb-4 grid grid-cols-2 gap-4">
            <div>
              <label className="field-label">First name</label>
              <input
                className="field-input"
                value={form.firstName}
                onChange={(e) => setForm({ ...form, firstName: e.target.value })}
                required
              />
            </div>
            <div>
              <label className="field-label">Last name</label>
              <input
                className="field-input"
                value={form.lastName}
                onChange={(e) => setForm({ ...form, lastName: e.target.value })}
                required
              />
            </div>
            <div>
              <label className="field-label">Date of birth</label>
              <input
                type="date"
                className="field-input"
                value={form.dateOfBirth}
                onChange={(e) => setForm({ ...form, dateOfBirth: e.target.value })}
                required
              />
            </div>
            <div>
              <label className="field-label">National ID</label>
              <input
                className="field-input"
                value={form.nationalId}
                onChange={(e) => setForm({ ...form, nationalId: e.target.value })}
                required
              />
            </div>
            <div>
              <label className="field-label">Email</label>
              <input
                type="email"
                className="field-input"
                value={form.email}
                onChange={(e) => setForm({ ...form, email: e.target.value })}
                required
              />
            </div>
            <div>
              <label className="field-label">Phone number</label>
              <input
                className="field-input"
                value={form.phoneNumber}
                onChange={(e) => setForm({ ...form, phoneNumber: e.target.value })}
                required
              />
            </div>
            <div>
              <label className="field-label">Address line 1</label>
              <input
                className="field-input"
                value={form.addressLine1}
                onChange={(e) => setForm({ ...form, addressLine1: e.target.value })}
                required
              />
            </div>
            <div>
              <label className="field-label">Address line 2 (optional)</label>
              <input
                className="field-input"
                value={form.addressLine2}
                onChange={(e) => setForm({ ...form, addressLine2: e.target.value })}
              />
            </div>
            <div>
              <label className="field-label">City</label>
              <input
                className="field-input"
                value={form.city}
                onChange={(e) => setForm({ ...form, city: e.target.value })}
                required
              />
            </div>
            <div>
              <label className="field-label">Country</label>
              <input
                className="field-input"
                value={form.country}
                onChange={(e) => setForm({ ...form, country: e.target.value })}
                required
              />
            </div>
            <div>
              <label className="field-label">Postal code (optional)</label>
              <input
                className="field-input"
                value={form.postalCode}
                onChange={(e) => setForm({ ...form, postalCode: e.target.value })}
              />
            </div>
          </div>

          {error && (
            <p className="mb-4 rounded-sm bg-brick-dim px-3.5 py-2.5 text-sm text-brick">
              {error}
            </p>
          )}

          <button type="submit" className="btn-primary" disabled={submitting}>
            {submitting ? "Creating…" : "Create customer"}
          </button>
        </form>
      )}

      <form onSubmit={handleSearch} className="mb-6 flex gap-2">
        <input
          className="field-input"
          placeholder="Search by name, email, or ID"
          value={search}
          onChange={(e) => setSearch(e.target.value)}
        />
        <button type="submit" className="btn-secondary shrink-0">
          Search
        </button>
      </form>

      <div>
        {customers.map((c) => (
          <Link
            key={c.CustomerID}
            href={`/admin/customers/${c.CustomerID}`}
            className="ledger-row hover:bg-paper-surface"
          >
            <span>
              <span className="block text-ink">
                {c.FirstName} {c.LastName}
                {!c.IsActive && (
                  <span className="ml-2 text-xs text-brick">Inactive</span>
                )}
              </span>
              <span className="block text-xs text-ink-muted">
                #{c.CustomerID} · {c.Email}
              </span>
            </span>
            <span className="text-sm text-ink-muted">{c.PhoneNumber}</span>
            <span className="text-sm text-ink-muted">
              {c.City}, {c.Country}
            </span>
          </Link>
        ))}
        {customers.length === 0 && (
          <p className="text-sm text-ink-muted">No customers found.</p>
        )}
      </div>
    </div>
  );
}
