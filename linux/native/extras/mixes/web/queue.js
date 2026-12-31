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
