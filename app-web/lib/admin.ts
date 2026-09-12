import { getSession, SessionPayload } from "./session";

/**
 * Returns the session if it belongs to an admin employee, otherwise null.
 * Every admin API route and page should call this first and bail out on null.
 */
export async function requireAdmin(): Promise<SessionPayload | null> {
  const session = await getSession();
  if (!session || session.loginType !== "E" || !session.isAdmin) {
    return null;
  }
  return session;
}
