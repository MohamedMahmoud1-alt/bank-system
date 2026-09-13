import { NextRequest, NextResponse } from "next/server";
import { authenticate } from "@/lib/auth";

// Azure SQL Serverless can take longer than Vercel's default timeout to wake
// from auto-pause; give this route the full 60s Hobby-plan allowance.
export const maxDuration = 60;

export async function POST(req: NextRequest) {
  try {
    const body = await req.json().catch(() => null);
    const username = typeof body?.username === "string" ? body.username.trim() : "";
    const password = typeof body?.password === "string" ? body.password : "";

    if (!username || !password) {
      return NextResponse.json(
        { error: "Username and password are required." },
        { status: 400 },
      );
    }

    const ipAddress =
      req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ?? null;

    const result = await authenticate(username, password, ipAddress);

    if (!result.ok) {
      return NextResponse.json({ error: result.error }, { status: 401 });
    }

    return NextResponse.json({ ok: true });
  } catch (err) {
    // Without this, an unexpected failure (most commonly: can't reach the
    // database) throws before any response body is written, and the client's
    // res.json() call fails with a confusing "Unexpected end of JSON input"
    // instead of a real error message.
    console.error("Login route failed:", err);
    return NextResponse.json(
      { error: "The server could not process the request. Check the server logs." },
      { status: 500 },
    );
  }
}

