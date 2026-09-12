import bcrypt from "bcryptjs";
import { getPool, sql } from "./db";
import { createSession } from "./session";

const MAX_FAILED_ATTEMPTS = 5;
const LOCKOUT_MINUTES = 15;

export type AuthResult =
  | { ok: true }
  | { ok: false; error: string };

type UserLoginRow = {
  UserLoginID: number;
  PasswordHash: string;
  LoginType: "C" | "E";
  CustomerID: number | null;
  EmployeeID: number | null;
  IsActive: boolean;
  FailedLoginAttempts: number;
  LockoutEndDate: Date | null;
};

async function logFailure(
  username: string,
  reason: string,
  userLoginId: number | null,
  ipAddress: string | null,
) {
  const pool = await getPool();
  await pool
    .request()
    .input("Username", sql.NVarChar(50), username)
    .input("IPAddress", sql.NVarChar(45), ipAddress)
    .input("FailureReason", sql.NVarChar(100), reason)
    .input("UserLoginID", sql.Int, userLoginId).query(`
      INSERT INTO LoginErrorLog (UsernameAttempted, IPAddress, FailureReason, UserLoginID)
      VALUES (@Username, @IPAddress, @FailureReason, @UserLoginID)
    `);
}

// Generic message for every failure path — never reveal whether the username
// exists, whether the account is locked, etc. to whoever is guessing.
const GENERIC_ERROR = "Invalid username or password.";

export async function authenticate(
  username: string,
  password: string,
  ipAddress: string | null,
): Promise<AuthResult> {
  const pool = await getPool();

  const result = await pool.request().input("Username", sql.NVarChar(50), username)
    .query<UserLoginRow>(`
      SELECT UserLoginID, PasswordHash, LoginType, CustomerID, EmployeeID,
             IsActive, FailedLoginAttempts, LockoutEndDate
      FROM UserLogin
      WHERE Username = @Username
    `);

  const user = result.recordset[0];

  if (!user) {
    await logFailure(username, "Unknown username", null, ipAddress);
    return { ok: false, error: GENERIC_ERROR };
  }

  if (!user.IsActive) {
    await logFailure(username, "Account inactive", user.UserLoginID, ipAddress);
    return { ok: false, error: GENERIC_ERROR };
  }

  if (user.LockoutEndDate && new Date(user.LockoutEndDate) > new Date()) {
    await logFailure(username, "Account locked", user.UserLoginID, ipAddress);
    return { ok: false, error: GENERIC_ERROR };
  }

  const passwordMatches = await bcrypt.compare(password, user.PasswordHash);

  if (!passwordMatches) {
    const attempts = user.FailedLoginAttempts + 1;
    const lockout = attempts >= MAX_FAILED_ATTEMPTS;

    await pool
      .request()
      .input("UserLoginID", sql.Int, user.UserLoginID)
      .input("Attempts", sql.SmallInt, lockout ? 0 : attempts)
      .input(
        "LockoutEndDate",
        sql.DateTime2,
        lockout ? new Date(Date.now() + LOCKOUT_MINUTES * 60 * 1000) : null,
      ).query(`
        UPDATE UserLogin
        SET FailedLoginAttempts = @Attempts,
            LockoutEndDate = @LockoutEndDate,
            UpdatedAt = SYSUTCDATETIME()
        WHERE UserLoginID = @UserLoginID
      `);

    await logFailure(
      username,
      lockout ? "Account locked (too many attempts)" : "Invalid password",
      user.UserLoginID,
      ipAddress,
    );
    return { ok: false, error: GENERIC_ERROR };
  }

  // Success: reset the failure counter and record the login.
  await pool.request().input("UserLoginID", sql.Int, user.UserLoginID).query(`
      UPDATE UserLogin
      SET FailedLoginAttempts = 0,
          LockoutEndDate = NULL,
          LastLoginDate = SYSUTCDATETIME(),
          UpdatedAt = SYSUTCDATETIME()
      WHERE UserLoginID = @UserLoginID
    `);

  let isAdmin = false;
  if (user.LoginType === "E" && user.EmployeeID) {
    const adminCheck = await pool.request().input("EmployeeID", sql.Int, user.EmployeeID).query(`
        SELECT 1 FROM Employee
        WHERE EmployeeID = @EmployeeID
          AND IsActive = 1
          AND (Position LIKE '%Manager%' OR Position LIKE '%Admin%')
      `);
    isAdmin = adminCheck.recordset.length > 0;
  }

  await createSession({
    loginType: user.LoginType,
    customerId: user.CustomerID,
    employeeId: user.EmployeeID,
    userLoginId: user.UserLoginID,
    username,
    isAdmin,
  });

  return { ok: true };
}
