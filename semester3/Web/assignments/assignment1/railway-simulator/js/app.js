import {
  LEVELS,
  GameStateError,
  advanceEffects,
  createGame,
  findSignalAt,
  findSwitchAt,
  findTrainAt,
  getLevel,
  restoreGame,
  serializeGame,
  stepGame,
  toggleBrake,
  toggleSignal,
  toggleSwitch
} from './state.js';
import {
  drawGame,
  formatTime,
  hideModal,
  renderAuth,
  renderAuthMode,
  renderHud,
  renderLeaderboard,
  resetHudCache,
  select,
  setAuthMessage,
  setMenuMessage,
  showModal,
  showScreen
} from './render.js';

const MAX_STEP = 0.05;
const NOTICE_DURATION = 3200;
const MAX_NAME_LENGTH = 24;
const BOARD_SIZE = 10;

const API = {
  session: './api/session.php',
  register: './api/register.php',
  login: './api/login.php',
  logout: './api/logout.php',
  scoreboard: './api/scoreboard.php',
  state: './api/state.php'
};

const STORAGE_KEYS = {
  save: (owner) => `railDispatcher.save.${owner}`,
  board: (levelId) => `railDispatcher.board.${levelId}`
};

const app = {
  game: null,
  paused: false,
  lastTimestamp: 0,
  frameId: 0,
  endHandled: false,
  notice: null,
  boardLevelId: LEVELS[0].id,
  user: null,
  csrf: '',
  authMode: 'login',
  saving: false
};

let canvas = null;
let context = null;

class ApiError extends Error {
  constructor(message, status) {
    super(message);
    this.name = 'ApiError';
    this.status = status;
  }
}

async function request(url, options = {}, retried = false) {
  const method = options.method ?? 'GET';
  const headers = { Accept: 'application/json' };
  const init = { method, headers, credentials: 'same-origin' };

  if (method !== 'GET') {
    if (!app.csrf) {
      await refreshSession();
    }
    headers['X-CSRF-Token'] = app.csrf;
  }
  if (options.body !== undefined) {
    headers['Content-Type'] = 'application/json';
    init.body = JSON.stringify(options.body);
  }

  let response;
  try {
    response = await fetch(url, init);
  } catch (error) {
    console.error(`Network request failed: ${url}`, error);
    throw new ApiError('A szerver nem érhető el.', 0);
  }

  let payload = null;
  try {
    payload = await response.json();
  } catch (error) {
    console.error(`Response is not valid JSON: ${url}`, error);
  }

  if (response.status === 403 && method !== 'GET' && !retried) {
    await refreshSession();
    return request(url, options, true);
  }
  if (!response.ok) {
    throw new ApiError(payload?.hiba ?? 'Sikertelen szerveroldali művelet.', response.status);
  }
  return payload;
}

async function refreshSession() {
  try {
    const data = await request(API.session);
    app.csrf = typeof data?.csrf === 'string' ? data.csrf : '';
    app.user = data?.authenticated === true && data.user ? data.user : null;
  } catch (error) {
    console.error('Session refresh failed', error);
    app.csrf = '';
    app.user = null;
  }
  renderAuth({ user: app.user });
}

async function handleSessionLoss(error) {
  if (error instanceof ApiError && error.status === 401) {
    await refreshSession();
    notify('A munkamenet lejárt, jelentkezz be újra.');
    setAuthMessage('A munkamenet lejárt, jelentkezz be újra.');
    return true;
  }
  return false;
}

function readStorage(key) {
  try {
    const raw = window.localStorage.getItem(key);
    return raw === null ? null : JSON.parse(raw);
  } catch (error) {
    console.error(`Storage read failed for ${key}`, error);
    return null;
  }
}

function writeStorage(key, value) {
  try {
    window.localStorage.setItem(key, JSON.stringify(value));
    return true;
  } catch (error) {
    console.error(`Storage write failed for ${key}`, error);
    return false;
  }
}

