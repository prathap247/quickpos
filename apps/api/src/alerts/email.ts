/** One email. `to` is one or more addresses. */
export interface Email {
  to: string[];
  subject: string;
  html: string;
  text: string;
}

export interface Mailer {
  /** Name shown on the owner page, e.g. "Resend". */
  readonly name: string;
  send(email: Email): Promise<void>;
}

/**
 * Sends through Resend's HTTP API (https://resend.com/docs/api-reference/emails/send-email).
 * HTTP rather than SMTP because many hosts, Railway included, block SMTP ports.
 */
export function resendMailer(apiKey: string, from: string, fetchImpl: typeof fetch = fetch): Mailer {
  return {
    name: 'Resend',
    async send(e) {
      const r = await fetchImpl('https://api.resend.com/emails', {
        method: 'POST',
        headers: { authorization: `Bearer ${apiKey}`, 'content-type': 'application/json' },
        body: JSON.stringify({ from, to: e.to, subject: e.subject, html: e.html, text: e.text }),
        signal: AbortSignal.timeout(15_000),
      });
      if (!r.ok) {
        const body = (await r.text().catch(() => '')).slice(0, 300);
        throw new Error(`Resend said ${r.status}${body ? `: ${body}` : ''}`);
      }
    },
  };
}

/** Keeps emails in memory: for tests, and for a server with no email set up. */
export class MemoryMailer implements Mailer {
  readonly name: string;
  readonly sent: Email[] = [];
  constructor(name = 'not set up') {
    this.name = name;
  }
  async send(e: Email) {
    this.sent.push(e);
  }
}

/**
 * The mailer from the environment: RESEND_API_KEY and ALERT_FROM_EMAIL.
 * Undefined when they are not set, so alerts stay off.
 */
export function mailerFromEnv(env = process.env): Mailer | undefined {
  const key = env.RESEND_API_KEY?.trim();
  const from = env.ALERT_FROM_EMAIL?.trim();
  return key && from ? resendMailer(key, from) : undefined;
}

/** A plain email address check: something@something.something, no spaces. */
export const isEmail = (s: string) => /^[^\s@<>,;"]{1,64}@[^\s@<>,;"]{1,190}\.[a-z]{2,}$/i.test(s);
