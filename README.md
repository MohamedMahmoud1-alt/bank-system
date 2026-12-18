# Suez Canal Authority Bank

![Suez Canal Authority Bank sign-in](bank-system.png)

A bank account/transaction system: a SQL Server (T-SQL) database plus a
Next.js web app for customers and tellers.

\`\`\`
sql/ Database schema, stored procedures, views, roles (SQL Server / Azure SQL)
app-web/ Next.js app (frontend + API routes) that connects to it
\`\`\`

## Deploying the database

Requires SQL Server 2017+ or Azure SQL Database (uses \`STRING_AGG\`,
\`SYSUTCDATETIME()\`, \`THROW\`).

The script uses **SQLCMD scripting variables** for every secret — nothing
sensitive is hardcoded, so it's safe to commit. Supply real values at deploy
time:

\`\`\`bash
sqlcmd -S -i sql/schema.sql \
 -v MasterKeyPassword=" " \
 -v NationalIDPepper=" " \
 -v CertBackupPassword=" " \
 -v CertBackupPath="/secure/backup/location/CustomerDataCert" \
 -v WebAppServicePassword="<strong random password — this becomes app-web's DB_PASSWORD>"
\`\`\`

In SSMS, enable **Query → SQLCMD Mode** before running the script, and set the
same variables via **Query → SQLCMD → Edit Variables**, or it will fail.

**Store these in a proper secrets manager** (Azure Key Vault, GitHub Actions
secrets, Vercel env vars, etc.) — never in a committed \`.env\` file.

After running the script:
- **Move the certificate backup files** (\`CertBackupPath.cer\` / \`_private.pvk\`)
 off the database server to secure, separate storage. If the certificate is
 ever lost without that backup, every encrypted \`NationalID\` becomes
 permanently unrecoverable.
- **Regenerate demo passwords if you keep the seed data**: \`sql/schema.sql\`
 ships with real bcrypt hashes for 8 demo logins (see
 \`app-web/scripts/generate-password-hashes.mjs\` for the plaintext demo
 passwords). Fine for trying the app out; replace before anything real touches
 this database.
- On box SQL Server (not Azure SQL Database), run
 \`ALTER DATABASE SuezCanalAuthorityBank SET CONTAINMENT = PARTIAL;\` once,
 separately — the app's database user is a contained user (see
 \`sql/schema.sql\` Step 14.6 for why).

## Deploying app-web

\`\`\`bash
cd app-web
npm install
cp .env.example .env.local # fill in DB_SERVER, DB_USER=WebAppServiceUser, DB_PASSWORD, SESSION_SECRET
npm run dev
\`\`\`

\`DB_USER\`/\`DB_PASSWORD\` are the **\`WebAppServiceUser\`** contained database user
created in \`sql/schema.sql\` Step 14.6 — deliberately not \`dbo\` or \`sysadmin\`.
It can only read account/transaction data and call the three money-movement
procedures; it cannot decrypt \`NationalID\` or update balances directly.

**On Vercel:** import this repo, set the **root directory to \`app-web\`**
(Vercel builds the Next.js app from there, not the repo root), and add the
same variables from \`.env.example\` as Project Environment Variables. Vercel
itself only runs \`app-web\` — it still doesn't host the database, so
**\`DB_SERVER\` must point at a database Vercel can reach over the network**
(Azure SQL Database works out of the box; a database on your own machine or a
private network won't be reachable from Vercel's servers).

Demo logins (customer): \`ahmed.hassan\` / \`ahmed123\`, \`sara.ali\` / \`sara123\`,
\`mohamed.mahmoud\` / \`mohamed123\`, \`layla.mahmoud\` / \`layla123\`,
\`youssef.kamal\` / \`youssef123\`. Employee (teller console at \`/employee\`):
\`khaled.elsayed\` / \`khaled123\`, \`mona.fathy\` / \`mona123\`,
\`hany.ragab\` / \`hany123\`.

## What's in \`sql/schema.sql\`

- Full schema: customers, employees, accounts, transactions, login/security
 tables, audit/failure logs.
- \`usp_TransferFunds\` / \`usp_DepositFunds\` / \`usp_WithdrawFunds\`: the only
 supported way to move money — enforce locking (deadlock-safe, fixed lock
 order), ownership checks, employee-authorization checks, overdraft rules,
 and transfer fees.
- \`NationalID\` is stored encrypted (\`ENCRYPTBYKEY\`) plus a peppered hash for
 uniqueness/lookup; decryption is only possible through
 \`usp_GetCustomerNationalID\` (runs \`WITH EXECUTE AS OWNER\` so the grantee
 doesn't need direct certificate access), audit-logged to
 \`NationalIDAccessLog\`.
- Role-based permissions: \`BankTeller\`, \`BankManager\`, \`Auditor\`, \`SystemAdmin\`
 (human/admin roles) and \`WebAppService\` (the narrow role \`app-web\` actually
 connects as). Balance changes are restricted to the stored procedures — no
 role can \`UPDATE Account.CurrentBalance\` directly.

## What's in \`app-web\`

- \`/login\` — sign in (customer or employee, same form).
- \`/dashboard\` — customer's accounts and total balance.
- \`/accounts/[id]\` — statement view (recent transactions) + move-money links.
- \`/transfer\` — transfer / deposit / withdraw, one form, tabbed.
- \`/employee\` — teller console: look up any account by number, then act on it.
- Auth: bcrypt password check, lockout after 5 failed attempts, JWT session in
 an httpOnly cookie, every failed login logged to \`LoginErrorLog\`.

## Known limitations (being upfront about these)

- **Employee authorization is a stop-gap, not real RBAC.** The check that an
 "authorizing employee" is allowed to process transactions matches free-text
 \`Employee.Position\` against \`%Teller%\`/\`%Manager%\`. A real fix adds a proper
 \`EmployeeRole\`/\`Permission\` table.
- **The \`NationalIDHash\` pepper mitigates but doesn't eliminate** the
 rainbow-table risk from National ID's low entropy — a breach that also
 exposes the \`fn_HashNationalID\` function definition defeats it.
- **\`usp_GetCustomerNationalID\` is audit-logged, not rate-limited.** T-SQL
 alone can't throttle repeated calls. Real prevention belongs at an
 application/API gateway layer — not built here.
- **\`app-web\` has no CSRF protection beyond \`SameSite=Lax\` cookies**, no rate
 limiting on \`/api/auth/login\` beyond the DB-level lockout, and no password
 reset flow. Fine for a demo/project; not production-hardened.
- **Neither the schema nor the app has been run against a real SQL Server
 instance during development** — both were checked manually (batch
 separation, seed-data ordering, column names, request/response shapes) but
 not executed end-to-end. Test on a real instance before relying on this.
