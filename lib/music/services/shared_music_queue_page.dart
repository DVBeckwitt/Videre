const sharedMusicQueueAssets = {
  '/': (mimeType: 'text/html; charset=utf-8', body: _page),
  '/queue.js': (mimeType: 'text/javascript; charset=utf-8', body: _script),
  '/queue.css': (mimeType: 'text/css; charset=utf-8', body: _style),
};

const _page = '''
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Videre shared queue</title>
  <link rel="stylesheet" href="/queue.css">
  <script src="/queue.js" defer></script>
</head>
<body>
  <main>
    <h1>Videre shared queue</h1>
    <form id="join">
      <label for="code">Invitation code</label>
      <div><input id="code" required maxlength="32" autocomplete="off"
        autocapitalize="off" spellcheck="false">
      <button>Join queue</button></div>
    </form>
    <form id="search" hidden>
      <label for="query">Find a song</label>
      <div><input id="query" type="search" required minlength="2"
        maxlength="100" placeholder="Song or artist">
      <button>Search</button></div>
    </form>
    <p id="status" role="status"></p>
    <ul id="results"></ul>
  </main>
</body>
</html>
''';

const _style = '''
:root { color-scheme: light dark; font: 1rem system-ui, sans-serif; }
body { margin: 0; }
main { max-width: 35rem; margin: 2rem auto; padding: 0 1rem; }
h1 { font-size: 1.55rem; margin: 0 0 1.25rem; }
form > div, li { display: flex; gap: .65rem; align-items: center; }
label { display: block; margin-bottom: .35rem; }
input, button { font: inherit; min-height: 44px; box-sizing: border-box;
  border: 1px solid; border-radius: .45rem; padding: .45rem .65rem; }
input { flex: 1; min-width: 0; }
button { cursor: pointer; }
ul { list-style: none; padding: 0; }
li { padding: .7rem 0; border-top: 1px solid GrayText; }
li span { flex: 1; overflow-wrap: anywhere; }
li small { display: block; }
''';

const _script = '''
'use strict';
const join = document.getElementById('join');
const search = document.getElementById('search');
const code = document.getElementById('code');
const query = document.getElementById('query');
const status = document.getElementById('status');
const results = document.getElementById('results');
let key = sessionStorage.getItem('guest');
let pending = JSON.parse(sessionStorage.getItem('pending') || 'null');

function entered() {
  join.hidden = true;
  search.hidden = false;
}

async function post(path, data) {
  const headers = {'Content-Type': 'application/json'};
  if (key) headers['X-Queue-Guest'] = key;
  const response = await fetch(path, {
    method: 'POST', headers, body: JSON.stringify(data)
  });
  if (response.ok) return response.json();
  if (response.status === 401 || response.status === 410) {
    key = null;
    pending = null;
    sessionStorage.removeItem('guest');
    sessionStorage.removeItem('pending');
    search.hidden = true;
    join.hidden = false;
    results.replaceChildren();
    throw new Error('This guest session or invitation has ended.');
  }
  if (response.status === 429) {
    throw new Error('The queue is busy. Try again in a few seconds.');
  }
  if (response.status === 403) throw new Error('Check the invitation code.');
  if (response.status === 404 || response.status === 422) {
    pending = null;
    sessionStorage.removeItem('pending');
    throw new Error('This song is unavailable. Try another result.');
  }
  throw new Error('The host did not confirm the request. Try again.');
}

async function connect() {
  const button = join.querySelector('button');
  button.disabled = true;
  try {
    const reply = await post('/join', {code: code.value.trim()});
    key = reply.key;
    sessionStorage.setItem('guest', key);
    status.textContent = 'Joined. Find a song to add.';
    code.value = '';
    entered();
  } catch (error) {
    status.textContent = error.message;
  } finally {
    button.disabled = false;
  }
}

function render(rows) {
  results.replaceChildren();
  for (const row of rows) {
    const item = document.createElement('li');
    const label = document.createElement('span');
    label.textContent = row.title;
    const artist = document.createElement('small');
    artist.textContent = row.artist;
    label.append(artist);
    const button = document.createElement('button');
    button.textContent = pending?.candidate === row.candidate ? 'Retry add' : 'Add';
    button.setAttribute('aria-label', button.textContent + ' ' + row.title);
    button.onclick = () => add(row, button);
    item.append(label, button);
    results.append(item);
  }
}

async function add(row, button) {
  if (pending && pending.candidate !== row.candidate) {
    status.textContent = 'Retry the previous addition first.';
    return;
  }
  if (!pending) {
    const random = crypto.getRandomValues(new Uint8Array(16));
    const requestId = Array.from(random, (byte) =>
      byte.toString(16).padStart(2, '0')).join('');
    pending = {...row, requestId};
    sessionStorage.setItem('pending', JSON.stringify(pending));
  }
  button.disabled = true;
  try {
    await post('/add', {candidate: pending.candidate, requestId: pending.requestId});
    pending = null;
    sessionStorage.removeItem('pending');
    status.textContent = 'Added ' + row.title + ' to the queue.';
  } catch (error) {
    status.textContent = error.message;
  } finally {
    button.disabled = false;
    button.textContent = pending ? 'Retry add' : 'Add';
    button.setAttribute('aria-label', button.textContent + ' ' + row.title);
  }
}

join.addEventListener('submit', (event) => {
  event.preventDefault();
  connect();
});

search.addEventListener('submit', async (event) => {
  event.preventDefault();
  if (pending) {
    status.textContent = 'Retry the previous addition first.';
    return;
  }
  const button = search.querySelector('button');
  button.disabled = true;
  status.textContent = 'Searching…';
  try {
    const reply = await post('/search', {query: query.value.trim()});
    render(reply.results);
    status.textContent = reply.results.length ? '' : 'No songs found.';
  } catch (error) {
    status.textContent = error.message;
  } finally {
    button.disabled = false;
  }
});

const invitation = location.hash.slice(1);
if (invitation) history.replaceState(null, '', '/');
if (key) {
  entered();
  if (pending) render([pending]);
} else if (invitation) {
  code.value = invitation;
  connect();
}
''';
