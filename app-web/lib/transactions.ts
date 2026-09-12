import { getPool, sql } from "./db";

export type ProcResult =
  | { ok: true; data: Record<string, unknown> }
  | { ok: false; error: string };

// The procedures raise application errors via THROW with a human-readable
// message (see usp_TransferFunds etc. in sql/schema.sql) — that message is
// exactly what SQL Server puts on err.message, so it's safe to surface as-is.
function toProcResult(err: unknown): ProcResult {
  const message =
    err instanceof Error ? err.message : "The transaction could not be completed.";
  return { ok: false, error: message };
}

export async function depositFunds(params: {
  accountId: number;
  amount: number;
  description?: string;
  initiatingCustomerId?: number | null;
  authorizingEmployeeId?: number | null;
  userLoginId?: number | null;
}): Promise<ProcResult> {
  try {
    const pool = await getPool();
    const result = await pool
      .request()
      .input("AccountID", sql.Int, params.accountId)
      .input("Amount", sql.Decimal(18, 2), params.amount)
      .input("Description", sql.NVarChar(255), params.description ?? null)
      .input("InitiatingCustomerID", sql.Int, params.initiatingCustomerId ?? null)
      .input("AuthorizingEmployeeID", sql.Int, params.authorizingEmployeeId ?? null)
      .input("UserLoginID", sql.Int, params.userLoginId ?? null)
      .execute("usp_DepositFunds");
    return { ok: true, data: result.recordset[0] };
  } catch (err) {
    return toProcResult(err);
  }
}

export async function withdrawFunds(params: {
  accountId: number;
  amount: number;
  description?: string;
  initiatingCustomerId?: number | null;
  authorizingEmployeeId?: number | null;
  userLoginId?: number | null;
}): Promise<ProcResult> {
  try {
    const pool = await getPool();
    const result = await pool
      .request()
      .input("AccountID", sql.Int, params.accountId)
      .input("Amount", sql.Decimal(18, 2), params.amount)
      .input("Description", sql.NVarChar(255), params.description ?? null)
      .input("InitiatingCustomerID", sql.Int, params.initiatingCustomerId ?? null)
      .input("AuthorizingEmployeeID", sql.Int, params.authorizingEmployeeId ?? null)
      .input("UserLoginID", sql.Int, params.userLoginId ?? null)
      .execute("usp_WithdrawFunds");
    return { ok: true, data: result.recordset[0] };
  } catch (err) {
    return toProcResult(err);
  }
}

export async function transferFunds(params: {
  fromAccountId: number;
  toAccountId: number;
  amount: number;
  description?: string;
  initiatingCustomerId?: number | null;
  authorizingEmployeeId?: number | null;
  userLoginId?: number | null;
}): Promise<ProcResult> {
  try {
    const pool = await getPool();
    const result = await pool
      .request()
      .input("FromAccountID", sql.Int, params.fromAccountId)
      .input("ToAccountID", sql.Int, params.toAccountId)
      .input("Amount", sql.Decimal(18, 2), params.amount)
      .input("Description", sql.NVarChar(255), params.description ?? null)
      .input("InitiatingCustomerID", sql.Int, params.initiatingCustomerId ?? null)
      .input("AuthorizingEmployeeID", sql.Int, params.authorizingEmployeeId ?? null)
      .input("UserLoginID", sql.Int, params.userLoginId ?? null)
      .execute("usp_TransferFunds");
    return { ok: true, data: result.recordset[0] };
  } catch (err) {
    return toProcResult(err);
  }
}
