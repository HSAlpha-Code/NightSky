const byId = id => document.getElementById(id);
const login = byId('login');
const list = byId('list');
const search = byId('search');
const status = byId('status');
const filters = byId('filters');
const notice = byId('notice');
let reports = [];
let cursor;
let filter = 'all';
let busy = false;
let expiry;

function signedOut() {
  clearTimeout(expiry);
  reports = [];
  cursor = null;
  list.replaceChildren();
  search.value = '';
  status.value = 'all';
  filter = 'all';
  byId('inbox').hidden = byId('logout').hidden = true;
  byId('welcome').hidden = false;
  login.reset();
}

async function api(path, method = 'GET', body) {
  const response = await fetch('/api/' + path, {
    method, cache: 'no-store',
    headers: body ? { 'Content-Type': 'application/json' } : {},
    body: JSON.stringify(body),
  });
  if (response.status === 401) {
    signedOut();
    if (method === 'POST') throw new Error('Check your username and password.');
    return null;
  }
  if (response.status === 429) throw new Error('Too many requests. Try again in five minutes.');
  if (!response.ok) throw new Error('Couldn’t complete this request. Please refresh and try again.');
  return response.json();
}

async function run(action) {
  if (busy) return;
  busy = true;
  notice.textContent = '';
  document.querySelectorAll('button').forEach(button => button.disabled = true);
  try {
    await action();
  } catch (error) {
    notice.textContent = error instanceof TypeError ? 'Check your connection and try again.' : error.message;
    notice.scrollIntoView({ block: 'nearest' });
  } finally {
    busy = false;
    document.querySelectorAll('button').forEach(button => button.disabled = false);
  }
}

function element(tag, text) {
  const node = document.createElement(tag);
  node.textContent = text;
  return node;
}

function card(report) {
  const article = element('article');
  const meta = element('div');
  meta.className = 'meta';
  const kind = element('strong', report.kind === 'bug' ? 'Bug report' : 'Feedback');
  kind.className = report.kind;
  meta.append(kind, report.resolved ? 'Resolved' : 'Open');
  if (report.rating) meta.append(element('span', '★ ' + report.rating + '/5'));
  const date = new Date(report.created);
  const time = element('time', date.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }));
  time.dateTime = date.toISOString();
  meta.append(time);

  const actions = element('footer');
  const toggle = element('button', report.resolved ? 'Reopen' : 'Mark resolved');
  toggle.onclick = () => run(async () => {
    const resolved = !report.resolved;
    if (await api('reports', 'PATCH', { id: report.id, resolved })) {
      report.resolved = resolved;
      render();
    }
  });
  const remove = element('button', 'Delete');
  remove.className = 'delete';
  remove.onclick = () => run(async () => {
    if (!confirm('Permanently delete this report?')) return;
    if (await api('reports', 'DELETE', { id: report.id })) {
      reports = reports.filter(item => item.id !== report.id);
      render();
    }
  });
  actions.append(toggle, remove);
  const message = element('p', report.message);
  message.dir = 'auto';
  article.append(meta, message, actions);
  return article;
}

function render() {
  const query = search.value.trim().toLowerCase();
  const matches = reports.filter(report =>
    (filter === 'all' || report.kind === filter) &&
    (status.value === 'all' || report.resolved === (status.value === 'resolved')) &&
    report.message.toLowerCase().includes(query));
  for (const button of filters.children) {
    button.setAttribute('aria-pressed', String(button.dataset.filter === filter));
  }
  byId('summary').textContent = matches.length + ' shown · ' + reports.length + ' loaded · ' +
    reports.filter(report => !report.resolved).length + ' open';
  list.replaceChildren(...matches.map(card));
  const empty = byId('empty');
  empty.hidden = Boolean(matches.length);
  empty.querySelector('h2').textContent = reports.length || cursor ? 'No matches' : 'No reports yet';
  empty.querySelector('p').textContent = cursor ? 'Try loading older reports.' :
    reports.length ? 'Try changing your search or filters.' : 'New submissions will appear here.';
  byId('more').hidden = !cursor;
}

async function load(append = false) {
  const result = await api('reports' + (append ? '?cursor=' + encodeURIComponent(cursor) : ''));
  if (!result) return;
  reports = append ? reports.concat(result.reports) : result.reports;
  cursor = result.cursor;
  byId('welcome').hidden = true;
  byId('inbox').hidden = byId('logout').hidden = false;
  clearTimeout(expiry);
  expiry = setTimeout(signedOut, Math.max(0, result.expires - Date.now()));
  render();
}

login.onsubmit = event => {
  event.preventDefault();
  run(async () => {
    const credentials = Object.fromEntries(new FormData(login));
    byId('password').value = '';
    await api('session', 'POST', credentials);
    await load();
  });
};
byId('logout').onclick = () => run(async () => {
  await api('session', 'DELETE');
  signedOut();
});
byId('refresh').onclick = () => run(() => load());
byId('more').onclick = () => run(() => load(true));
search.oninput = status.onchange = render;
filters.onclick = event => {
  if (event.target.dataset.filter) {
    filter = event.target.dataset.filter;
    render();
  }
};
window.addEventListener('pagehide', signedOut);
window.addEventListener('pageshow', event => {
  if (event.persisted) run(() => load());
});
run(() => load());