function removeStorage(key) {
  try {
    window.localStorage.removeItem(key);
  } catch (error) {
    console.error(`Storage remove failed for ${key}`, error);
  }
}

function saveOwner() {
  return app.user ? `user.${app.user.username.toLowerCase()}` : 'guest';
}

function isValidEntry(entry) {
  return (
    entry !== null &&
    typeof entry === 'object' &&
    typeof entry.name === 'string' &&
    Number.isFinite(entry.time) &&
    Number.isInteger(entry.errors) &&
    typeof entry.date === 'string'
  );
}

function compareEntries(a, b) {
  return Number(a.errors > 0) - Number(b.errors > 0) || a.time - b.time || a.errors - b.errors;
}

function loadLocalBoard(levelId) {
  const data = readStorage(STORAGE_KEYS.board(levelId));
  if (!Array.isArray(data)) {
    return [];
  }
  return data.filter(isValidEntry).sort(compareEntries);
}

function storeLocalResult(levelId, entry) {
  const entries = loadLocalBoard(levelId);
  entries.push(entry);
  entries.sort(compareEntries);
  const trimmed = entries.slice(0, BOARD_SIZE);
  const stored = writeStorage(STORAGE_KEYS.board(levelId), trimmed);
  const index = trimmed.indexOf(entry);
  return { stored, rank: index === -1 ? null : index + 1 };
}

function markLocal(entries) {
  return entries.map((entry) => ({ ...entry, name: `${entry.name} (helyi)` }));
}

async function loadBoardEntries(levelId) {
  const local = markLocal(loadLocalBoard(levelId));
  try {
    const data = await request(`${API.scoreboard}?level=${encodeURIComponent(levelId)}&limit=${BOARD_SIZE}`);
    const remote = Array.isArray(data?.entries) ? data.entries.filter(isValidEntry) : [];
    return [...remote, ...local].sort(compareEntries).slice(0, BOARD_SIZE);
  } catch (error) {
    console.error('Loading the online leaderboard failed', error);
    return local;
  }
}

async function refreshBoard() {
  const levelId = app.boardLevelId;
  try {
    renderLeaderboard(levelId, markLocal(loadLocalBoard(levelId)));
    const entries = await loadBoardEntries(levelId);
    if (levelId === app.boardLevelId) {
      renderLeaderboard(levelId, entries);
    }
  } catch (error) {
    console.error('Leaderboard refresh failed', error);
  }
}

async function recordResult(game) {
  const time = Math.round(game.time * 10) / 10;
  if (app.user) {
    try {
      const data = await request(API.scoreboard, {
        method: 'POST',
        body: { levelId: game.levelId, time, errors: game.errors }
      });
      return { where: 'server', rank: data?.rank ?? null };
    } catch (error) {
      console.error('Submitting the result to the server failed', error);
      await handleSessionLoss(error);
    }
  }
  const local = storeLocalResult(game.levelId, {
    name: game.playerName,
    time,
    errors: game.errors,
    date: new Date().toISOString()
  });
  return { where: local.stored ? 'local' : 'none', rank: local.rank };
}

function notify(text) {
  app.notice = { text, until: performance.now() + NOTICE_DURATION };
}

function activeNotice(timestamp) {
  if (!app.notice) {
    return '';
  }
  if (timestamp > app.notice.until) {
    app.notice = null;
    return '';
  }
  return app.notice.text;
}

function readPlayerName() {
  return select('#player-name').value.trim().replace(/\s+/g, ' ').slice(0, MAX_NAME_LENGTH);
}

function readSelectedLevel() {
  const checked = document.querySelector('input[name="level"]:checked');
  return checked ? checked.value : LEVELS[0].id;
}

function canvasPoint(event) {
  const rect = canvas.getBoundingClientRect();
  return {
    x: ((event.clientX - rect.left) * canvas.width) / rect.width,
    y: ((event.clientY - rect.top) * canvas.height) / rect.height
  };
}

