// The page on which the user approves what an agent wants to do with live data. No scripts, no external files.
// Its colour is the message: blue only reads, red changes or deletes, green is approved.

const TEXTS = {
  en: {
    title: 'Approve access', asks: 'Your agent wants to', app: 'App', reason: 'Its reason',
    logs: 'read what the app logged', page: 'open and read this page', read: 'read from the database',
    write: 'change the database', restore: 'replace all current data with a backup', delete: 'delete the app and its data',
    detail: { page: 'Page', read: 'Query', write: 'Command', restore: 'Backup' },
    note: { write: 'A backup is made first.', restore: 'The current data is backed up first.', delete: 'A last backup is kept on the server.' },
    once: 'Allow once', write_once: 'Allow this change', restore_once: 'Allow replacing', delete_once: 'Allow deleting', deny: 'Refuse',
    quarter: 'Allow all reading for 15 minutes',
    quarterHint: 'Covers every page, the database and the logs of this app. Opening a page can also trigger actions.',
    approved: 'Approved', approvedHint: 'Tell your agent to continue.',
    refused: 'Refused', refusedHint: 'Your agent gets no access.',
    waiting: 'Waiting for you', none: 'Nothing to approve', noneHint: 'Requests from your agent appear here.',
    gone: 'No longer valid', goneHint: 'This request has expired or was already answered. Your agent can ask again.',
    failed: 'That did not work', failedHint: 'Open the link from your agent again.',
  },
  de: {
    title: 'Zugriff freigeben', asks: 'Dein Agent möchte', app: 'App', reason: 'Seine Begründung',
    logs: 'die Protokolle der App lesen', page: 'diese Seite öffnen und lesen', read: 'aus der Datenbank lesen',
    write: 'die Datenbank ändern', restore: 'alle aktuellen Daten durch eine Sicherung ersetzen', delete: 'die App und ihre Daten löschen',
    detail: { page: 'Seite', read: 'Abfrage', write: 'Befehl', restore: 'Sicherung' },
    note: { write: 'Vorher wird gesichert.', restore: 'Die aktuellen Daten werden vorher gesichert.', delete: 'Eine letzte Sicherung bleibt auf dem Server.' },
    once: 'Einmal erlauben', write_once: 'Änderung erlauben', restore_once: 'Ersetzen erlauben', delete_once: 'Löschen erlauben', deny: 'Ablehnen',
    quarter: 'Alles Lesen 15 Minuten erlauben',
    quarterHint: 'Gilt für alle Seiten, die Datenbank und die Protokolle dieser App. Das Öffnen einer Seite kann auch etwas auslösen.',
    approved: 'Freigegeben', approvedHint: 'Sag deinem Agenten, dass er weitermachen soll.',
    refused: 'Abgelehnt', refusedHint: 'Dein Agent bekommt keinen Zugriff.',
    waiting: 'Wartet auf dich', none: 'Nichts freizugeben', noneHint: 'Anfragen deines Agenten erscheinen hier.',
    gone: 'Nicht mehr gültig', goneHint: 'Diese Anfrage ist abgelaufen oder schon beantwortet. Dein Agent kann neu fragen.',
    failed: 'Das hat nicht geklappt', failedHint: 'Öffne den Link deines Agenten noch einmal.',
  },
};

const ICONS = {
  read: '<path d="M4 24s7.5-13 20-13 20 13 20 13-7.5 13-20 13S4 24 4 24Z"/><circle cx="24" cy="24" r="6"/>',
  write: '<path d="m8 40 2.5-10L32 8.5a4 4 0 0 1 5.7 0l1.8 1.8a4 4 0 0 1 0 5.7L18 37.5 8 40Zm20-27.5 7.5 7.5"/>',
  delete: '<path d="M8 13h32M19 13V8h10v5M12.5 13 15 40h18l2.5-27M21 20l.7 13M27 20l-.7 13"/>',
  approved: '<path pathLength="1" class="draw" d="m9 26 10 10 20-23"/>',
  refused: '<path d="m13 13 22 22M35 13 13 35"/>',
  idle: '<circle cx="24" cy="24" r="17"/><path d="M24 14v10l6 5"/>',
};

