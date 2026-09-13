import { NextRequest, NextResponse } from "next/server";
import { requireAdmin } from "@/lib/admin";
import { getPool, sql } from "@/lib/db";

// Azure SQL Serverless can take longer than Vercel's default timeout to wake
// from auto-pause; give this route the full 60s Hobby-plan allowance.
export const maxDuration = 60;

export async function GET(
  _req: NextRequest,
  { params }: { params: { id: string } },
) {
  try {
    const admin = await requireAdmin();
    if (!admin) {
      return NextResponse.json({ error: "Admin sign-in required." }, { status: 403 });
    }

    const customerId = Number(params.id);
    if (!Number.isInteger(customerId)) {
      return NextResponse.json({ error: "Invalid customer id." }, { status: 400 });
    }

    const pool = await getPool();

    const customerResult = await pool.request().input("CustomerID", sql.Int, customerId).query(`
        SELECT CustomerID, FirstName, LastName, DateOfBirth, Email, PhoneNumber,
               AddressLine1, AddressLine2, City, Country, PostalCode, IsActive, CreatedAt, UpdatedAt
        FROM Customer
        WHERE CustomerID = @CustomerID
      `);

    const customer = customerResult.recordset[0];
    if (!customer) {
      return NextResponse.json({ error: "Customer not found." }, { status: 404 });
    }

    const accountsResult = await pool.request().input("CustomerID", sql.Int, customerId).query(`
        SELECT a.AccountID, a.CurrentBalance, at.AccountTypeName, ast.StatusName, ca.RelationshipType
        FROM Account a
        INNER JOIN CustomerAccount ca ON a.AccountID = ca.AccountID
        INNER JOIN AccountType at ON a.AccountTypeID = at.AccountTypeID
        INNER JOIN AccountStatus ast ON a.AccountStatusID = ast.AccountStatusID
        WHERE ca.CustomerID = @CustomerID AND ca.IsActive = 1
        ORDER BY a.AccountID
      `);

    return NextResponse.json({ customer, accounts: accountsResult.recordset });
  } catch (err) {
    console.error("Admin customer detail failed:", err);
    return NextResponse.json(
      { error: "The server could not process the request. Check the server logs." },
      { status: 500 },
    );
  }
}

export async function PATCH(
  req: NextRequest,
  { params }: { params: { id: string } },
) {
  try {
    const admin = await requireAdmin();
    if (!admin) {
      return NextResponse.json({ error: "Admin sign-in required." }, { status: 403 });
    }

    const customerId = Number(params.id);
    if (!Number.isInteger(customerId)) {
      return NextResponse.json({ error: "Invalid customer id." }, { status: 400 });
    }

    const body = await req.json().catch(() => null);
    if (!body || typeof body !== "object") {
      return NextResponse.json({ error: "Invalid request body." }, { status: 400 });
    }

    // Only these columns are editable here — NationalID intentionally excluded
    // (it requires re-encryption; not yet exposed in the admin UI).
    const editable: Record<string, { type: sql.ISqlTypeFactory | sql.ISqlTypeFactoryWithNoParams; value: unknown }> = {};
    const map: Record<string, sql.ISqlTypeFactory | sql.ISqlTypeFactoryWithNoParams> = {
      firstName: sql.NVarChar(50),
      lastName: sql.NVarChar(50),
      dateOfBirth: sql.Date,
      email: sql.NVarChar(100),
      phoneNumber: sql.NVarChar(20),
      addressLine1: sql.NVarChar(100),
      addressLine2: sql.NVarChar(100),
      city: sql.NVarChar(50),
      country: sql.NVarChar(50),
      postalCode: sql.NVarChar(20),
      isActive: sql.Bit,
    };
    const columnNames: Record<string, string> = {
      firstName: "FirstName",
      lastName: "LastName",
      dateOfBirth: "DateOfBirth",
      email: "Email",
      phoneNumber: "PhoneNumber",
      addressLine1: "AddressLine1",
      addressLine2: "AddressLine2",
      city: "City",
      country: "Country",
      postalCode: "PostalCode",
      isActive: "IsActive",
    };

    for (const key of Object.keys(map)) {
      if (key in body) {
        editable[key] = { type: map[key], value: body[key] };
      }
    }

    if (Object.keys(editable).length === 0) {
      return NextResponse.json({ error: "No editable fields provided." }, { status: 400 });
    }

    const pool = await getPool();
    const request = pool.request().input("CustomerID", sql.Int, customerId);
    const setClauses: string[] = [];
    for (const [key, { type, value }] of Object.entries(editable)) {
      request.input(key, type as sql.ISqlType, value);
      setClauses.push(`${columnNames[key]} = @${key}`);
    }
    setClauses.push("UpdatedAt = SYSUTCDATETIME()");

    await request.query(`
      UPDATE Customer
      SET ${setClauses.join(", ")}
      WHERE CustomerID = @CustomerID
    `);

    return NextResponse.json({ ok: true });
  } catch (err) {
    console.error("Admin update customer failed:", err);
    const message = err instanceof Error ? err.message : "Could not update customer.";
    return NextResponse.json({ error: message }, { status: 422 });
  }
}
