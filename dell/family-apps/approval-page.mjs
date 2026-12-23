// The page on which the user approves what an agent wants to do with live data. No scripts, no external files.
// Light or dark follows the browser. The accent is muted blue for reading, red for changing or deleting, green when approved.

const TEXTS = {
  en: {
    title: 'Approve access', asks: 'Your agent wants to', app: 'App', reason: 'Its reason',
    logs: 'read what the app logged', page: 'open and read this page', read: 'read from the database',
    write: 'change the database', restore: 'replace all current data with a backup', delete: 'delete the app and its data',
    detail: { page: 'Page', read: 'Query', write: 'Command', restore: 'Backup' },
    note: { write: 'A backup is made first.', restore: 'The current data is backed up first.', delete: 'A last backup is kept on the server.' },
    once: 'Allow only this, once', write_once: 'Allow this change', restore_once: 'Allow replacing', delete_once: 'Allow deleting', deny: 'Refuse',
    hour: 'Allow reading for 1 hour',
    hourHint: 'Covers every page, database queries and the logs of this app. Opening a page can also trigger actions.',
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
    once: 'Nur das, einmal erlauben', write_once: 'Änderung erlauben', restore_once: 'Ersetzen erlauben', delete_once: 'Löschen erlauben', deny: 'Ablehnen',
    hour: 'Lesen für 1 Stunde erlauben',
    hourHint: 'Gilt für alle Seiten, Datenbankabfragen und die Protokolle dieser App. Das Öffnen einer Seite kann auch etwas auslösen.',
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
  approved: '<path d="m9 26 10 10 20-23"/>',
  refused: '<path d="m13 13 22 22M35 13 13 35"/>',
  idle: '<circle cx="24" cy="24" r="17"/><path d="M24 14v10l6 5"/>',
};

const STYLE = `
@view-transition{navigation:auto}
:root{color-scheme:light dark;
--page:light-dark(oklch(.967 .003 260),oklch(.19 .006 260));--card:light-dark(#fff,oklch(.232 .007 260));--well:light-dark(oklch(.967 .003 260),oklch(.275 .008 260));
--line:light-dark(oklch(.905 .005 260),oklch(.33 .009 260));--ink:light-dark(oklch(.28 .012 260),oklch(.92 .004 260));--soft:light-dark(oklch(.5 .014 260),oklch(.71 .01 260));
--tone:light-dark(oklch(.47 .055 255),oklch(.77 .045 255));--tint:light-dark(oklch(.95 .014 255),oklch(.3 .022 255));--fill:light-dark(oklch(.47 .055 255),oklch(.43 .05 255))}
.change{--tone:light-dark(oklch(.48 .085 30),oklch(.79 .06 30));--tint:light-dark(oklch(.952 .016 30),oklch(.3 .026 30));--fill:light-dark(oklch(.48 .085 30),oklch(.43 .07 30))}
.approved{--tone:light-dark(oklch(.47 .06 160),oklch(.79 .055 160));--tint:light-dark(oklch(.952 .018 160),oklch(.3 .024 160))}
.refused,.idle{--tone:var(--soft);--tint:var(--well)}
*{box-sizing:border-box;margin:0}
html{background:var(--page);-webkit-text-size-adjust:100%}
body{min-height:100dvh;font:1rem/1.5 system-ui,sans-serif;color:var(--ink);display:grid;align-content:center;max-width:30rem;margin:auto;padding:1.5rem 1rem}
.card{background:var(--card);border:1px solid var(--line);border-radius:1rem;padding:1.5rem;min-width:0}
svg{display:block;width:2.75rem;height:2.75rem;padding:.625rem;border-radius:.75rem;background:var(--tint);color:var(--tone);fill:none;stroke:currentColor;stroke-width:4;stroke-linecap:round;stroke-linejoin:round;margin-bottom:1rem}
h1{font-size:1.375rem;line-height:1.3;font-weight:600;letter-spacing:-.01em;text-wrap:balance}
header p{margin-top:.375rem;color:var(--soft)}
dl,ul{margin-top:1.25rem;padding-top:1.25rem;border-top:1px solid var(--line)}
dt{font-size:.875rem;color:var(--soft)}
dd{overflow-wrap:anywhere}dd+dt{margin-top:1rem}
.app{font-weight:600}
pre{font:.875rem/1.55 ui-monospace,monospace;white-space:pre-wrap;overflow-wrap:anywhere;background:var(--well);border-radius:.5rem;padding:.625rem .75rem;margin-top:.25rem;max-height:40vh;overflow:auto}
form{margin-top:1.5rem;display:grid;gap:.625rem}
button{font:inherit;font-weight:550;min-height:2.875rem;padding:.5rem 1rem;border-radius:.625rem;border:1px solid var(--line);background:none;color:var(--ink);cursor:pointer;transition:background-color .15s}
button:hover{background:var(--well)}
.main{background:var(--fill);border-color:transparent;color:#fff}.main:hover{background:color-mix(in oklch,var(--fill),black 15%)}
small{font-size:.875rem;color:var(--soft);text-wrap:pretty;margin-bottom:.375rem}
:focus-visible{outline:2px solid var(--tone);outline-offset:2px}
ul{list-style:none;padding:.5rem 0 0}li+li{border-top:1px solid var(--line)}
li a{display:block;margin:0 -.75rem;padding:.75rem;color:inherit;text-decoration:none;border-radius:.5rem}li a:hover{background:var(--well)}
li b{display:block;font-weight:600;overflow-wrap:anywhere}li span{color:var(--soft)}
@media(prefers-reduced-motion:reduce){@view-transition{navigation:none}*{transition:none!important}}
`;

const escape = text => String(text).replace(/[&<>"']/g, c => `&#${c.charCodeAt(0)};`);

function document(lang, tone, icon, title, hint, content = '') {
  return `<!doctype html><html lang="${lang}" class="${tone}"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>${TEXTS[lang].title}</title><style>${STYLE}</style><body><main class="card">
<header><svg viewBox="0 0 48 48" aria-hidden="true">${ICONS[icon]}</svg><h1>${title}</h1>${hint ? `<p>${hint}</p>` : ''}</header>${content}</main>`;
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
  return document(lang, 'idle', 'idle', t.waiting, '', `<ul>${items.join('')}</ul>`);
}

export function requestPage(lang, { name, what: [kind, detail], reads, reason }) {
  const t = TEXTS[lang];
  const icon = reads ? 'read' : kind === 'delete' ? 'delete' : 'write';
  return document(lang, reads ? 'look' : 'change', icon, `${t.asks} ${t[kind]}`, t.note[kind], `
<dl><dt>${t.app}<dd class="app">${escape(name)}${t.detail[kind] ? `<dt>${t.detail[kind]}<dd><pre tabindex="0">${escape(detail)}</pre>` : ''}
<dt>${t.reason}<dd>${escape(reason)}</dl>
<form method="post">${reads ? `<button class="main" name="decision" value="window">${t.hour}</button><small>${t.hourHint}</small>` : ''}
<button${reads ? '' : ' class="main"'} name="decision" value="once">${t[`${kind}_once`] ?? t.once}</button>
<button name="decision" value="deny">${t.deny}</button></form>`);
}
