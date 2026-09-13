import sql from "mssql";

const config: sql.config = {
  server: process.env.DB_SERVER ?? "",
  database: process.env.DB_NAME ?? "SuezCanalAuthorityBank",
  user: process.env.DB_USER ?? "",
  password: process.env.DB_PASSWORD ?? "",
  port: process.env.DB_PORT ? Number(process.env.DB_PORT) : 1433,
  // Azure SQL Serverless can take 30-60s to resume from auto-pause. The
  // mssql/tedious default (15s) isn't enough and produces a misleading
  // ETIMEOUT that looks like a network/firewall problem.
  connectionTimeout: 40000,
  requestTimeout: 30000,
  options: {
    encrypt: true, // required for Azure SQL
    trustServerCertificate: process.env.DB_TRUST_SERVER_CERT === "true",
  },
  pool: {
    max: 10,
    min: 0,
    idleTimeoutMillis: 30000,
  },
};

// A module-level promise so concurrent requests share one pool instead of each
// racing to open its own connection (Next.js can invoke this route handler
// concurrently for multiple requests in the same server process).
let poolPromise: Promise<sql.ConnectionPool> | null = null;

export function getPool(): Promise<sql.ConnectionPool> {
  if (!poolPromise) {
    poolPromise = new sql.ConnectionPool(config).connect().catch((err) => {
      // Reset so the next call retries instead of permanently caching a failed connection.
      poolPromise = null;
      throw err;
    });
  }
  return poolPromise;
}

export { sql };
