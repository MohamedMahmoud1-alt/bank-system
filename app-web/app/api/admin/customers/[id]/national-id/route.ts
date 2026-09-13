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
    const result = await pool
      .request()
      .input("CustomerID", sql.Int, customerId)
      .execute("usp_GetCustomerNationalID");

    const row = result.recordset[0];
    if (!row) {
      return NextResponse.json({ error: "Customer not found." }, { status: 404 });
    }

    return NextResponse.json({ nationalId: row.NationalID });
  } catch (err) {
    console.error("Admin national ID reveal failed:", err);
    return NextResponse.json(
      { error: "The server could not process the request. Check the server logs." },
      { status: 500 },
    );
  }
}
