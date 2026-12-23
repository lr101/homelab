// The page on which the user approves what an agent wants to do with live data. No external files.
// Light or dark follows the browser. The accent is muted blue for reading, red for changing or deleting, green when approved.

import crypto from 'node:crypto';

const TEXTS = {
  en: {
    app: 'App', reason: 'Reason', access: 'Access', deny: 'Refuse',
    page: { ask: 'Read page?', allow: 'Read for 1 hour', access: [] },
    all: { ask: 'Read everything?', allow: 'Read everything for 1 hour', access: ['All pages', 'Database', 'Logs'] },
    write: { ask: 'Change data?', allow: 'Change', access: ['Database', 'Backed up first'] },
    restore: { ask: 'Replace data?', allow: 'Replace', access: ['All data', 'Backed up first'], from: 'With backup from' },
    delete: { ask: 'Delete app?', allow: 'Delete', access: ['App and all data', 'Last backup is kept'] },
    approved: 'Approved', approvedHint: 'Your agent continues.', refused: 'Refused',
    waiting: 'Waiting for you', none: 'Nothing to approve',
    gone: 'No longer valid', goneHint: 'Your agent can ask again.', failed: 'That did not work', failedHint: 'Open the link again.',
  },
  de: {
    app: 'App', reason: 'Grund', access: 'Zugriff', deny: 'Ablehnen',
    page: { ask: 'Seite lesen?', allow: '1 Stunde lesen', access: [] },
    all: { ask: 'Alles lesen?', allow: '1 Stunde alles lesen', access: ['Alle Seiten', 'Datenbank', 'Protokolle'] },
    write: { ask: 'Daten ändern?', allow: 'Ändern', access: ['Datenbank', 'Wird vorher gesichert'] },
    restore: { ask: 'Daten ersetzen?', allow: 'Ersetzen', access: ['Alle Daten', 'Wird vorher gesichert'], from: 'Durch Sicherung vom' },
    delete: { ask: 'App löschen?', allow: 'Löschen', access: ['App und alle Daten', 'Letzte Sicherung bleibt'] },
    approved: 'Freigegeben', approvedHint: 'Dein Agent macht weiter.', refused: 'Abgelehnt',
    waiting: 'Wartet auf dich', none: 'Nichts freizugeben',
    gone: 'Nicht mehr gültig', goneHint: 'Dein Agent kann neu fragen.', failed: 'Das hat nicht geklappt', failedHint: 'Öffne den Link noch einmal.',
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
h1{overflow-wrap:anywhere;font-size:1.375rem;line-height:1.3;font-weight:600;letter-spacing:-.01em;text-wrap:balance}
header p{margin-top:.375rem;color:var(--soft)}
dl,.links{margin-top:1.25rem;padding-top:1.25rem;border-top:1px solid var(--line)}
dt{font-size:.875rem;color:var(--soft)}
dd{overflow-wrap:anywhere}dd+dt{margin-top:1rem}
dd ul{padding-left:1.125rem}dd li{margin-top:.25rem}dd li::marker{color:var(--soft)}
.app{font-weight:600}code{font:.9375rem ui-monospace,monospace}
form{margin-top:1.5rem;display:grid;gap:.625rem}
button{font:inherit;font-weight:550;min-height:2.875rem;padding:.5rem 1rem;border-radius:.625rem;border:1px solid var(--line);background:none;color:var(--ink);cursor:pointer;transition:background-color .15s}
button:disabled{opacity:.6;cursor:default}
button:hover{background:var(--well)}
.main{background:var(--fill);border-color:transparent;color:#fff}.main:hover{background:color-mix(in oklch,var(--fill),black 15%)}
:focus-visible{outline:2px solid var(--tone);outline-offset:2px}
.links{list-style:none;padding:.5rem 0 0}.links li+li{border-top:1px solid var(--line)}
li a{display:block;margin:0 -.75rem;padding:.75rem;color:inherit;text-decoration:none;border-radius:.5rem}li a:hover{background:var(--well)}
li b{display:block;font-weight:600;overflow-wrap:anywhere}li span{display:block;color:var(--soft)}
@media(prefers-reduced-motion:reduce){@view-transition{navigation:none}*{transition:none!important}}
`;

// Shows the answer in place instead of as another page, so that going back leads to where the user came from.
const SCRIPT = `
document.addEventListener('submit', async event => {
  event.preventDefault();
  const body = new URLSearchParams({ decision: event.submitter.value });
  for (const button of document.querySelectorAll('button')) button.disabled = true;
  try {
    const answer = await fetch(location.href, { method: 'POST', body });
    if (!answer.headers.get('content-type')?.startsWith('text/html')) throw new Error();
    const page = new DOMParser().parseFromString(await answer.text(), 'text/html');
    document.documentElement.replaceWith(page.documentElement);
  } catch { location.reload(); }
});
document.addEventListener('click', event => {
  const link = event.target.closest('a');
  if (link) { event.preventDefault(); location.replace(link.href); }
});
`;

export const CONTENT_POLICY = `default-src 'none'; style-src 'unsafe-inline'; script-src 'sha256-${
  crypto.createHash('sha256').update(SCRIPT).digest('base64')}'; connect-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'`;

const escape = text => String(text).replace(/[&<>"']/g, c => `&#${c.charCodeAt(0)};`);

function document(lang, tone, icon, title, hint, content = '') {
  return `<!doctype html><html lang="${lang}" class="${tone}"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>${title}</title><style>${STYLE}</style><body><main class="card">
<header><svg viewBox="0 0 48 48" aria-hidden="true">${ICONS[icon]}</svg><h1>${title}</h1>${hint ? `<p>${hint}</p>` : ''}</header>${content}</main><script>${SCRIPT}</script>`;
}

export const languageOf = req => (/^de\b/i.test(req.headers['accept-language'] ?? '') ? 'de' : 'en');

/** Pages without a decision: approved, refused, none, gone, failed. */
export function messagePage(lang, message) {
  const known = message === 'approved' || message === 'refused';
  return document(lang, known ? message : 'idle', known ? message : 'idle', TEXTS[lang][message], TEXTS[lang][`${message}Hint`] ?? '');
}

export function listPage(lang, waiting) {
  const t = TEXTS[lang];
  if (!waiting.length) return messagePage(lang, 'none');
  const items = waiting.map(([id, { name, what: [kind], reason }]) =>
    `<li><a href="/${id}"><b>${t[kind].ask}</b>${escape(name)}<span>${escape(reason)}</span></a>`);
  return document(lang, 'idle', 'idle', t.waiting, '', `<ul class="links">${items.join('')}</ul>`);
}

/** 2026-12-22T18-00-43-440Z_before-sql -> 22.12.2026, 19:00:43 */
function backupTime(lang, id) {
  const time = new Date(id.replace(/^(.{10}T..)-(..)-(..)-(...Z).*$/, '$1:$2:$3.$4'));
  return Number.isNaN(time.getTime()) ? id : time.toLocaleString(lang === 'de' ? 'de-DE' : 'en-GB', { dateStyle: 'medium', timeStyle: 'medium', timeZone: 'Europe/Berlin' });
}

/** The list names everything that the button allows. SQL is not shown: the reason has to say what changes. */
export function requestPage(lang, { name, what: [kind, detail], reads, reason }) {
  const t = TEXTS[lang];
  const { ask, allow, from } = t[kind];
  const access = [...t[kind].access];
  if (kind === 'page') access.push(`<code>${escape(detail)}</code>`);
  if (kind === 'restore') access.splice(1, 0, `${from} ${escape(backupTime(lang, detail))}`);
  const icon = reads ? 'read' : kind === 'delete' ? 'delete' : 'write';
  return document(lang, reads ? 'look' : 'change', icon, ask, '', `
<dl><dt>${t.app}<dd class="app">${escape(name)}<dt>${t.reason}<dd>${escape(reason)}<dt>${t.access}<dd><ul><li>${access.join('<li>')}</ul></dl>
<form method="post"><button class="main" name="decision" value="allow">${allow}</button>
<button name="decision" value="deny">${t.deny}</button></form>`);
}