const STYLE = `
@view-transition{navigation:auto}
:root{color-scheme:light dark;--slip:oklch(.985 .004 250);--ink:oklch(.24 .03 255);--soft:oklch(.46 .03 255);--line:oklch(.82 .015 255);--well:oklch(.945 .01 255);
--tone:oklch(.43 .15 256)}
.change{--tone:oklch(.47 .18 27)}.approved{--tone:oklch(.43 .11 158)}.refused,.idle{--tone:oklch(.34 .025 255)}
@media(prefers-color-scheme:dark){:root{--slip:oklch(.21 .02 255);--ink:oklch(.95 .008 255);--soft:oklch(.76 .02 255);--line:oklch(.4 .02 255);--well:oklch(.27 .022 255)}}
*{box-sizing:border-box;margin:0}
html{background:var(--tone);-webkit-text-size-adjust:100%}
body{min-height:100dvh;font:1rem/1.5 system-ui,sans-serif;color:#fff;display:grid;align-content:center;gap:2rem;max-width:68rem;margin:auto;padding:2.5rem 1.25rem}
::selection{background:#fff;color:var(--tone)}
.slip ::selection{background:var(--tone);color:#fff}
svg{display:block;width:3.5rem;height:3.5rem;fill:none;stroke:currentColor;stroke-width:3.5;stroke-linecap:round;stroke-linejoin:round;margin-bottom:1.25rem}
h1{font-size:2.125rem;line-height:1.12;font-weight:750;letter-spacing:-.025em;text-wrap:balance;hyphens:auto}
header p{margin-top:.75rem;font-size:1.125rem;max-width:32rem}
.slip{background:var(--slip);color:var(--ink);border-radius:1.25rem;box-shadow:0 1.5rem 3rem -1rem oklch(0 0 0/.45);min-width:0}
dl,form{padding:1.5rem}
dt{font-size:.875rem;color:var(--soft)}
dd{overflow-wrap:anywhere}dd+dt{margin-top:1.125rem}
.app{font-size:1.25rem;font-weight:650;line-height:1.35}
pre{font:.9375rem/1.55 ui-monospace,monospace;white-space:pre-wrap;overflow-wrap:anywhere;background:var(--well);border-radius:.625rem;padding:.75rem .875rem;margin-top:.375rem;max-height:40vh;overflow:auto;scrollbar-color:var(--soft) transparent}
form{position:relative;border-top:2px dashed var(--line);display:grid;gap:.75rem}
form::before,form::after{content:"";position:absolute;top:-.6875rem;width:.6875rem;height:1.25rem;background:var(--tone)}
form::before{left:0;border-radius:0 1rem 1rem 0}form::after{right:0;border-radius:1rem 0 0 1rem}
button{font:inherit;font-weight:650;min-height:3.25rem;padding:.625rem 1rem;border-radius:.75rem;border:2px solid var(--line);background:none;color:var(--ink);cursor:pointer;transition:background-color .18s,border-color .18s,transform .18s}
button:hover{border-color:var(--soft);background:var(--well)}button:active{transform:scale(.98)}
.main{background:var(--tone);border-color:var(--tone);color:#fff}.main:hover{background:color-mix(in oklch,var(--tone),black 18%);border-color:transparent}
.quiet{border-color:transparent;text-decoration:underline;text-underline-offset:.25em;text-decoration-thickness:1px;margin-top:.25rem}
small{display:block;margin-top:-.75rem;font-size:.875rem;color:var(--soft);text-align:center;text-wrap:pretty}
:focus-visible{outline:3px solid var(--ink);outline-offset:3px}
ul{list-style:none;padding:.5rem}li+li{border-top:1px solid var(--line)}
li a{display:block;padding:1rem;color:inherit;text-decoration:none;border-radius:.75rem}li a:hover{background:var(--well)}
li b{display:block;font-size:1.125rem;overflow-wrap:anywhere}li span{color:var(--soft)}
.draw{stroke-dasharray:1;animation:draw .55s cubic-bezier(.16,1,.3,1) .15s backwards}
@keyframes draw{from{stroke-dashoffset:1}}
@media(min-width:56rem){body.request,body.list{grid-template-columns:1fr minmax(0,28rem);align-items:center;gap:5rem}h1{font-size:3rem}svg{width:4.5rem;height:4.5rem}}
@media(prefers-reduced-motion:reduce){@view-transition{navigation:none}*{animation:none!important;transition:none!important}}
`;

const escape = text => String(text).replace(/[&<>"']/g, c => `&#${c.charCodeAt(0)};`);

function document(lang, tone, icon, title, hint, slip = '', layout = '') {
  return `<!doctype html><html lang="${lang}" class="${tone}"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>${TEXTS[lang].title}</title><style>${STYLE}</style><body class="${layout}">
<header><svg viewBox="0 0 48 48" aria-hidden="true">${ICONS[icon]}</svg><h1>${title}</h1>${hint ? `<p>${hint}</p>` : ''}</header>${slip}`;
}

export const languageOf = req => (/^de\b/i.test(req.headers['accept-language'] ?? '') ? 'de' : 'en');

/** Pages without a decision: approved, refused, none, gone, failed. */
export function messagePage(lang, message) {
  const known = message === 'approved' || message === 'refused';
  return document(lang, known ? message : 'idle', known ? message : 'idle', TEXTS[lang][message], TEXTS[lang][`${message}Hint`]);
}

export function listPage(lang, waiting) {
  const t = TEXTS[lang];
  if (!waiting.length) return messagePage(lang, 'none');
  const items = waiting.map(([id, r]) => `<li><a href="/${id}"><b>${escape(r.name)}</b><span>${t.asks} ${t[r.what[0]]}</span></a>`);
  return document(lang, 'idle', 'idle', t.waiting, '', `<main class="slip"><ul>${items.join('')}</ul></main>`, 'list');
}

export function requestPage(lang, { name, what: [kind, detail], reads, reason }) {
  const t = TEXTS[lang];
  const icon = reads ? 'read' : kind === 'delete' ? 'delete' : 'write';
  return document(lang, reads ? 'look' : 'change', icon, `${t.asks} ${t[kind]}`, t.note[kind], `<main class="slip">
<dl><dt>${t.app}<dd class="app">${escape(name)}${t.detail[kind] ? `<dt>${t.detail[kind]}<dd><pre tabindex="0">${escape(detail)}</pre>` : ''}
<dt>${t.reason}<dd>${escape(reason)}</dl>
<form method="post"><button class="main" name="decision" value="once">${t[`${kind}_once`] ?? t.once}</button>
<button name="decision" value="deny">${t.deny}</button>
${reads ? `<button class="quiet" name="decision" value="window">${t.quarter}</button><small>${t.quarterHint}</small>` : ''}</form></main>`, 'request');
}
