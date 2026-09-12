import { NextResponse } from "next/server";
import { requireAdmin } from "@/lib/admin";
import { getPool } from "@/lib/db";

export async function GET() {
  try {
    const admin = await requireAdmin();
    if (!admin) {
      return NextResponse.json({ error: "Admin sign-in required." }, { status: 403 });
    }

    const pool = await getPool();
    const result = await pool.request().query(`
      SELECT AccountTypeID, AccountTypeName FROM AccountType ORDER BY AccountTypeName
    `);

    return NextResponse.json({ accountTypes: result.recordset });
  } catch (err) {
    console.error("Admin account types lookup failed:", err);
    return NextResponse.json(
      { error: "The server could not process the request. Check the server logs." },
      { status: 500 },
    );
  }
}
