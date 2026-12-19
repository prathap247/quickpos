/** Escapes text for HTML bodies and attribute values. */
export function esc(v: unknown): string {
  return String(v ?? '').replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
}

export function money(cents: number | string | null | undefined): string {
  const n = Number(cents ?? 0);
  const sign = n < 0 ? '-' : '';
  const a = Math.abs(n);
  return `${sign}$${Math.floor(a / 100).toLocaleString('en-AU')}.${String(a % 100).padStart(2, '0')}`;
}

const CSS = `
:root{--bg:#f6f7f9;--card:#fff;--ink:#1d2330;--mute:#667085;--line:#e4e7ec;--brand:#0f6e56;--bad:#b42318}
*{box-sizing:border-box}body{margin:0;font:15px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;background:var(--bg);color:var(--ink)}
header{background:var(--card);border-bottom:1px solid var(--line);padding:12px 20px;display:flex;gap:12px;align-items:center;flex-wrap:wrap}
header h1{font-size:18px;margin:0;flex:1}main{max-width:1100px;margin:0 auto;padding:20px}
.card{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:16px;margin-bottom:16px}
.card h2{font-size:15px;margin:0 0 12px}.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:12px;margin-bottom:16px}
.tile{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:14px}.tile b{display:block;font-size:22px;font-variant-numeric:tabular-nums}
.tile span{color:var(--mute);font-size:13px}table{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums}
th,td{text-align:left;padding:8px 6px;border-bottom:1px solid var(--line);vertical-align:top}th{color:var(--mute);font-weight:600;font-size:13px}
td.n,th.n{text-align:right}.mute{color:var(--mute)}.bad{color:var(--bad)}.tag{font-size:12px;padding:1px 6px;border-radius:6px;background:#eef4ff}
.tag.refund{background:#fef3f2;color:var(--bad)}button,input{font:inherit}button{background:var(--brand);color:#fff;border:0;border-radius:8px;padding:8px 14px;cursor:pointer}
button.ghost{background:none;color:var(--ink);border:1px solid var(--line)}button.danger{background:none;color:var(--bad);border:1px solid #fda29b;padding:4px 10px}
input{border:1px solid var(--line);border-radius:8px;padding:8px 10px}form.inline{display:inline}
.login{max-width:360px;margin:12vh auto}.login label{display:block;margin:12px 0 4px;color:var(--mute);font-size:13px}.login input{width:100%}
.login button{width:100%;margin-top:16px}.err{color:var(--bad);margin-top:10px}.scroll{overflow-x:auto}
details summary{cursor:pointer}nav{display:flex;gap:4px;flex-wrap:wrap}.warn{color:#b54708}.tag.low{background:#fffaeb;color:#b54708}a.tile{text-decoration:none;color:inherit}a.tile:hover{border-color:#98a2b3}a.tile.on{border-color:var(--brand);box-shadow:0 0 0 1px var(--brand)}.small{font-size:13px;font-weight:400;margin-left:8px}form.row{display:flex;gap:8px;align-items:center;flex-wrap:wrap}.ok{color:var(--brand)}nav a{color:var(--ink);text-decoration:none;padding:6px 12px;border-radius:8px}nav a[aria-current]{background:#e6f2ee;color:var(--brand);font-weight:600}ul.items{margin:4px 0 0;padding-left:18px;color:var(--mute);font-size:13px}
.fields{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:12px}.fields label{display:block;color:var(--mute);font-size:13px}
.fields input,.fields select{width:100%;margin-top:4px}select{font:inherit;border:1px solid var(--line);border-radius:8px;padding:8px 10px;background:#fff}
label.check{display:flex;gap:8px;align-items:center;color:var(--ink);font-size:15px}label.check input{width:auto;margin:0}
.actions{margin-top:14px;display:flex;gap:8px;flex-wrap:wrap;align-items:center}a.btn{display:inline-block;text-decoration:none;border:1px solid var(--line);border-radius:8px;padding:8px 14px;color:var(--ink)}
.notice{background:#ecfdf3;border:1px solid #abefc6;border-radius:10px;padding:10px 14px;margin-bottom:16px}.notice.bad{background:#fef3f2;border-color:#fda29b}
.grid2{display:grid;grid-template-columns:repeat(auto-fit,minmax(320px,1fr));gap:0 16px}.grid2 .fields{grid-template-columns:repeat(auto-fit,minmax(140px,1fr))}`;

export function page(title: string, body: string): string {
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex"><title>${esc(title)}</title><style>${CSS}</style></head><body>${body}</body></html>`;
}

/** Parses "$3.50", "3.5" or "3" into cents. Undefined when blank or not money. */
export function parseMoney(v: unknown): number | undefined {
  const t = String(v ?? '').trim().replace(/^\$/, '').replace(/,/g, '');
  if (!/^\d{1,7}(\.\d{1,2})?$/.test(t)) return undefined;
  const [d, c = ''] = t.split('.');
  return Number(d) * 100 + Number(c.padEnd(2, '0'));
}

/** Cents as a plain "3.50" for an input's value. */
export const plain = (cents: number | string | null | undefined) =>
  cents == null || cents === '' ? '' : (Number(cents) / 100).toFixed(2);

export const notice = (text: string | undefined, bad = false) =>
  text ? `<p class="notice${bad ? ' bad' : ''}" role="status">${esc(text)}</p>` : '';