function stopLoop() {
  if (app.frameId) {
    cancelAnimationFrame(app.frameId);
    app.frameId = 0;
  }
}

function startGame(game) {
  app.game = game;
  app.paused = false;
  app.endHandled = false;
  app.notice = null;
  resetHudCache();
  hideModal();
  showScreen('game');
  app.lastTimestamp = performance.now();
  if (!app.frameId) {
    app.frameId = requestAnimationFrame(frame);
  }
}

function handleStart() {
  const name = app.user ? app.user.username : readPlayerName();
  if (!name) {
    setMenuMessage('A játék indításához add meg a neved!');
    select('#player-name').focus();
    return;
  }
  setMenuMessage('');
  startGame(createGame(readSelectedLevel(), name));
}

async function handleAuthSubmit() {
  const username = select('#auth-username').value.trim();
  const password = select('#auth-password').value;
  if (!username || !password) {
    setAuthMessage('Add meg a felhasználónevet és a jelszót.');
    return;
  }
  const registering = app.authMode === 'register';
  const submit = select('#auth-submit');
  submit.disabled = true;
  try {
    const data = await request(registering ? API.register : API.login, {
      method: 'POST',
      body: { username, password }
    });
    app.csrf = typeof data?.csrf === 'string' ? data.csrf : app.csrf;
    app.user = data?.user ?? null;
    select('#auth-username').value = '';
    select('#auth-password').value = '';
    renderAuth({ user: app.user });
    setAuthMessage(registering ? 'Sikeres regisztráció, be is léptél.' : 'Sikeres belépés.', true);
    refreshBoard();
  } catch (error) {
    console.error('Authentication failed', error);
    setAuthMessage(error instanceof ApiError ? error.message : 'Váratlan hiba történt.');
  } finally {
    submit.disabled = false;
  }
}

async function handleLogout() {
  try {
    await request(API.logout, { method: 'POST' });
  } catch (error) {
    console.error('Logout request failed', error);
  }
  await refreshSession();
  setAuthMessage('Kijelentkeztél.', true);
  refreshBoard();
}

async function handleDeleteSave() {
  if (!app.user) {
    return;
  }
  removeStorage(STORAGE_KEYS.save(saveOwner()));
  try {
    await request(API.state, { method: 'DELETE' });
    setAuthMessage('A mentett játékállás törölve.', true);
  } catch (error) {
    console.error('Deleting the save failed', error);
    if (error instanceof ApiError && error.status === 404) {
      setAuthMessage('Nincs törölhető mentés a szerveren.');
    } else if (!(await handleSessionLoss(error))) {
      setAuthMessage(error instanceof ApiError ? error.message : 'A törlés nem sikerült.');
    }
  }
}

async function handleLoad() {
  let data = null;
  let source = 'local';
  if (app.user) {
    try {
      const payload = await request(API.state);
      data = payload?.state ?? null;
      source = 'server';
    } catch (error) {
      if (!(error instanceof ApiError) || error.status !== 404) {
        console.error('Loading the server save failed', error);
      }
      await handleSessionLoss(error);
    }
  }
  if (!data) {
    data = readStorage(STORAGE_KEYS.save(saveOwner()));
    source = 'local';
  }
  if (!data) {
    setMenuMessage('Nincs elmentett játékállás.');
    return;
  }
  try {
    const game = restoreGame(data);
    if (app.user) {
      game.playerName = app.user.username;
    }
    setMenuMessage('');
    startGame(game);
    notify(source === 'server' ? 'Játékállás betöltve a szerverről.' : 'Játékállás betöltve a helyi tárolóból.');
  } catch (error) {
    console.error('Loading the saved game failed', error);
    if (error instanceof GameStateError) {
      setMenuMessage('A mentett játékállás sérült vagy érvénytelen.');
    } else {
      setMenuMessage('A betöltés közben váratlan hiba történt.');
    }
  }
}

