import { randomUUID } from 'node:crypto';

/** A bill number as the till prints it: lane and six digits, e.g. 01-000123. */
export function billLabel(lane: number | null | undefined, n: number | null | undefined): string {
  if (n == null) return '';
  const six = String(n).padStart(6, '0');
  return lane ? `${String(lane).padStart(2, '0')}-${six}` : six;
}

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
@font-face{font-family:Fraunces;src:url(/owner/fonts/fraunces-latin-500-normal.woff2) format("woff2");font-weight:500;font-display:swap}
@font-face{font-family:Fraunces;src:url(/owner/fonts/fraunces-latin-600-normal.woff2) format("woff2");font-weight:600 700;font-display:swap}
@font-face{font-family:"Plus Jakarta Sans";src:url(/owner/fonts/plus-jakarta-sans-latin-400-normal.woff2) format("woff2");font-weight:400;font-display:swap}
@font-face{font-family:"Plus Jakarta Sans";src:url(/owner/fonts/plus-jakarta-sans-latin-500-normal.woff2) format("woff2");font-weight:500;font-display:swap}
@font-face{font-family:"Plus Jakarta Sans";src:url(/owner/fonts/plus-jakarta-sans-latin-600-normal.woff2) format("woff2");font-weight:600;font-display:swap}
@font-face{font-family:"Plus Jakarta Sans";src:url(/owner/fonts/plus-jakarta-sans-latin-700-normal.woff2) format("woff2");font-weight:700 800;font-display:swap}
:root{--bg:#f5f3ee;--card:#fff;--ink:#18202e;--mute:#667085;--line:#e8e3d9;--line-2:#d8d1c3;--navy:#10223a;--navy-2:#183a5e;--brand:#183a5e;
--gold:#c8a24a;--gold-soft:#f6efdc;--bad:#b42318;--warn:#a15c07;--ok:#1f7a5a;--serif:Fraunces,Georgia,"Times New Roman",serif;
--sans:"Plus Jakarta Sans",-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;--side:256px;--ease:cubic-bezier(.22,.8,.24,1);
--shadow:0 1px 2px rgba(16,24,40,.05),0 10px 28px -14px rgba(16,24,40,.16)}
*{box-sizing:border-box}html{-webkit-text-size-adjust:100%}
body{margin:0;font:15px/1.55 var(--sans);color:var(--ink);background:var(--bg);font-feature-settings:"tnum" 1;-webkit-font-smoothing:antialiased}
a{color:var(--navy-2);text-decoration:none;font-weight:500}a:hover{color:var(--navy);text-decoration:underline;text-underline-offset:3px}
header{background:linear-gradient(180deg,#132a46 0%,#0d1b2e 100%);color:#dbe3ee;display:flex;gap:12px;align-items:center;flex-wrap:wrap}
header h1{font:600 22px/1.2 var(--serif);margin:0;color:#fff;letter-spacing:-.01em}
header h1::before{content:"QuickPOS";display:block;font:700 10.5px/1 var(--sans);letter-spacing:.22em;text-transform:uppercase;color:var(--gold);margin-bottom:8px}
nav{display:flex;gap:4px;flex-wrap:wrap}
nav a{color:inherit;font-weight:500;padding:9px 12px;border-radius:10px;transition:background .25s var(--ease),color .25s,box-shadow .25s}
nav a:hover{text-decoration:none;color:#fff;background:rgba(255,255,255,.07)}
header nav a[aria-current]{color:#fff;background:rgba(200,162,74,.16);box-shadow:inset 3px 0 0 var(--gold)}
header form{display:flex;gap:6px;align-items:center}
.attention{list-style:none;margin:0;padding:0}.attention li{padding:10px 12px;border-radius:10px;margin:0 0 6px;border-left:4px solid var(--gold);background:rgba(200,162,74,.08)}.attention li.bad{border-left-color:#b42318;background:rgba(180,35,24,.06)}.attention a{color:inherit;text-decoration:none;font-weight:600;display:block}.attention a::after{content:" →";opacity:.5}
.batches{list-style:none;margin:0;padding:0}.batches li{border:1px solid var(--line);border-left:4px solid var(--line-2);border-radius:12px;padding:12px 14px;margin:0 0 10px}
.batches li.warn{border-left-color:var(--gold)}.batches li.bad{border-left-color:var(--bad)}.batches .small{margin:0}
.batch-head{display:grid;grid-template-columns:1fr auto auto;gap:4px 18px;align-items:start}.batch-left{text-align:right}
.batch-do{display:flex;flex-wrap:wrap;gap:8px;margin-top:10px}.batch-do form{display:flex;gap:6px;align-items:center;margin:0}.batch-do input{width:84px}
@media (max-width:520px){.batch-head{grid-template-columns:1fr auto}.batch-head>div:first-child{grid-column:1/-1}.batch-left{text-align:right}}
.searchbar{display:flex;gap:8px;align-items:center;margin:0 0 16px}.searchbar input{flex:1;font-size:16px;padding:12px 14px}
header input{background:rgba(255,255,255,.08);border-color:rgba(255,255,255,.14);color:#fff;min-width:0}header input::placeholder{color:#93a1b5}
header input:focus{border-color:var(--gold);box-shadow:0 0 0 3px rgba(200,162,74,.25)}header input[type=date]{color-scheme:dark}
header a.btn,header button.ghost{background:transparent;color:#dbe3ee;border-color:rgba(255,255,255,.18);box-shadow:none}
header a.btn:hover,header button.ghost:hover{background:rgba(255,255,255,.08);color:#fff;border-color:rgba(255,255,255,.3)}
main{max-width:1240px;margin:0 auto;padding:32px 40px 56px}
main nav{margin-bottom:16px;background:var(--card);border:1px solid var(--line);border-radius:12px;padding:4px;display:inline-flex}
main nav a{color:var(--mute);padding:7px 14px}main nav a:hover{background:var(--bg);color:var(--ink)}main nav a[aria-current]{background:var(--navy);color:#fff}
.card{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:22px 24px;margin-bottom:22px;box-shadow:var(--shadow)}
.card h2{font:600 19px/1.3 var(--serif);letter-spacing:-.01em;margin:0 0 16px;display:flex;flex-wrap:wrap;align-items:baseline;gap:4px 12px}
.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(190px,1fr));gap:16px;margin-bottom:22px}
.tile{position:relative;display:flex;flex-direction:column-reverse;gap:6px;background:var(--card);border:1px solid var(--line);border-radius:16px;
padding:20px 20px 18px;box-shadow:var(--shadow);overflow:hidden;animation:fadeUp .6s var(--ease) both}
.tile::before{content:"";position:absolute;inset:0 auto 0 0;width:4px;background:var(--gold)}
.tile:nth-child(5n+2)::before{background:var(--navy-2)}.tile:nth-child(5n+3)::before{background:#2f7d6d}.tile:nth-child(5n+4)::before{background:#8a5a83}.tile:nth-child(5n+5)::before{background:#c0613d}
.tile:nth-child(2){animation-delay:.06s}.tile:nth-child(3){animation-delay:.12s}.tile:nth-child(4){animation-delay:.18s}.tile:nth-child(5){animation-delay:.24s}
.tile b{display:block;font:600 30px/1.1 var(--serif);letter-spacing:-.02em;font-variant-numeric:lining-nums tabular-nums;overflow-wrap:anywhere}
.tile span{color:var(--mute);font-size:12px;font-weight:600;letter-spacing:.07em;text-transform:uppercase}
a.tile{color:inherit;font-weight:inherit;transition:transform .3s var(--ease),box-shadow .3s var(--ease),border-color .3s}
a.tile:hover{text-decoration:none;color:inherit;transform:translateY(-3px);border-color:var(--line-2);box-shadow:0 2px 4px rgba(16,24,40,.06),0 18px 36px -16px rgba(16,24,40,.28)}
a.tile.on{border-color:var(--gold);box-shadow:0 0 0 3px rgba(200,162,74,.22),var(--shadow)}
table{width:100%;border-collapse:separate;border-spacing:0;font-variant-numeric:tabular-nums}
th,td{text-align:left;padding:12px 12px;border-bottom:1px solid var(--line);vertical-align:top}
th{color:var(--mute);font-weight:600;font-size:11.5px;letter-spacing:.07em;text-transform:uppercase;background:#faf8f4;white-space:nowrap;border-bottom-color:var(--line-2)}
tr:first-child th:first-child{border-top-left-radius:10px}tr:first-child th:last-child{border-top-right-radius:10px}
tr:last-child td{border-bottom:0}td{transition:background .2s}tr:hover td{background:#fbfaf6}
td.n,th.n{text-align:right}td.n{white-space:nowrap;font-weight:500}
.mute{color:var(--mute)}.bad{color:var(--bad)}.warn{color:var(--warn)}.ok{color:var(--ok)}.small{font:500 13px/1.4 var(--sans);letter-spacing:0}
.tag{display:inline-block;font-family:var(--sans);font-size:11.5px;font-weight:600;line-height:1.6;padding:0 8px;border-radius:999px;background:#eef2f7;color:#344054;vertical-align:1px}
.tile b small{font:700 14px/1 var(--sans);letter-spacing:0;margin-left:6px;vertical-align:4px}
.tag.live{background:#e6f4ee;color:var(--ok)}.tag.quiet{background:#eef2f7;color:var(--mute)}
.hours td{padding:6px 12px;vertical-align:middle}.hours .bar{height:9px;border-radius:5px;background:var(--navy-2);min-width:2px;margin:2px 0;animation:grow .7s var(--ease) both;transform-origin:left}
.hours td:first-child{min-width:0;width:48px;position:static;box-shadow:none;white-space:nowrap}.hours .bar.prev{background:var(--line-2)}.key{display:inline-block;width:10px;height:10px;border-radius:3px;background:var(--navy-2);margin:0 6px 0 0;vertical-align:0}.key.prev{background:var(--line-2)}
@keyframes grow{from{transform:scaleX(0)}to{transform:scaleX(1)}}@media (prefers-reduced-motion:reduce){.hours .bar{animation:none}}
.tag.low{background:#fdf3e1;color:var(--warn)}.tag.refund,.tag.voided{background:#fdecea;color:var(--bad)}
button,input,select,textarea{font:inherit;color:var(--ink)}
button,a.btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;background:var(--brand);color:#fff;border:1px solid var(--brand);border-radius:10px;
padding:9px 16px;font-weight:600;font-size:14.5px;cursor:pointer;box-shadow:0 1px 2px rgba(16,24,40,.08);
transition:background .2s,border-color .2s,transform .2s var(--ease),box-shadow .2s}
button:hover{background:var(--navy);border-color:var(--navy);transform:translateY(-1px);box-shadow:0 6px 14px -6px rgba(16,34,58,.45)}
button:active,a.btn:active{transform:translateY(0);box-shadow:0 1px 2px rgba(16,24,40,.08)}
a.btn,button.ghost{background:var(--card);color:var(--ink);border-color:var(--line-2)}
a.btn:hover,button.ghost:hover{text-decoration:none;background:#faf8f4;color:var(--ink);border-color:#c4bba9;transform:translateY(-1px);box-shadow:0 4px 10px -6px rgba(16,24,40,.2)}
button.danger{background:var(--card);color:var(--bad);border-color:#efc6c0;padding:6px 12px}button.danger:hover{background:#fdecea;border-color:var(--bad);box-shadow:none}
:focus-visible{outline:3px solid rgba(200,162,74,.55);outline-offset:2px}
input,select,textarea{border:1px solid var(--line-2);border-radius:10px;padding:9px 12px;background:#fff;font-size:15px;transition:border-color .2s,box-shadow .2s}
input:focus,select:focus,textarea:focus{outline:0;border-color:var(--navy-2);box-shadow:0 0 0 4px rgba(24,58,94,.12)}
form.inline{display:inline}
body:has(>.login){min-height:100vh;display:grid;place-items:center;padding:20px;
background:radial-gradient(1200px 600px at 15% -10%,#24456d 0%,transparent 60%),radial-gradient(900px 500px at 110% 110%,#3a2f1a 0%,transparent 55%),#0d1b2e}
.login{width:100%;max-width:420px;margin:0;padding:34px 32px 30px;border:0;border-radius:20px;box-shadow:0 30px 60px -20px rgba(0,0,0,.5);animation:fadeUp .7s var(--ease) both}
.login h2{display:block;font:600 28px/1.2 var(--serif);margin:0 0 6px}
.login h2::before{content:"QuickPOS";display:block;font:700 11px/1 var(--sans);letter-spacing:.22em;text-transform:uppercase;color:var(--gold);margin-bottom:12px}
.login label{display:block;margin:16px 0 6px;color:var(--ink);font-size:13px;font-weight:600}
.login input{width:100%;padding:11px 13px}.login button{width:100%;margin-top:22px;padding:12px;font-size:15px}
.err{color:var(--bad);margin-top:12px;font-weight:600}.scroll{overflow-x:auto;-webkit-overflow-scrolling:touch}
details summary{cursor:pointer;font-weight:500}form.row{display:flex;gap:10px;align-items:center;flex-wrap:wrap}
ul.items{margin:6px 0 0;padding-left:18px;color:var(--mute);font-size:13px}
.fields{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:16px}
.fields label{display:block;color:var(--ink);font-size:13px;font-weight:600}
.fields input,.fields select,.fields textarea{width:100%;margin-top:6px;font-weight:400}
label.check{display:flex;gap:8px;align-items:center;color:var(--ink);font-size:15px;font-weight:500}label.check input{width:auto;margin:0;accent-color:var(--brand)}
.actions{margin-top:16px;display:flex;gap:10px;flex-wrap:wrap;align-items:center}
.notice{background:#eef7f2;border:1px solid #cfe8dc;border-left:4px solid var(--ok);border-radius:12px;padding:12px 16px;margin-bottom:22px;font-weight:500;animation:slideIn .5s var(--ease) both}
.notice.bad{background:#fdf1ef;border-color:#f3cdc7;border-left-color:var(--bad);color:var(--ink)}
.grid2{display:grid;grid-template-columns:repeat(auto-fit,minmax(320px,1fr));gap:0 22px}.grid2 .fields{grid-template-columns:repeat(auto-fit,minmax(140px,1fr))}
main>*{animation:fadeUp .55s var(--ease) both}main>:nth-child(2){animation-delay:.05s}main>:nth-child(3){animation-delay:.1s}main>:nth-child(4){animation-delay:.15s}
main>:nth-child(5){animation-delay:.2s}main>:nth-child(n+6){animation-delay:.25s}
@keyframes fadeUp{from{opacity:0;transform:translateY(10px)}to{opacity:1;transform:none}}
@keyframes slideIn{from{opacity:0;transform:translateY(-6px)}to{opacity:1;transform:none}}
@keyframes sideIn{from{opacity:0;transform:translateX(-12px)}to{opacity:1;transform:none}}
@media (min-width:981px){
header{position:fixed;inset:0 auto 0 0;width:var(--side);flex-direction:column;align-items:stretch;flex-wrap:nowrap;gap:10px;padding:30px 18px 22px;overflow-y:auto;z-index:5;
box-shadow:1px 0 0 rgba(255,255,255,.04)}
header h1{padding:0 10px 22px;margin-bottom:6px;border-bottom:1px solid rgba(255,255,255,.08)}
header nav{flex-direction:column;flex-wrap:nowrap;gap:2px;margin-bottom:12px}header nav a{animation:sideIn .5s var(--ease) both}
header nav a:nth-child(2){animation-delay:.03s}header nav a:nth-child(3){animation-delay:.06s}header nav a:nth-child(4){animation-delay:.09s}
header nav a:nth-child(5){animation-delay:.12s}header nav a:nth-child(6){animation-delay:.15s}header nav a:nth-child(7){animation-delay:.18s}
header>form:not([action="/owner/logout"]){flex-wrap:wrap}header>form:not([action="/owner/logout"]) input{flex:1 1 100%}
header>form:not([action="/owner/logout"]) button{flex:1 1 100%}
header>a.btn{margin-top:auto}header>a.btn,header>form[action="/owner/logout"] button{width:100%;justify-content:flex-start}
header+main{margin-left:calc(var(--side) + max(0px,(100vw - var(--side) - 1240px) / 2));margin-right:auto}}
@media (max-width:980px){
header{padding:14px 16px 10px;gap:10px;position:sticky;top:0;z-index:5}header h1{flex:1 1 auto;font-size:19px}header h1::before{margin-bottom:5px}
header nav{order:10;flex-basis:calc(100% + 32px);flex-wrap:nowrap;overflow-x:auto;margin:0 -16px;padding:2px 16px 4px;scrollbar-width:none}header nav::-webkit-scrollbar{display:none}
nav a{white-space:nowrap}header nav a[aria-current]{box-shadow:inset 0 -2px 0 var(--gold)}
header>form:not([action="/owner/logout"]){order:9;flex:1 1 100%}header>form input[type=search],header>form input[type=date]{flex:1}
header a.btn,header button.ghost{padding:6px 10px;font-size:13px}
main{padding:20px 14px 44px}.card{padding:18px 16px;border-radius:14px}.card h2{font-size:18px}
.tiles{grid-template-columns:repeat(2,minmax(0,1fr));gap:12px}.tile{padding:16px 16px 14px}.tile b{font-size:24px}.tile span{font-size:11px}
.fields,.grid2,.grid2 .fields{grid-template-columns:1fr}form.row>input{flex:1 1 100%}form.row>select{flex:1 1 40%;min-width:0}
input,select,textarea{font-size:16px}
th:first-child,td:first-child{min-width:150px;position:sticky;left:0;z-index:1;background:var(--card);box-shadow:1px 0 0 var(--line)}th:first-child{background:#faf8f4}
th,td{padding:10px 9px}main nav{display:flex;overflow-x:auto}}
@media (prefers-reduced-motion:reduce){*,*::before,*::after{animation:none!important;transition:none!important}}
@media print{header{display:none}header+main{margin:0}body{background:#fff}.card,.tile{box-shadow:none}main>*{animation:none}}`;

export function page(title: string, body: string, refreshSeconds?: number): string {
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">${refreshSeconds ? `<meta http-equiv="refresh" content="${Math.max(15, Math.floor(refreshSeconds))}">` : ''}
<meta name="robots" content="noindex"><meta name="theme-color" content="#10223a">
<link rel="preload" href="/owner/fonts/plus-jakarta-sans-latin-400-normal.woff2" as="font" type="font/woff2" crossorigin>
<link rel="preload" href="/owner/fonts/fraunces-latin-600-normal.woff2" as="font" type="font/woff2" crossorigin><title>${esc(title)}</title><style>${CSS}</style></head><body>${body}</body></html>`;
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

/**
 * A new-record form carries its own id, so a double click or a resend of
 * the same form saves one record, not two.
 */
export const fidField = () => `<input type="hidden" name="fid" value="${randomUUID()}">`;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
/** The form's own id when it sent a valid one, else a new id. */
export const formId = (f: { fid?: string }) => (f.fid && UUID.test(f.fid) ? f.fid : randomUUID());
