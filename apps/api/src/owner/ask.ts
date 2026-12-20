import Anthropic from '@anthropic-ai/sdk';
import type { BetaMessage, MessageCreateParamsNonStreaming, BetaMessageParam, BetaToolUnion } from '@anthropic-ai/sdk/resources/beta/messages/messages';
import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { stockLevels } from '../alerts/stock-levels.js';
import { guard, shell } from './backoffice.js';
import { esc, fidField, notice } from './html.js';

/** Sends one request to Claude. Tests pass a fake; the server builds it from ANTHROPIC_API_KEY. */
export type AskModel = (req: MessageCreateParamsNonStreaming) => Promise<BetaMessage>;

export const ASK_MODEL = 'claude-opus-5-5';

/** A Claude client from the environment, or undefined (the Ask page then says it is off). */
export function askFromEnv(env = process.env): AskModel | undefined {
  if (!env.ANTHROPIC_API_KEY) return undefined;
  const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY, maxRetries: 2, timeout: 120_000 });
  return (req) => client.beta.messages.create(req);
}

const Day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const Range = z.object({ from: Day, to: Day });

const TOOLS: BetaToolUnion[] = [
  {
    name: 'sales_summary',
    description:
      'Totals for a date range (inclusive, shop local dates): sales incl GST, GST, bill count, refunds, average bill, and takings by payment type. Use for any question about how much the shop took.',
    input_schema: {
      type: 'object',
      properties: { from: { type: 'string', description: 'YYYY-MM-DD' }, to: { type: 'string', description: 'YYYY-MM-DD' } },
      required: ['from', 'to'],
      additionalProperties: false,
    },
    strict: true,
  },
  {
    name: 'sales_breakdown',
    description:
      'Sales for a date range grouped by product, category, day or hour: quantity, sales incl GST, cost ex GST and profit ex GST. Sorted by sales (by time for day and hour). Use for best sellers, slow sellers, busiest hours or days, and profit questions.',
    input_schema: {
      type: 'object',
      properties: {
        from: { type: 'string', description: 'YYYY-MM-DD' },
        to: { type: 'string', description: 'YYYY-MM-DD' },
        by: { type: 'string', enum: ['product', 'category', 'day', 'hour'] },
        order: { type: 'string', enum: ['most', 'least'], description: 'For product and category: biggest sellers first, or smallest first.' },
        limit: { type: 'integer', description: 'Rows to return, 1 to 50.' },
      },
      required: ['from', 'to', 'by', 'order', 'limit'],
      additionalProperties: false,
    },
    strict: true,
  },
  {
    name: 'stock',
    description:
      'Stock on hand. With a search term, finds products by name or barcode. With show "low" or "out", lists products running low or out of stock. Gives price, cost, on hand, alert level, units sold in the last 28 days and days of stock left.',
    input_schema: {
      type: 'object',
      properties: {
        search: { type: 'string', description: 'Name or barcode, or empty for all.' },
        show: { type: 'string', enum: ['all', 'low', 'out'] },
      },
      required: ['search', 'show'],
      additionalProperties: false,
    },
    strict: true,
  },
  {
    name: 'staff_and_shifts',
    description: 'Shifts in a date range: who worked, when, how many bills and their sales, and any cash over or short at close.',
    input_schema: {
      type: 'object',
      properties: { from: { type: 'string', description: 'YYYY-MM-DD' }, to: { type: 'string', description: 'YYYY-MM-DD' } },
      required: ['from', 'to'],
      additionalProperties: false,
    },
    strict: true,
  },
];

const dollars = (c: unknown) => {
  const n = Number(c ?? 0);
  return `${n < 0 ? '-' : ''}$${(Math.abs(n) / 100).toFixed(2)}`;
};

