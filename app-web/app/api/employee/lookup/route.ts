import { NextRequest, NextResponse } from "next/server";
import { getSession } from "@/lib/session";
import { getPool, sql } from "@/lib/db";

// Azure SQL Serverless can take longer than Vercel's default timeout to wake
// from auto-pause; give this route the full 60s Hobby-plan allowance.
export const maxDuration = 60;

export async function GET(req: NextRequest) {
  try {
    const session = await getSession();
    if (!session || session.loginType !== "E") {
      return NextResponse.json({ error: "Employee sign-in required." }, { status: 403 });
    }

    const accountId = Number(req.nextUrl.searchParams.get("accountId"));
    if (!Number.isInteger(accountId)) {
      return NextResponse.json({ error: "Invalid account id." }, { status: 400 });
    }

    const pool = await getPool();
    const result = await pool.request().input("AccountID", sql.Int, accountId).query(`
        SELECT AccountID, AccountTypeName, AccountStatus, CurrentBalance,
               PrimaryCustomerName, CustomerPhone, OpenedDate
        FROM vw_AccountDetails
        WHERE AccountID = @AccountID
      `);

    const account = result.recordset[0];
    if (!account) {
      return NextResponse.json({ error: "Account not found." }, { status: 404 });
    }

    return NextResponse.json({ account });
  } catch (err) {
    console.error("Employee lookup route failed:", err);
    return NextResponse.json(
      { error: "The server could not process the request. Check the server logs." },
      { status: 500 },
    );
  }
}
