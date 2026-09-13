import { NextResponse } from "next/server";
import { getSession } from "@/lib/session";
import { getPool, sql } from "@/lib/db";

// Azure SQL Serverless can take longer than Vercel's default timeout to wake
// from auto-pause; give this route the full 60s Hobby-plan allowance.
export const maxDuration = 60;

export async function GET() {
  try {
    const session = await getSession();

    if (!session) {
      return NextResponse.json({ error: "Not signed in." }, { status: 401 });
    }

    if (session.loginType !== "C" || !session.customerId) {
      return NextResponse.json(
        { error: "Only customers have a personal account list." },
        { status: 403 },
      );
    }

    const pool = await getPool();
    const result = await pool
      .request()
      .input("CustomerID", sql.Int, session.customerId).query(`
        SELECT
          a.AccountID,
          a.CurrentBalance,
          at.AccountTypeName,
          ast.StatusName,
          ca.RelationshipType
        FROM Account a
        INNER JOIN CustomerAccount ca ON a.AccountID = ca.AccountID
        INNER JOIN AccountType at ON a.AccountTypeID = at.AccountTypeID
        INNER JOIN AccountStatus ast ON a.AccountStatusID = ast.AccountStatusID
        WHERE ca.CustomerID = @CustomerID AND ca.IsActive = 1
        ORDER BY a.AccountID
      `);

    return NextResponse.json({ accounts: result.recordset });
  } catch (err) {
    console.error("Accounts route failed:", err);
    return NextResponse.json(
      { error: "The server could not process the request. Check the server logs." },
      { status: 500 },
    );
  }
}