/** Runs one read-only tool for one store. Every query is fixed SQL with the store id bound. */
export async function runAskTool(pool: pg.Pool, storeId: string, tz: string, name: string, input: unknown): Promise<string> {
  const range = `s.store_id = $1 AND s.status IN ('completed', 'refund')
      AND s.created_at >= ($2::date)::timestamp AT TIME ZONE $4 AND s.created_at < ($3::date + 1)::timestamp AT TIME ZONE $4`;
  switch (name) {
    case 'sales_summary': {
      const r = Range.parse(input);
      const t = (
        await pool.query<Record<string, string>>(
          `SELECT coalesce(sum(s.total_cents), 0) AS total, coalesce(sum(s.gst_cents), 0) AS gst,
                  count(*) FILTER (WHERE s.status = 'completed') AS bills,
                  coalesce(-sum(s.total_cents) FILTER (WHERE s.status = 'refund'), 0) AS refunds
             FROM sales s WHERE ${range}`,
          [storeId, r.from, r.to, tz],
        )
      ).rows[0]!;
      const tenders = (
        await pool.query<{ tender: string; cash_out: boolean; amount: string }>(
          `SELECT p.tender, p.cash_out, sum(p.amount_cents) AS amount
             FROM payments p JOIN sales s ON s.id = p.sale_id WHERE ${range}
            GROUP BY 1, 2 ORDER BY 3 DESC`,
          [storeId, r.from, r.to, tz],
        )
      ).rows;
      const bills = Number(t.bills);
      return JSON.stringify({
        from: r.from, to: r.to, salesInclGst: dollars(t.total), gst: dollars(t.gst), bills, refunds: dollars(t.refunds),
        averageBill: bills ? dollars(Number(t.total) / bills) : null,
        byPayment: tenders.map((x) => ({ type: x.cash_out ? 'cash out given' : x.tender, amount: dollars(x.amount) })),
      });
    }
    case 'sales_breakdown': {
      const r = Range.extend({
        by: z.enum(['product', 'category', 'day', 'hour']),
        order: z.enum(['most', 'least']).catch('most'),
        limit: z.coerce.number().int().catch(20),
      }).parse(input);
      const limit = Math.min(50, Math.max(1, r.limit));
      const group = {
        product: `coalesce(p.name, l.name)`,
        category: `coalesce(p.category, 'No category')`,
        day: `to_char(s.created_at AT TIME ZONE $4, 'YYYY-MM-DD Dy')`,
        hour: `to_char(s.created_at AT TIME ZONE $4, 'HH24') || ':00'`,
      }[r.by];
      const order = r.by === 'day' || r.by === 'hour' ? '1' : r.order === 'least' ? 'sales ASC' : 'sales DESC';
      const rows = (
        await pool.query<Record<string, string>>(
          `SELECT ${group} AS key, sum(l.quantity) AS qty, sum(l.quantity * l.unit_price_cents) AS sales,
                  sum(CASE WHEN l.gst_free THEN 0 ELSE round(l.quantity * l.unit_price_cents / 11.0) END) AS gst,
                  sum(l.quantity * l.cost_cents) AS cost
             FROM sale_lines l JOIN sales s ON s.id = l.sale_id LEFT JOIN products p ON p.id = l.product_id
            WHERE ${range} GROUP BY 1 ORDER BY ${order} LIMIT ${limit}`,
          [storeId, r.from, r.to, tz],
        )
      ).rows;
      return JSON.stringify(
        rows.map((x) => ({
          [r.by]: x.key, quantity: Number(x.qty), salesInclGst: dollars(x.sales), costExGst: dollars(x.cost),
          profitExGst: dollars(Number(x.sales) - Number(x.gst) - Number(x.cost)),
        })),
      );
    }
    case 'stock': {
      const r = z.object({ search: z.string().max(100).catch(''), show: z.enum(['all', 'low', 'out']).catch('all') }).parse(input);
      const rows = (await stockLevels(pool, storeId, { q: r.search.trim() }))
        .filter((x) => r.show === 'all' || (r.show === 'out' ? x.state === 'out' : x.state !== 'ok'))
        .slice(0, 40);
      const q = (n: number, kg: boolean) => (kg ? `${(n / 1000).toFixed(3)} kg` : n);
      return JSON.stringify(
        rows.map((x) => ({
          name: x.name, category: x.category, supplier: x.supplier, price: dollars(x.priceCents), costExGst: dollars(x.costCents),
          onHand: q(x.onHand, x.kg), alertAt: q(x.alertAt, x.kg), soldLast28Days: q(x.sold, x.kg), daysLeft: x.daysLeft,
          state: x.state, suggestedOrder: x.suggest ? q(x.suggest, x.kg) : 0,
        })),
      );
    }
    case 'staff_and_shifts': {
      const r = Range.parse(input);
      const rows = (
        await pool.query<Record<string, string | null>>(
          `SELECT coalesce(sh.staff_name, sh.staff_id) AS staff, to_char(sh.opened_at AT TIME ZONE $4, 'YYYY-MM-DD HH24:MI') AS opened,
                  to_char(sh.closed_at AT TIME ZONE $4, 'YYYY-MM-DD HH24:MI') AS closed,
                  sh.counted_cash_cents - sh.expected_cash_cents AS over_short,
                  (SELECT count(*) FROM sales s WHERE s.shift_id = sh.id AND s.status = 'completed') AS bills,
                  (SELECT coalesce(sum(s.total_cents), 0) FROM sales s WHERE s.shift_id = sh.id AND s.status IN ('completed', 'refund')) AS total
             FROM shifts sh
            WHERE sh.store_id = $1 AND sh.opened_at >= ($2::date)::timestamp AT TIME ZONE $4
              AND sh.opened_at < ($3::date + 1)::timestamp AT TIME ZONE $4
            ORDER BY sh.opened_at LIMIT 200`,
          [storeId, r.from, r.to, tz],
        )
      ).rows;
      return JSON.stringify(
        rows.map((x) => ({
          staff: x.staff, opened: x.opened, closed: x.closed ?? 'still open', bills: Number(x.bills), sales: dollars(x.total),
          cashOverShort: x.over_short == null ? null : dollars(x.over_short),
        })),
      );
    }
    default:
      throw new Error(`unknown tool ${name}`);
  }
}

const MAX_ROUNDS = 8;

