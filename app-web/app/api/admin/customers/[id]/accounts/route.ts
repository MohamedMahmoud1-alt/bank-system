import { NextRequest, NextResponse } from "next/server";
import { requireAdmin } from "@/lib/admin";
import { getPool, sql } from "@/lib/db";

// Azure SQL Serverless can take longer than Vercel's default timeout to wake
// from auto-pause; give this route the full 60s Hobby-plan allowance.
export const maxDuration = 60;

export async function POST(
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
    const accountTypeId = Number(body?.accountTypeId);
    const interestSavingsRateId = body?.interestSavingsRateId
      ? Number(body.interestSavingsRateId)
      : null;

    if (!Number.isInteger(accountTypeId)) {
      return NextResponse.json({ error: "Invalid account type." }, { status: 400 });
    }

    const pool = await getPool();
    const result = await pool
      .request()
      .input("CustomerID", sql.Int, customerId)
      .input("AccountTypeID", sql.Int, accountTypeId)
      .input("InterestSavingsRateID", sql.Int, interestSavingsRateId)
      .input("AuthorizingEmployeeID", sql.Int, admin.employeeId)
      .execute("usp_AdminOpenAccount");

    return NextResponse.json({ accountId: result.recordset[0]?.AccountID });
  } catch (err) {
    console.error("Admin open account failed:", err);
    const message = err instanceof Error ? err.message : "Could not open account.";
    return NextResponse.json({ error: message }, { status: 422 });
  }
}