async function saveGame() {
  const game = app.game;
  if (!game || game.status !== 'running') {
    notify('Csak futó játékállás menthető.');
    return;
  }
  if (app.saving) {
    return;
  }
  app.saving = true;
  try {
    const snapshot = serializeGame(game);
    const localStored = writeStorage(STORAGE_KEYS.save(saveOwner()), snapshot);
    if (!app.user) {
      notify(localStored
        ? 'Játékállás elmentve ezen a gépen. Bejelentkezve a szerverre is menthetsz.'
        : 'A mentés nem sikerült: a böngészőtár nem elérhető.');
      return;
    }
    try {
      await request(API.state, { method: 'POST', body: { state: snapshot } });
      notify('Játékállás elmentve a szerverre.');
    } catch (error) {
      console.error('Saving to the server failed', error);
      const lost = await handleSessionLoss(error);
      if (!lost) {
        notify(localStored
          ? 'A szerver nem érhető el: a játékállás csak ezen a gépen mentődött.'
          : 'A mentés nem sikerült.');
      }
    }
  } catch (error) {
    console.error('Saving the game failed', error);
    notify('A mentés nem sikerült.');
  } finally {
    app.saving = false;
  }
}

function togglePause() {
  if (!app.game || app.game.status !== 'running') {
    return;
  }
  app.paused = !app.paused;
}

function resetGame() {
  if (!app.game) {
    return;
  }
  startGame(createGame(app.game.levelId, app.game.playerName));
}

function returnToMenu() {
  stopLoop();
  app.game = null;
  app.paused = false;
  hideModal();
  showScreen('menu');
  setMenuMessage('');
  refreshBoard();
}

async function handleGameEnd(game) {
  app.endHandled = true;
  const actions = [
    { label: 'Újrapróbálom', action: 'reset', primary: true },
    { label: 'Főmenü', action: 'menu' }
  ];
  if (game.status === 'crashed') {
    showModal({
      title: 'Katasztrófa! Vonatütközés',
      text: `A(z) ${game.crash.a} és a(z) ${game.crash.b} szerelvény összeütközött.\nJátékidő: ${formatTime(game.time)}`,
      tone: 'danger',
      actions
    });
    return;
  }
  const result = await recordResult(game);
  if (app.game !== game) {
    return;
  }
  const clean = game.errors === 0;
  const lines = [
    `Játékos: ${game.playerName}`,
    `Idő: ${formatTime(game.time)}`,
    `Hibák: ${game.errors} (kisiklás: ${game.derailments})`
  ];
  if (result.where === 'server') {
    lines.push(result.rank !== null
      ? `Online dicsőséglista: ${result.rank}. hely.`
      : 'Az eredmény az online listára került, de nem jutott be a legjobbak közé.');
  } else if (result.where === 'local') {
    lines.push(app.user
      ? 'A szerver nem érhető el, az eredmény csak ezen a gépen került mentésre.'
      : 'Vendégként az eredmény csak ezen a gépen kerül a listára. Jelentkezz be az online dicsőséglistához!');
  } else {
    lines.push('Az eredményt nem sikerült elmenteni.');
  }
  showModal({
    title: clean ? 'Hibátlan teljesítés!' : 'Szimuláció teljesítve hibákkal',
    text: lines.join('\n'),
    tone: clean ? 'success' : 'warning',
    actions
  });
}

function frame(timestamp) {
  app.frameId = requestAnimationFrame(frame);
  try {
    const game = app.game;
    if (!game) {
      return;
    }
    const dt = Math.min(Math.max((timestamp - app.lastTimestamp) / 1000, 0), MAX_STEP);
    app.lastTimestamp = timestamp;
    if (!app.paused) {
      stepGame(game, dt);
      advanceEffects(game, dt);
    }
    drawGame(context, game, timestamp, app.paused);
    renderHud(game, { paused: app.paused, notice: activeNotice(timestamp) });
    if (game.status !== 'running' && !app.endHandled) {
      handleGameEnd(game).catch((error) => console.error('Game end handling failed', error));
    }
  } catch (error) {
    console.error('Frame failed', error);
  }
}

