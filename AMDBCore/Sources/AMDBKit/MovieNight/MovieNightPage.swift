import Foundation

/// The guests' page: one file, no other scripts or styles. Everything that came from a person or a file name goes in
/// as text, never as HTML. Posters come from TMDB, as everywhere in the app.
enum MovieNightPage {
    private static let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")

    static var policy: String {
        "default-src 'none'; img-src https://image.tmdb.org; script-src 'nonce-\(nonce)'; style-src 'nonce-\(nonce)'; "
            + "connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    }

    static let html = template.replacingOccurrences(of: "NONCE", with: nonce)

    private static let template = #"""
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#030b0a">
<meta name="format-detection" content="telephone=no">
<title>Movie Night</title>
<style nonce="NONCE">
:root { color-scheme: dark; }
* { box-sizing: border-box; margin: 0; }
html, body { height: 100%; }
body { background: #030b0a; color: #fff6e4; font: 17px/1.4 -apple-system, system-ui, Roboto, sans-serif; -webkit-text-size-adjust: 100%;
  overscroll-behavior: none; }
main { height: 100dvh; max-width: 480px; margin: 0 auto; display: flex; flex-direction: column;
  padding: max(20px, env(safe-area-inset-top)) 20px max(20px, env(safe-area-inset-bottom)); }
section { flex: 1; min-height: 0; display: flex; flex-direction: column; gap: 16px; }
[hidden] { display: none !important; }
.center { justify-content: center; text-align: center; align-items: center; }
h1 { font-size: 34px; line-height: 1.15; font-weight: 700; text-wrap: balance; }
h2 { font-size: 24px; line-height: 1.2; font-weight: 700; text-wrap: balance; }
p { color: #b3bcb7; text-wrap: pretty; }
label { display: block; text-align: left; font-size: 15px; color: #b3bcb7; }
form { display: grid; gap: 16px; width: 100%; }
input { display: block; width: 100%; margin-top: 6px; min-height: 52px; padding: 0 16px; font: inherit; font-size: 20px; color: #fff;
  background: #0d2422; border: 1px solid #2c4a46; border-radius: 14px; }
#code { letter-spacing: .3em; font-variant-numeric: tabular-nums; }
button { font: inherit; font-weight: 600; color: #032926; background: #e8a147; border: 0; border-radius: 999px; min-height: 56px; padding: 0 28px;
  touch-action: manipulation; cursor: pointer; }
button:active { opacity: .75; }
button:focus-visible, input:focus-visible { outline: 3px solid #fff6e4; outline-offset: 2px; }
#problem { color: #ff9d94; min-height: 1.4em; }
#deck { flex: 1; min-height: 0; position: relative; touch-action: pan-y; }
.card { position: absolute; inset: 0; display: flex; flex-direction: column; gap: 14px; will-change: transform; }
.art { flex: 1; min-height: 0; display: grid; place-items: center; border-radius: 20px; overflow: hidden; background: #0d2422; padding: 0; }
.art img { width: 100%; height: 100%; object-fit: contain; -webkit-user-drag: none; user-select: none; }
.art span { padding: 24px; font-size: 28px; font-weight: 700; text-align: center; }
.facts { color: #b3bcb7; font-variant-numeric: tabular-nums; }
.row { display: flex; gap: 14px; }
.row button { flex: 1; }
#pass { background: #14322f; color: #fff6e4; }
#count { font-size: 15px; font-variant-numeric: tabular-nums; }
.poster { width: min(56vw, 240px); aspect-ratio: 2/3; border-radius: 16px; object-fit: cover; background: #0d2422; }
ol { list-style: none; padding: 0; width: 100%; display: grid; gap: 12px; text-align: left; }
li { display: flex; gap: 14px; align-items: center; background: #0a1d1b; border-radius: 16px; padding: 10px; }
li img { width: 56px; aspect-ratio: 2/3; border-radius: 8px; object-fit: cover; background: #14322f; }
li b { display: block; }
#offline { position: fixed; inset: auto 20px max(20px, env(safe-area-inset-bottom)); max-width: 440px; margin: 0 auto; padding: 14px 18px;
  border-radius: 14px; background: #3a2a10; color: #ffdf9e; text-align: center; }
@media (prefers-reduced-motion: no-preference) { .card.go { transition: transform .22s ease-in, opacity .22s ease-in; }
  .card.back { transition: transform .2s ease-out; } }
@media (max-height: 520px) { h1 { font-size: 26px; } .card { flex-direction: row; } .card > div:last-child { flex: 1; } }
</style>
</head>
<body>
<main>
  <section id="join" class="center" hidden>
    <h1>Movie Night</h1>
    <p>Like the movies you'd watch tonight. The first one everybody likes starts on the TV.</p>
    <form id="form">
      <label>Your name <input id="name" maxlength="20" autocomplete="given-name" autocapitalize="words" required></label>
      <label id="codeBox">Code on the TV <input id="code" inputmode="numeric" pattern="[0-9]{4}" maxlength="4" autocomplete="off" required></label>
      <button>Join</button>
      <p id="problem" role="alert"></p>
    </form>
  </section>
  <section id="lobby" class="center" hidden>
    <h1 id="hello"></h1>
    <p id="who"></p>
    <p>Voting starts when someone presses Start on the TV.</p>
  </section>
  <section id="vote" hidden>
    <p id="count"></p>
    <div id="deck" aria-live="polite"></div>
    <div class="row"><button id="pass">Pass</button><button id="like">I'd watch it</button></div>
  </section>
  <section id="wait" class="center" hidden>
    <h1>All done</h1>
    <p>Waiting for the others to finish.</p>
  </section>
  <section id="match" class="center" hidden>
    <h1 id="matchTitle"></h1>
    <img id="matchPoster" class="poster" alt="">
    <h2 id="matchName"></h2>
  </section>
  <section id="results" class="center" hidden>
    <h1 id="resultsTitle"></h1>
    <p id="resultsText"></p>
    <ol id="top"></ol>
  </section>
</main>
<div id="offline" role="status" hidden>Can't reach the TV. Is Movie Night still open there, and is this phone on the same Wi-Fi?</div>
<script nonce="NONCE">
'use strict';
const $ = id => document.getElementById(id);
const store = { get: k => { try { return localStorage.getItem(k); } catch { return null; } },
                set: (k, v) => { try { v === null ? localStorage.removeItem(k) : localStorage.setItem(k, v); } catch {} } };
let guest = store.get('guest'), state = null, shown = null, voted = new Set(), round = 0, unsent = [], failures = 0, timer = null, busy = false;
function readLink() {
  const linked = /^#(\d{4})$/.exec(location.hash);
  if (!linked) return;
  $('code').value = linked[1]; $('codeBox').hidden = true; $('problem').textContent = '';
}
readLink();
// The code scanned again (another Movie Night) with this page still open: only the part after the # changes.
addEventListener('hashchange', () => { readLink(); poll(); });
$('name').value = store.get('name') || '';

function show(id) { for (const s of document.querySelectorAll('section')) s.hidden = s.id !== id; }
const poster = (path, size) => /^\/[\w.-]+$/.test(path || '') ? 'https://image.tmdb.org/t/p/' + size + path : null;
function facts(m) {
  const parts = [];
  if (m.year) parts.push(m.year);
  if (m.minutes) parts.push(m.minutes >= 60 ? Math.floor(m.minutes / 60) + 'h ' + (m.minutes % 60) + 'm' : m.minutes + 'm');
  if (m.rating) parts.push('★ ' + m.rating.toFixed(1));
  return parts.join('  ·  ');
}
async function call(path, body) {
  const options = { headers: guest ? { 'X-Guest': guest } : {}, cache: 'no-store', signal: AbortSignal.timeout ? AbortSignal.timeout(6000) : undefined };
  if (body) { options.method = 'POST'; options.body = JSON.stringify(body); options.headers['Content-Type'] = 'application/json'; }
  return fetch(path, options);
}

$('form').addEventListener('submit', async event => {
  event.preventDefault();
  $('problem').textContent = '';
  try {
    guest = null;
    const answer = await call('/join', { name: $('name').value, code: $('code').value.trim() });
    const data = await answer.json();
    if (!answer.ok) {
      $('problem').textContent = data.problem || 'Try again.';
      if (answer.status === 403) { $('codeBox').hidden = false; $('code').value = ''; $('code').focus(); }
      return;
    }
    guest = data.guest;
    store.set('guest', guest); store.set('name', $('name').value);
    document.activeElement.blur();
    poll();
  } catch { $('problem').textContent = "Can't reach the TV. Is this phone on the same Wi-Fi?"; }
});

async function poll() {
  clearTimeout(timer);
  if (!guest || busy) return;
  busy = true;
  try {
    // Votes the TV didn't get go first, in order.
    while (unsent.length) {
      const answer = await call('/vote', unsent[0]);
      if (answer.status === 401) { leave(); return; }
      unsent.shift();
    }
    const answer = await call('/state');
    if (answer.status === 401) { leave(); return; }
    state = await answer.json();
    failures = 0;
    render();
  } catch { failures++; }
  finally { busy = false; }
  // The TV has started the movie and closed the page: nothing is wrong.
  const over = state && state.phase === 'playing';
  $('offline').hidden = over || failures < 3;
  if (guest && !(over && failures)) timer = setTimeout(poll, unsent.length && !failures ? 0 : 1500);
}
function leave() { guest = null; state = null; unsent = []; store.set('guest', null); $('offline').hidden = true; show('join'); }
document.addEventListener('visibilitychange', () => { if (!document.hidden) poll(); });

function render() {
  if (state.round !== round) { round = state.round; voted = new Set(); shown = null; }
  for (const id of state.voted) voted.add(id);
  if (state.phase !== 'voting') shown = null;
  if (state.phase === 'lobby') {
    $('hello').textContent = "You're in, " + state.me;
    const others = state.people.filter(n => n !== state.me);
    $('who').textContent = others.length ? 'Here with ' + (others.length > 1 ? others.slice(0, -1).join(', ') + ' and ' : '') + others.at(-1) + '.' : "You're the first one here.";
    show('lobby');
  } else if (state.phase === 'voting') {
    next();
  } else if (state.phase === 'results') {
    const top = state.top;
    $('resultsTitle').textContent = top.length ? 'No match, but close' : 'Nobody liked anything';
    $('resultsText').textContent = top.length ? 'Pick one of these on the TV.' : 'Try another round on the TV.';
    $('top').replaceChildren(...top.map(t => {
      const row = document.createElement('li'), text = document.createElement('div'), name = document.createElement('b'), likes = document.createElement('span');
      const src = poster(t.movie.poster, 'w154');
      if (src) { const img = new Image(); img.src = src; img.alt = ''; row.append(img); }
      name.textContent = t.movie.title;
      likes.textContent = t.likes + (t.likes === 1 ? ' like' : ' likes'); likes.className = 'facts';
      text.append(name, likes); row.append(text);
      return row;
    }));
    show('results');
  } else if (state.pick) {
    $('matchTitle').textContent = state.phase === 'match' ? "It's a match!" : 'Enjoy the movie';
    $('matchName').textContent = state.pick.title;
    const src = poster(state.pick.poster, 'w500');
    if (src && $('matchPoster').getAttribute('src') !== src) $('matchPoster').src = src;
    $('matchPoster').hidden = !src;
    show('match');
  }
}

function next() {
  const left = state.movies.filter(m => !voted.has(m.id));
  if (!left.length) { shown = null; show('wait'); return; }
  show('vote');
  $('count').textContent = (state.movies.length - left.length + 1) + ' of ' + state.movies.length;
  const movie = left[0];
  if (shown && shown.id === movie.id) { shown.facts.textContent = facts(movie); return; }
  const card = document.createElement('div'), art = document.createElement('div'), text = document.createElement('div');
  const title = document.createElement('h2'), line = document.createElement('p');
  card.className = 'card'; art.className = 'art'; line.className = 'facts';
  title.textContent = movie.title; line.textContent = facts(movie);
  const instead = () => { const s = document.createElement('span'); s.textContent = movie.title; art.replaceChildren(s); };
  const src = poster(movie.poster, 'w500');
  if (src) { const img = new Image(); img.alt = ''; img.draggable = false; img.onerror = instead; img.src = src; art.append(img); } else instead();
  text.append(title, line); card.append(art, text);
  $('deck').replaceChildren(card);
  shown = { id: movie.id, card, facts: line };
  drag(card);
  const after = left[1] && poster(left[1].poster, 'w500');
  if (after) new Image().src = after;
}

function choose(like) {
  if (!shown) return;
  const { id, card } = shown;
  shown = null;
  voted.add(id);
  unsent.push({ movie: id, like, round });
  card.classList.remove('back'); card.classList.add('go');
  card.style.transform = 'translateX(' + (like ? 110 : -110) + '%) rotate(' + (like ? 8 : -8) + 'deg)';
  card.style.opacity = '0';
  setTimeout(() => { if (state && state.phase === 'voting') next(); }, matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : 200);
  poll();
}
$('like').addEventListener('click', () => choose(true));
$('pass').addEventListener('click', () => choose(false));

function drag(card) {
  let from = null, x = 0;
  card.addEventListener('pointerdown', e => { from = e.clientX; card.classList.remove('back'); card.setPointerCapture(e.pointerId); });
  card.addEventListener('pointermove', e => {
    if (from === null || !shown) return;
    x = e.clientX - from;
    card.style.transform = 'translateX(' + x + 'px) rotate(' + x / 30 + 'deg)';
  });
  const end = event => {
    if (from === null || !shown) return;
    from = null;
    if (event.type === 'pointerup' && Math.abs(x) > 90) choose(x > 0);
    else { card.classList.add('back'); card.style.transform = ''; }
    x = 0;
  };
  card.addEventListener('pointerup', end);
  card.addEventListener('pointercancel', end);
}

if (guest) poll(); else show('join');
</script>
</body>
</html>
"""#
}
