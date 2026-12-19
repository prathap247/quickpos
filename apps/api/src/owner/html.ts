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
@font-face{font-family:Shrikhand;src:url(/owner/fonts/shrikhand-latin-400-normal.woff2) format("woff2");font-weight:400;font-display:swap}
@font-face{font-family:"Space Grotesk";src:url(/owner/fonts/space-grotesk-latin-400-normal.woff2) format("woff2");font-weight:400;font-display:swap}
@font-face{font-family:"Space Grotesk";src:url(/owner/fonts/space-grotesk-latin-500-normal.woff2) format("woff2");font-weight:500;font-display:swap}
@font-face{font-family:"Space Grotesk";src:url(/owner/fonts/space-grotesk-latin-700-normal.woff2) format("woff2");font-weight:600 800;font-display:swap}
@font-face{font-family:"Space Mono";src:url(/owner/fonts/space-mono-latin-400-normal.woff2) format("woff2");font-weight:400;font-display:swap}
@font-face{font-family:"Space Mono";src:url(/owner/fonts/space-mono-latin-700-normal.woff2) format("woff2");font-weight:700;font-display:swap}
:root{--bg:#fbf0dc;--card:#fffaf0;--ink:#2a1b12;--mute:#7a6555;--line:#e3cfb0;--brand:#1f7a6d;--brand-dark:#155a50;--bad:#c2341f;
--warn:#a8580a;--mustard:#f4b43a;--orange:#ee7a2d;--red:#df4b36;--teal:#2a9d8f;--cream:#fff4dd;--edge:#2a1b12;
--display:Shrikhand,"Cooper Black",Georgia,serif;--sans:"Space Grotesk",-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;
--mono:"Space Mono",ui-monospace,Menlo,Consolas,monospace;--shadow:4px 4px 0 var(--edge);--ease:cubic-bezier(.2,.8,.2,1)}
*{box-sizing:border-box}html{-webkit-text-size-adjust:100%}
body{margin:0;font:16px/1.5 var(--sans);color:var(--ink);background-color:var(--bg);
background-image:radial-gradient(rgba(42,27,18,.07) 1.2px,transparent 1.6px);background-size:18px 18px}
a{color:var(--brand-dark);text-decoration-thickness:2px;text-underline-offset:3px}a:hover{color:var(--red)}
header{position:relative;background:var(--ink);color:var(--cream);padding:14px 22px 22px;display:flex;gap:12px;align-items:center;flex-wrap:wrap}
header::after{content:"";position:absolute;left:0;right:0;bottom:0;height:8px;transform-origin:left;animation:draw .9s var(--ease) both;
background:linear-gradient(to bottom,var(--red) 0 25%,var(--orange) 25% 50%,var(--mustard) 50% 75%,var(--teal) 75%)}
header h1{font:400 28px/1.1 var(--display);margin:0;flex:1 1 auto;white-space:nowrap;color:var(--mustard);text-shadow:2px 2px 0 var(--red);letter-spacing:.5px;animation:swing .7s var(--ease) both}
header h1::before{content:"QuickPOS";display:block;font:700 11px/1 var(--mono);letter-spacing:.25em;text-transform:uppercase;color:#d8c4a6;text-shadow:none;margin-bottom:4px}
main{max-width:1180px;margin:0 auto;padding:26px 22px 48px}
nav{display:flex;gap:6px;flex-wrap:wrap}header nav{order:10;flex-basis:100%;margin-top:2px}
nav a{color:inherit;text-decoration:none;padding:7px 13px;border-radius:999px;font-weight:700;font-size:13px;letter-spacing:.08em;text-transform:uppercase;
border:2px solid transparent;transition:background .2s,transform .2s var(--ease),border-color .2s}
nav a:hover{color:inherit;border-color:currentColor;transform:translateY(-2px)}
nav a[aria-current]{background:var(--mustard);color:var(--ink);border-color:var(--edge);box-shadow:2px 2px 0 var(--red)}
main nav{margin-bottom:14px}main nav a{background:var(--card);border-color:var(--edge)}main nav a[aria-current]{box-shadow:3px 3px 0 var(--edge)}
header input{background:var(--cream)}header a.btn,header button.ghost{background:transparent;color:var(--cream);border-color:var(--cream);box-shadow:none}
header a.btn:hover,header button.ghost:hover{background:var(--cream);color:var(--ink)}header form{display:flex;gap:6px;align-items:center}
.card{background:var(--card);border:2px solid var(--edge);border-radius:16px;padding:18px;margin-bottom:22px;box-shadow:var(--shadow)}
.card h2{font:700 14px/1.3 var(--sans);letter-spacing:.1em;text-transform:uppercase;margin:0 0 14px;display:flex;flex-wrap:wrap;align-items:baseline;gap:4px 8px}
.card h2::before{content:"";width:12px;height:12px;border-radius:50%;background:var(--red);box-shadow:16px 0 0 var(--mustard),32px 0 0 var(--teal);margin-right:40px;align-self:center;flex:none}
.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:16px;margin-bottom:22px}
.tile{position:relative;background:#ffe2a6;border:2px solid var(--edge);border-radius:16px;padding:16px 16px 14px;box-shadow:var(--shadow);overflow:hidden;animation:pop .55s var(--ease) both}
.tile:nth-child(5n+2){background:#ffc9b3}.tile:nth-child(5n+3){background:#bfe6dc}.tile:nth-child(5n+4){background:#d8cdf2}.tile:nth-child(5n+5){background:#f8cfe0}
.tile:nth-child(2){animation-delay:.07s}.tile:nth-child(3){animation-delay:.14s}.tile:nth-child(4){animation-delay:.21s}.tile:nth-child(5){animation-delay:.28s}
.tile::after{content:"";position:absolute;right:-22px;top:-22px;width:70px;height:70px;border-radius:50%;border:2px solid rgba(42,27,18,.18);
box-shadow:0 0 0 10px rgba(255,255,255,.25)}
.tile b,.tile span{position:relative;z-index:1}.tile b{display:block;font:700 26px/1.15 var(--mono);letter-spacing:-.5px;overflow-wrap:anywhere}
.tile span{color:var(--ink);opacity:.75;font-size:12px;font-weight:700;letter-spacing:.09em;text-transform:uppercase}
a.tile{text-decoration:none;color:inherit;transition:transform .2s var(--ease),box-shadow .2s var(--ease)}
a.tile:hover{transform:translate(-3px,-3px) rotate(-1deg);box-shadow:7px 7px 0 var(--edge);color:inherit}
a.tile.on{outline:3px solid var(--red);outline-offset:3px}
table{width:100%;border-collapse:separate;border-spacing:0;font-variant-numeric:tabular-nums}
th,td{text-align:left;padding:10px 8px;border-bottom:1.5px dashed var(--line);vertical-align:top}
th{color:var(--ink);font-weight:700;font-size:11.5px;letter-spacing:.09em;text-transform:uppercase;background:#f7e6c8;border-bottom:2px solid var(--edge);white-space:nowrap}
tr:first-child th:first-child{border-top-left-radius:10px}tr:first-child th:last-child{border-top-right-radius:10px}
tr:hover td{background:#fff0d2}td.n,th.n{text-align:right}td.n{font-family:var(--mono);font-size:14.5px;white-space:nowrap}
.mute{color:var(--mute)}.bad{color:var(--bad)}.warn{color:var(--warn)}.ok{color:var(--brand)}.small{font-size:13px;font-weight:500;letter-spacing:0;text-transform:none}
.tag{display:inline-block;font:700 11px/1.5 var(--mono);text-transform:uppercase;letter-spacing:.05em;padding:0 7px;border:1.5px solid var(--edge);border-radius:999px;background:#c9ebe3;vertical-align:1px}
.tag.low{background:var(--mustard);color:var(--ink)}.tag.refund,.tag.voided{background:#ffcdc2;color:#8a1c0f;animation:blink 1.2s ease-in-out 3}
button,input,select,textarea{font:inherit;color:var(--ink)}
button,a.btn{display:inline-flex;align-items:center;gap:6px;background:var(--brand);color:#fffaf0;border:2px solid var(--edge);border-radius:12px;padding:8px 15px;
font-weight:700;cursor:pointer;text-decoration:none;box-shadow:3px 3px 0 var(--edge);transition:transform .15s var(--ease),box-shadow .15s var(--ease),background .2s}
button:hover,a.btn:hover{transform:translate(-1px,-1px);box-shadow:4px 4px 0 var(--edge)}button:active,a.btn:active{transform:translate(2px,2px);box-shadow:1px 1px 0 var(--edge)}
a.btn,button.ghost{background:var(--card);color:var(--ink)}a.btn:hover,button.ghost:hover{background:var(--mustard);color:var(--ink)}
button.danger{background:var(--card);color:var(--bad);padding:5px 11px}button.danger:hover{background:var(--red);color:#fff}
button:focus-visible,a:focus-visible,input:focus-visible,select:focus-visible,textarea:focus-visible,summary:focus-visible{outline:3px solid var(--mustard);outline-offset:2px}
input,select,textarea{border:2px solid var(--edge);border-radius:10px;padding:8px 11px;background:#fff;font-size:16px;transition:box-shadow .15s}
input:focus,select:focus,textarea:focus{box-shadow:3px 3px 0 var(--mustard)}select{background:#fff}
form.inline{display:inline}
.login{max-width:400px;margin:10vh auto;margin-inline:max(14px,calc(50% - 200px));padding:28px;animation:rise .6s var(--ease) both}
.login h2{display:block;font:400 32px/1.1 var(--display);letter-spacing:.3px;text-transform:none;color:var(--red);text-shadow:2px 2px 0 var(--mustard);margin-bottom:6px}
.login h2::before{display:none}.login label{display:block;margin:14px 0 4px;color:var(--mute);font-size:12px;font-weight:700;letter-spacing:.08em;text-transform:uppercase}
.login input{width:100%}.login button{width:100%;justify-content:center;margin-top:20px;padding:11px;font-size:16px}
.err{color:var(--bad);margin-top:10px;font-weight:700}.scroll{overflow-x:auto;-webkit-overflow-scrolling:touch}
details summary{cursor:pointer;font-weight:500}form.row{display:flex;gap:10px;align-items:center;flex-wrap:wrap}
ul.items{margin:6px 0 0;padding-left:18px;color:var(--mute);font-size:13px}
.fields{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:14px}
.fields label{display:block;color:var(--mute);font-size:12px;font-weight:700;letter-spacing:.06em;text-transform:uppercase}
.fields input,.fields select,.fields textarea{width:100%;margin-top:5px;text-transform:none;letter-spacing:0;font-weight:400;color:var(--ink)}
label.check{display:flex;gap:8px;align-items:center;color:var(--ink);font-size:15px;text-transform:none;letter-spacing:0;font-weight:500}label.check input{width:auto;margin:0;accent-color:var(--brand)}
.actions{margin-top:16px;display:flex;gap:10px;flex-wrap:wrap;align-items:center}
.notice{background:#c9ebe3;border:2px solid var(--edge);border-radius:14px;padding:11px 15px;margin-bottom:22px;box-shadow:3px 3px 0 var(--edge);font-weight:500;animation:drop .5s var(--ease) both}
.notice.bad{background:#ffd5ca;color:var(--ink)}
.grid2{display:grid;grid-template-columns:repeat(auto-fit,minmax(320px,1fr));gap:0 22px}.grid2 .fields{grid-template-columns:repeat(auto-fit,minmax(140px,1fr))}
main>*{animation:rise .5s var(--ease) both}main>:nth-child(2){animation-delay:.05s}main>:nth-child(3){animation-delay:.1s}main>:nth-child(4){animation-delay:.15s}
main>:nth-child(5){animation-delay:.2s}main>:nth-child(6){animation-delay:.25s}main>:nth-child(n+7){animation-delay:.3s}
@keyframes rise{from{opacity:0;transform:translateY(16px)}to{opacity:1;transform:none}}
@keyframes pop{0%{opacity:0;transform:scale(.9) rotate(-2deg)}70%{transform:scale(1.02) rotate(.5deg)}100%{opacity:1;transform:none}}
@keyframes draw{from{transform:scaleX(0)}to{transform:scaleX(1)}}
@keyframes swing{from{opacity:0;transform:translateX(-14px) rotate(-3deg)}to{opacity:1;transform:none}}
@keyframes drop{from{opacity:0;transform:translateY(-10px)}to{opacity:1;transform:none}}
@keyframes blink{50%{background:var(--red);color:#fff}}
@media (max-width:720px){
header{padding:12px 14px 20px;gap:10px}header h1{font-size:24px;flex-basis:100%;white-space:normal}
header nav{flex-wrap:nowrap;overflow-x:auto;margin:0 -14px;padding:2px 14px 6px;flex-basis:calc(100% + 28px);scrollbar-width:none}header nav::-webkit-scrollbar{display:none}
nav a{white-space:nowrap}header>form{flex:1 1 auto}header>form input[type=search],header>form input[type=date]{flex:1;min-width:0}
main{padding:18px 12px 40px}.card{padding:14px;border-radius:14px;box-shadow:3px 3px 0 var(--edge)}
.tiles{grid-template-columns:repeat(2,minmax(0,1fr));gap:12px}.tile{padding:13px;box-shadow:3px 3px 0 var(--edge)}.tile b{font-size:20px}.tile span{font-size:11px}
.fields,.grid2,.grid2 .fields{grid-template-columns:1fr}form.row>input{flex:1 1 100%}form.row>select{flex:1 1 40%;min-width:0}
th:first-child,td:first-child{position:sticky;left:0;z-index:1;background:var(--card);box-shadow:2px 0 0 var(--line)}th:first-child{background:#f7e6c8}
td,th{padding:9px 7px}td.n{font-size:13.5px}}
@media (prefers-reduced-motion:reduce){*,*::before,*::after{animation:none!important;transition:none!important}}
@media print{body{background:#fff}header::after{display:none}.card,.tile{box-shadow:none}main>*{animation:none}}`;

export function page(title: string, body: string): string {
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex"><meta name="theme-color" content="#2a1b12">
<link rel="preload" href="/owner/fonts/space-grotesk-latin-400-normal.woff2" as="font" type="font/woff2" crossorigin>
<link rel="preload" href="/owner/fonts/shrikhand-latin-400-normal.woff2" as="font" type="font/woff2" crossorigin><title>${esc(title)}</title><style>${CSS}</style></head><body>${body}</body></html>`;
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