function handleBoardClick(event) {
  const game = app.game;
  if (!game || game.status !== 'running' || app.paused) {
    return;
  }
  const point = canvasPoint(event);
  const level = getLevel(game.levelId);
  const signalId = findSignalAt(level, point.x, point.y);
  if (signalId) {
    toggleSignal(game, signalId);
    return;
  }
  const switchId = findSwitchAt(level, point.x, point.y);
  if (switchId) {
    toggleSwitch(game, switchId);
  }
}

function handleBoardBrake(event) {
  const game = app.game;
  if (!game || game.status !== 'running' || app.paused) {
    return;
  }
  const point = canvasPoint(event);
  const train = findTrainAt(game, point.x, point.y);
  if (train) {
    toggleBrake(game, train.id);
  }
}

async function runAction(action, element) {
  switch (action) {
    case 'load':
      await handleLoad();
      break;
    case 'board-tab':
      app.boardLevelId = element.dataset.level;
      await refreshBoard();
      break;
    case 'auth-tab':
      app.authMode = element.dataset.mode === 'register' ? 'register' : 'login';
      renderAuthMode(app.authMode);
      setAuthMessage('');
      break;
    case 'logout':
      await handleLogout();
      break;
    case 'delete-save':
      await handleDeleteSave();
      break;
    case 'pause':
      togglePause();
      break;
    case 'reset':
      resetGame();
      break;
    case 'save':
      await saveGame();
      break;
    case 'menu':
      returnToMenu();
      break;
    default:
      console.warn(`Unknown action: ${action}`);
  }
}

async function handleClick(event) {
  try {
    const target = event.target;
    if (!(target instanceof Element)) {
      return;
    }
    const actionElement = target.closest('[data-action]');
    if (actionElement) {
      await runAction(actionElement.dataset.action, actionElement);
      return;
    }
    if (target === canvas) {
      handleBoardClick(event);
    }
  } catch (error) {
    console.error('Click handling failed', error);
  }
}

function handleContextMenu(event) {
  try {
    const target = event.target;
    if (!(target instanceof Element) || !target.closest('.board-wrap')) {
      return;
    }
    event.preventDefault();
    if (target === canvas) {
      handleBoardBrake(event);
    }
  } catch (error) {
    console.error('Context menu handling failed', error);
  }
}

async function handleSubmit(event) {
  event.preventDefault();
  try {
    const form = event.target;
    if (form instanceof HTMLFormElement && form.matches('#auth-form')) {
      await handleAuthSubmit();
    } else {
      handleStart();
    }
  } catch (error) {
    console.error('Form handling failed', error);
    setMenuMessage('A művelet nem sikerült.');
  }
}

function handleKeydown(event) {
  if (!app.game || event.target instanceof HTMLInputElement) {
    return;
  }
  if (event.key === 'p' || event.key === 'P') {
    togglePause();
  }
}

async function init() {
  try {
    canvas = select('#board');
    context = canvas.getContext('2d');
    if (!context) {
      throw new Error('Canvas 2D context is not available');
    }
    document.addEventListener('click', handleClick);
    document.addEventListener('contextmenu', handleContextMenu);
    document.addEventListener('submit', handleSubmit);
    document.addEventListener('keydown', handleKeydown);
    select('#modal').addEventListener('cancel', (event) => event.preventDefault());
    showScreen('menu');
    renderAuthMode(app.authMode);
    await refreshSession();
    await refreshBoard();
  } catch (error) {
    console.error('Initialization failed', error);
  }
}

init();
