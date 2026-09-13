import { NextRequest, NextResponse } from "next/server";
import { getSession } from "@/lib/session";
import { getPool, sql } from "@/lib/db";

// Azure SQL Serverless can take longer than Vercel's default timeout to wake
// from auto-pause; give this route the full 60s Hobby-plan allowance.
export const maxDuration = 60;

export async function GET(
  _req: NextRequest,
  { params }: { params: { id: string } },
) {
  try {
    const session = await getSession();
    if (!session) {
      return NextResponse.json({ error: "Not signed in." }, { status: 401 });
    }

    const accountId = Number(params.id);
    if (!Number.isInteger(accountId)) {
      return NextResponse.json({ error: "Invalid account id." }, { status: 400 });
    }

    const pool = await getPool();

    // A customer may only view an account they own. Employees may look up any
    // account (their authority is enforced by the stored procedures for actions;
    // reading transaction history is lower risk and needed for customer support).
    if (session.loginType === "C") {
      const ownsAccount = await pool
        .request()
        .input("AccountID", sql.Int, accountId)
        .input("CustomerID", sql.Int, session.customerId).query(`
          SELECT 1 FROM CustomerAccount
          WHERE AccountID = @AccountID AND CustomerID = @CustomerID AND IsActive = 1
        `);

      if (ownsAccount.recordset.length === 0) {
        return NextResponse.json({ error: "Account not found." }, { status: 404 });
      }
    }

    const result = await pool.request().input("AccountID", sql.Int, accountId).query(`
        SELECT TOP 100
          TransactionID, TransactionTypeName, TransactionDate, Amount,
          PreviousBalance, NewBalance, Description, IsSuccessful
        FROM vw_TransactionHistory
        WHERE AccountID = @AccountID
        ORDER BY TransactionDate DESC, TransactionID DESC
      `);

    return NextResponse.json({ transactions: result.recordset });
  } catch (err) {
    console.error("Account transactions route failed:", err);
    return NextResponse.json(
      { error: "The server could not process the request. Check the server logs." },
      { status: 500 },
    );
  }
}