/** Asks Claude one question about the store, letting it call the read-only tools above. */
export async function answerQuestion(
  pool: pg.Pool,
  ask: AskModel,
  o: { storeId: string; storeName: string; tz: string },
  question: string,
): Promise<string> {
  const today = (await pool.query<{ d: string }>(`SELECT to_char(now() AT TIME ZONE $1, 'YYYY-MM-DD Dy') AS d`, [o.tz])).rows[0]!.d;
  const system = [
    `You answer questions from the owner of ${o.storeName}, a shop in Australia using the QuickPOS till system.`,
    `Today is ${today} in the shop's time zone (${o.tz}). Money is AUD.`,
    'Use the tools to look up real figures; never guess a number. If the tools cannot answer, say what you can and what is missing.',
    'The owner reads on a phone: answer in a few short plain sentences or a short list, without Markdown headings, tables or bold.',
    'Prices include GST unless marked ex GST. Profit is ex GST.',
  ].join('\n');
  const messages: BetaMessageParam[] = [{ role: 'user', content: question }];
  for (let round = 0; round < MAX_ROUNDS; round++) {
    const res = await ask({
      model: ASK_MODEL,
      max_tokens: 4000,
      system,
      tools: TOOLS,
      messages,
      output_config: { effort: 'medium' },
      betas: ['server-side-fallback-2026-07-01'],
      fallbacks: 'default',
    });
    if (res.stop_reason === 'refusal') return 'Sorry, I can’t help with that question.';
    const text = res.content.flatMap((b) => (b.type === 'text' ? [b.text] : [])).join('\n').trim();
    if (res.stop_reason !== 'tool_use') return text || 'Sorry, I couldn’t find an answer. Try asking another way.';
    messages.push({ role: 'assistant', content: res.content });
    const results = [];
    for (const b of res.content) {
      if (b.type !== 'tool_use') continue;
      try {
        results.push({ type: 'tool_result' as const, tool_use_id: b.id, content: await runAskTool(pool, o.storeId, o.tz, b.name, b.input) });
      } catch (e) {
        const msg = e instanceof z.ZodError ? 'Bad input: dates must be YYYY-MM-DD.' : 'That lookup failed.';
        results.push({ type: 'tool_result' as const, tool_use_id: b.id, content: msg, is_error: true });
      }
    }
    messages.push({ role: 'user', content: results });
  }
  return 'That question needed too many lookups. Try asking something narrower.';
}

const EXAMPLES = [
  'How much did we take yesterday compared with the same day last week?',
  'What are my 10 best sellers this month and their profit?',
  'Which products are running low and how many should I order?',
  'What was the busiest hour last Saturday?',
  'Which products have not sold in the last 28 days?',
];

/** Owner "Ask" page: type a question about the shop, get a short answer from Claude. */
export const askRoutes =
  (pool: pg.Pool, deps: { ask?: AskModel }): FastifyPluginAsync =>
  async (app) => {
    const form = (q = '') => `
      <form class="card" method="post" action="/owner/ask">
        <h2>Ask about your shop</h2>
        <p class="mute">Ask in plain words. Answers come from your own sales and stock; nothing is changed.</p>
        ${fidField()}
        <label>Your question<textarea name="q" rows="3" maxlength="500" required>${esc(q)}</textarea></label>
        <p><button type="submit">Ask</button></p>
        <p class="mute small">Try: ${EXAMPLES.map((e) => `<a href="/owner/ask?q=${encodeURIComponent(e)}">${esc(e)}</a>`).join(' · ')}</p>
      </form>`;
    const off = `<section class="card"><h2>Ask is not switched on</h2>
      <p class="mute">The server needs an ANTHROPIC_API_KEY setting. Each question costs a few cents on your Anthropic account.</p></section>`;

    app.get('/owner/ask', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const q = String((req.query as { q?: string }).q ?? '').slice(0, 500);
      return shell(o, 'ask', 'Ask', deps.ask ? form(q) : off);
    });

    app.post('/owner/ask', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      if (!deps.ask) return shell(o, 'ask', 'Ask', off);
      const q = String((req.body as { q?: string } | undefined)?.q ?? '').trim().slice(0, 500);
      if (!q) return shell(o, 'ask', 'Ask', `${notice('Type a question first.', true)}${form()}`);
      try {
        const answer = await answerQuestion(pool, deps.ask, o, q);
        return shell(
          o,
          'ask',
          'Ask',
          `<section class="card"><h2>${esc(q)}</h2><div class="answer">${esc(answer).replace(/\n/g, '<br>')}</div>
            <p class="mute small">Check important figures on the Reports page before acting on them.</p></section>${form()}`,
        );
      } catch (e) {
        req.log.error({ err: e }, 'ask failed');
        const busy = e instanceof Anthropic.RateLimitError || e instanceof Anthropic.InternalServerError || e instanceof Anthropic.APIConnectionError;
        return shell(o, 'ask', 'Ask', `${notice(busy ? 'The answer service is busy. Try again in a minute.' : 'Something went wrong getting an answer. Try again.', true)}${form(q)}`);
      }
    });
  };
