import { NextRequest, NextResponse } from "next/server";
import { requireAdmin } from "@/lib/admin";
import { getPool, sql } from "@/lib/db";

// Azure SQL Serverless can take longer than Vercel's default timeout to wake
// from auto-pause; give this route the full 60s Hobby-plan allowance.
export const maxDuration = 60;

export async function GET(req: NextRequest) {
  try {
    const admin = await requireAdmin();
    if (!admin) {
      return NextResponse.json({ error: "Admin sign-in required." }, { status: 403 });
    }

    const search = req.nextUrl.searchParams.get("search")?.trim() ?? "";

    const pool = await getPool();
    const result = await pool.request().input("Search", sql.NVarChar(150), `%${search}%`).query(`
        SELECT TOP 200
          CustomerID, FirstName, LastName, Email, PhoneNumber, City, Country, IsActive, CreatedAt
        FROM Customer
        WHERE @Search = '%%'
           OR FirstName LIKE @Search
           OR LastName LIKE @Search
           OR Email LIKE @Search
           OR CAST(CustomerID AS NVARCHAR) LIKE @Search
        ORDER BY CustomerID DESC
      `);

    return NextResponse.json({ customers: result.recordset });
  } catch (err) {
    console.error("Admin customers list failed:", err);
    return NextResponse.json(
      { error: "The server could not process the request. Check the server logs." },
      { status: 500 },
    );
  }
}

export async function POST(req: NextRequest) {
  try {
    const admin = await requireAdmin();
    if (!admin) {
      return NextResponse.json({ error: "Admin sign-in required." }, { status: 403 });
    }

    const body = await req.json().catch(() => null);
    const required = [
      "firstName",
      "lastName",
      "dateOfBirth",
      "email",
      "phoneNumber",
      "addressLine1",
      "city",
      "country",
      "nationalId",
    ];
    for (const field of required) {
      if (!body?.[field]) {
        return NextResponse.json({ error: `Missing field: ${field}` }, { status: 400 });
      }
    }

    const pool = await getPool();
    const result = await pool
      .request()
      .input("FirstName", sql.NVarChar(50), body.firstName)
      .input("LastName", sql.NVarChar(50), body.lastName)
      .input("DateOfBirth", sql.Date, body.dateOfBirth)
      .input("Email", sql.NVarChar(100), body.email)
      .input("PhoneNumber", sql.NVarChar(20), body.phoneNumber)
      .input("AddressLine1", sql.NVarChar(100), body.addressLine1)
      .input("AddressLine2", sql.NVarChar(100), body.addressLine2 ?? null)
      .input("City", sql.NVarChar(50), body.city)
      .input("Country", sql.NVarChar(50), body.country)
      .input("PostalCode", sql.NVarChar(20), body.postalCode ?? null)
      .input("NationalID", sql.VarChar(20), body.nationalId)
      .execute("usp_AdminCreateCustomer");

    return NextResponse.json({ customerId: result.recordset[0]?.CustomerID });
  } catch (err) {
    console.error("Admin create customer failed:", err);
    const message = err instanceof Error ? err.message : "Could not create customer.";
    return NextResponse.json({ error: message }, { status: 422 });
  }
}
