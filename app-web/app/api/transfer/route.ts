import { NextRequest, NextResponse } from "next/server";
import { getSession } from "@/lib/session";
import { transferFunds } from "@/lib/transactions";

// Azure SQL Serverless can take longer than Vercel's default timeout to wake
// from auto-pause; give this route the full 60s Hobby-plan allowance.
export const maxDuration = 60;

export async function POST(req: NextRequest) {
  try {
    const session = await getSession();
    if (!session) {
      return NextResponse.json({ error: "Not signed in." }, { status: 401 });
    }

    const body = await req.json().catch(() => null);
    const fromAccountId = Number(body?.fromAccountId);
    const toAccountId = Number(body?.toAccountId);
    const amount = Number(body?.amount);
    const description: string | undefined = body?.description;

    if (!Number.isInteger(fromAccountId) || !Number.isInteger(toAccountId) || !(amount > 0)) {
      return NextResponse.json({ error: "Invalid transfer request." }, { status: 400 });
    }

    // Customers can only transfer as themselves. Employees act as the
    // authorizing party; the procedure itself validates the employee is real,
    // active, and holds an authorized role — the API doesn't need to re-check it.
    const result = await transferFunds({
      fromAccountId,
      toAccountId,
      amount,
      description,
      initiatingCustomerId: session.loginType === "C" ? session.customerId : Number(body?.onBehalfOfCustomerId) || null,
      authorizingEmployeeId: session.loginType === "E" ? session.employeeId : null,
      userLoginId: session.userLoginId,
    });

    if (!result.ok) {
      return NextResponse.json({ error: result.error }, { status: 422 });
    }

    return NextResponse.json(result.data);
  } catch (err) {
    console.error("Transfer route failed:", err);
    return NextResponse.json(
      { error: "The server could not process the request. Check the server logs." },
      { status: 500 },
    );
  }
}
