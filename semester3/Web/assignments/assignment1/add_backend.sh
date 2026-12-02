#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="${1:-railway-simulator}"
PROJECT_DIR="${PROJECT_DIR%/}"

fail() {
  echo "Error: $*" >&2
  exit 1
}

[ -d "$PROJECT_DIR" ] || fail "Project directory '$PROJECT_DIR' does not exist. Usage: $0 [project-dir]"

for required in index.html style.css js/state.js js/render.js js/app.js; do
  [ -f "$PROJECT_DIR/$required" ] || fail "Missing $PROJECT_DIR/$required. Run the client generator first."
done

grep -q '<form id="start-form"' "$PROJECT_DIR/index.html" || fail "index.html does not contain the start form anchor."

BACKUP_DIR="${PROJECT_DIR}.backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP_DIR"
cp -r "$PROJECT_DIR/index.html" "$PROJECT_DIR/style.css" "$PROJECT_DIR/js" "$BACKUP_DIR/"
[ -f "$PROJECT_DIR/README.md" ] && cp "$PROJECT_DIR/README.md" "$BACKUP_DIR/"

mkdir -p "$PROJECT_DIR/api/lib" "$PROJECT_DIR/data"

cat > "$PROJECT_DIR/data/.htaccess" <<'EOF_DATA_HTACCESS'
<IfModule mod_authz_core.c>
  Require all denied
</IfModule>
<IfModule !mod_authz_core.c>
  Order allow,deny
  Deny from all
</IfModule>
EOF_DATA_HTACCESS

cp "$PROJECT_DIR/data/.htaccess" "$PROJECT_DIR/api/lib/.htaccess"

cat > "$PROJECT_DIR/api/lib/bootstrap.php" <<'EOF_BOOTSTRAP'
<?php
declare(strict_types=1);

ini_set('display_errors', '0');
ini_set('log_errors', '1');
error_reporting(E_ALL);

require_once __DIR__ . '/http.php';
require_once __DIR__ . '/storage.php';
require_once __DIR__ . '/validation.php';
require_once __DIR__ . '/auth.php';
require_once __DIR__ . '/saves.php';

set_exception_handler('handle_uncaught');

header('X-Content-Type-Options: nosniff');
header('X-Frame-Options: DENY');
header('Referrer-Policy: no-referrer');
header('Cache-Control: no-store');

start_secure_session();
EOF_BOOTSTRAP

cat > "$PROJECT_DIR/api/lib/http.php" <<'EOF_HTTP'
<?php
declare(strict_types=1);

const MAX_BODY_BYTES = 65536;

final class ApiException extends RuntimeException
{
    public function __construct(public readonly int $status, string $message)
    {
        parent::__construct($message);
    }
}

function esc(string $value): string
{
    return htmlspecialchars($value, ENT_QUOTES, 'UTF-8');
}

function send_json(int $status, array $payload): never
{
    http_response_code($status);
    header('Content-Type: application/json; charset=utf-8');
    echo json_encode($payload, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    exit;
}

function handle_uncaught(Throwable $error): void
{
    if ($error instanceof ApiException) {
        send_json($error->status, ['hiba' => $error->getMessage()]);
    }
    error_log(sprintf('%s: %s in %s:%d', $error::class, $error->getMessage(), $error->getFile(), $error->getLine()));
    send_json(500, ['hiba' => 'Belső szerverhiba. Próbáld újra később.']);
}

function require_method(string ...$allowed): string
{
    $method = strtoupper((string)($_SERVER['REQUEST_METHOD'] ?? 'GET'));
    if (!in_array($method, $allowed, true)) {
        header('Allow: ' . implode(', ', $allowed));
        throw new ApiException(405, 'Ez a művelet ezzel a metódussal nem érhető el.');
    }
    return $method;
}

function read_json_body(): array
{
    $contentType = strtolower((string)($_SERVER['CONTENT_TYPE'] ?? ''));
    if (!str_starts_with($contentType, 'application/json')) {
        throw new ApiException(400, 'A kérés törzse csak JSON lehet.');
    }
    $raw = file_get_contents('php://input', false, null, 0, MAX_BODY_BYTES + 1);
    if ($raw === false || $raw === '') {
        throw new ApiException(400, 'Üres kérés.');
    }
    if (strlen($raw) > MAX_BODY_BYTES) {
        throw new ApiException(400, 'A kérés túl nagy.');
    }
    try {
        $data = json_decode($raw, true, 32, JSON_THROW_ON_ERROR);
    } catch (JsonException) {
        throw new ApiException(400, 'Érvénytelen JSON.');
    }
    if (!is_array($data) || array_is_list($data)) {
        throw new ApiException(400, 'A kérés törzse JSON objektum kell legyen.');
    }
    return $data;
}

function csrf_token(): string
{
    if (!isset($_SESSION['csrf']) || !is_string($_SESSION['csrf']) || $_SESSION['csrf'] === '') {
        $_SESSION['csrf'] = bin2hex(random_bytes(32));
    }
    return $_SESSION['csrf'];
}

function rotate_csrf_token(): string
{
    $_SESSION['csrf'] = bin2hex(random_bytes(32));
    return $_SESSION['csrf'];
}

function require_csrf(): void
{
    $sent = $_SERVER['HTTP_X_CSRF_TOKEN'] ?? '';
    $known = $_SESSION['csrf'] ?? '';
    if (!is_string($sent) || !is_string($known) || $known === '' || !hash_equals($known, $sent)) {
        throw new ApiException(403, 'Érvénytelen vagy hiányzó CSRF-token.');
    }
}
EOF_HTTP

cat > "$PROJECT_DIR/api/lib/storage.php" <<'EOF_STORAGE'
<?php
declare(strict_types=1);

const STORE_GUARD = "<?php http_response_code(404); exit; ?>\n";
const USERS_DEFAULT = ['next_id' => 1, 'users' => []];
const SCORES_DEFAULT = ['easy' => [], 'medium' => [], 'hard' => []];
const SAVES_DEFAULT = ['next_id' => 1, 'saves' => []];

function store_directory(): string
{
    $directory = dirname(__DIR__, 2) . DIRECTORY_SEPARATOR . 'data';
    if (!is_dir($directory) && !mkdir($directory, 0775, true) && !is_dir($directory)) {
        throw new RuntimeException('Data directory is not available');
    }
    return $directory;
}

function store_path(string $name): string
{
    return store_directory() . DIRECTORY_SEPARATOR . $name . '.json.php';
}

function store_decode(string $raw, array $default): array
{
    if ($raw === '') {
        return $default;
    }
    if (!str_starts_with($raw, STORE_GUARD)) {
        throw new RuntimeException('Storage file is corrupted');
    }
    $decoded = json_decode(substr($raw, strlen(STORE_GUARD)), true);
    if (!is_array($decoded)) {
        throw new RuntimeException('Storage file is corrupted');
    }
    return $decoded + $default;
}

function store_read(string $name, array $default): array
{
    $path = store_path($name);
    if (!is_file($path)) {
        return $default;
    }
    $handle = fopen($path, 'rb');
    if ($handle === false) {
        throw new RuntimeException('Storage is not readable');
    }
    try {
        if (!flock($handle, LOCK_SH)) {
            throw new RuntimeException('Storage lock failed');
        }
        $raw = stream_get_contents($handle);
        return store_decode($raw === false ? '' : $raw, $default);
    } finally {
        flock($handle, LOCK_UN);
        fclose($handle);
    }
}

function store_update(string $name, array $default, callable $mutator): mixed
{
    $handle = fopen(store_path($name), 'c+b');
    if ($handle === false) {
        throw new RuntimeException('Storage is not writable');
    }
    try {
        if (!flock($handle, LOCK_EX)) {
            throw new RuntimeException('Storage lock failed');
        }
        $raw = stream_get_contents($handle);
        $data = store_decode($raw === false ? '' : $raw, $default);
        $result = $mutator($data);
        $encoded = json_encode($data, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE);
        $written = ftruncate($handle, 0) && rewind($handle) && fwrite($handle, STORE_GUARD . $encoded) !== false && fflush($handle);
        if (!$written) {
            throw new RuntimeException('Storage write failed');
        }
        return $result;
    } finally {
        flock($handle, LOCK_UN);
        fclose($handle);
    }
}
EOF_STORAGE

cat > "$PROJECT_DIR/api/lib/validation.php" <<'EOF_VALIDATION'
<?php
declare(strict_types=1);

const LEVEL_IDS = ['easy', 'medium', 'hard'];
const MIN_FINISH_TIME = ['easy' => 35.0, 'medium' => 18.0, 'hard' => 14.0];
const TRAIN_COLORS = ['blue', 'orange', 'green', 'purple'];
const TRAIN_OUTCOMES = ['ok', 'wrong', 'derail'];
const SIGNAL_STATES = ['red', 'green'];
const SAVE_VERSION = 1;
const MAX_TRAINS = 12;
const ID_PATTERN = '/^[A-Za-z0-9]{1,4}$/';
const TRAIN_ID_PATTERN = '/^T[0-9]{1,2}$/';
const EDGE_ID_PATTERN = '/^[a-z0-9]{1,4}$/';

function bad_request(string $message): ApiException
{
    return new ApiException(400, $message);
}

function validate_username(mixed $value): string
{
    if (!is_string($value)) {
        throw bad_request('A felhasználónév kötelező.');
    }
    $username = trim($value);
    if (preg_match('/^[\p{L}\p{N}_.-]{3,24}$/u', $username) !== 1) {
        throw bad_request('A felhasználónév 3–24 karakter lehet: betű, szám, pont, kötőjel vagy aláhúzás.');
    }
    return $username;
}

function validate_password(mixed $value): string
{
    if (!is_string($value) || strlen($value) < 8 || strlen($value) > 72) {
        throw bad_request('A jelszó 8–72 karakter hosszú legyen.');
    }
    return $value;
}

function validate_level_id(mixed $value): string
{
    if (!is_string($value) || !in_array($value, LEVEL_IDS, true)) {
        throw bad_request('Ismeretlen pálya.');
    }
    return $value;
}

function validate_number(mixed $value, string $label, float $min, float $max): int|float
{
    if ((!is_int($value) && !is_float($value)) || $value < $min || $value > $max) {
        throw bad_request("Érvénytelen érték: {$label}.");
    }
    return $value;
}

function validate_int(mixed $value, string $label, int $min, int $max): int
{
    if (!is_int($value) || $value < $min || $value > $max) {
        throw bad_request("Érvénytelen érték: {$label}.");
    }
    return $value;
}

function validate_bool(mixed $value, string $label): bool
{
    if (!is_bool($value)) {
        throw bad_request("Érvénytelen érték: {$label}.");
    }
    return $value;
}

function validate_text(mixed $value, string $label, string $pattern): string
{
    if (!is_string($value) || preg_match($pattern, $value) !== 1) {
        throw bad_request("Érvénytelen érték: {$label}.");
    }
    return $value;
}

function validate_choice(mixed $value, array $choices, string $label): string
{
    if (!is_string($value) || !in_array($value, $choices, true)) {
        throw bad_request("Érvénytelen érték: {$label}.");
    }
    return $value;
}

function validate_map(mixed $value, string $label, int $maxItems): array
{
    if (!is_array($value) || count($value) > $maxItems || ($value !== [] && array_is_list($value))) {
        throw bad_request("Érvénytelen szerkezet: {$label}.");
    }
    return $value;
}

function validate_list(mixed $value, string $label, int $maxItems): array
{
    if (!is_array($value) || !array_is_list($value) || count($value) > $maxItems) {
        throw bad_request("Érvénytelen szerkezet: {$label}.");
    }
    return $value;
}

function validate_query_int(mixed $value, int $min, int $max): int
{
    if (!is_string($value) || preg_match('/^[0-9]{1,9}$/', $value) !== 1) {
        throw bad_request('Érvénytelen paraméter.');
    }
    $number = (int)$value;
    if ($number < $min || $number > $max) {
        throw bad_request('Érvénytelen paraméter.');
    }
    return $number;
}

function validate_score_submission(array $body): array
{
    $levelId = validate_level_id($body['levelId'] ?? null);
    $time = validate_number($body['time'] ?? null, 'idő', 0.0, 86400.0);
    $errors = validate_int($body['errors'] ?? null, 'hibapont', 0, 100);
    if ($time < MIN_FINISH_TIME[$levelId]) {
        throw bad_request('Ez az időeredmény ezen a pályán nem lehetséges.');
    }
    return ['level' => $levelId, 'time' => round((float)$time, 1), 'errors' => $errors];
}

function validate_state(mixed $raw, string $username): array
{
    if (!is_array($raw)) {
        throw bad_request('Hiányzó játékállás.');
    }
    if (($raw['version'] ?? null) !== SAVE_VERSION) {
        throw bad_request('Nem támogatott mentésverzió.');
    }

    $switches = [];
    foreach (validate_map($raw['switches'] ?? null, 'váltók', 8) as $id => $position) {
        $key = validate_text((string)$id, 'váltó azonosító', ID_PATTERN);
        $switches[$key] = validate_int($position, 'váltóállás', 0, 3);
    }

    $signals = [];
    foreach (validate_map($raw['signals'] ?? null, 'jelzők', 12) as $id => $signalState) {
        $key = validate_text((string)$id, 'jelző azonosító', ID_PATTERN);
        $signals[$key] = validate_choice($signalState, SIGNAL_STATES, 'jelzőállás');
    }

    $spawned = [];
    foreach (validate_list($raw['spawned'] ?? null, 'indított vonatok', MAX_TRAINS) as $id) {
        $spawned[] = validate_text($id, 'vonat azonosító', TRAIN_ID_PATTERN);
    }

    $outcomes = [];
    foreach (validate_map($raw['outcomes'] ?? null, 'eredmények', MAX_TRAINS) as $id => $outcome) {
        $key = validate_text((string)$id, 'vonat azonosító', TRAIN_ID_PATTERN);
        $outcomes[$key] = validate_choice($outcome, TRAIN_OUTCOMES, 'eredmény');
    }

    $trains = [];
    foreach (validate_list($raw['trains'] ?? null, 'szerelvények', MAX_TRAINS) as $train) {
        if (!is_array($train)) {
            throw bad_request('Érvénytelen szerelvény.');
        }
        $trains[] = [
            'id' => validate_text($train['id'] ?? null, 'vonat azonosító', TRAIN_ID_PATTERN),
            'color' => validate_choice($train['color'] ?? null, TRAIN_COLORS, 'szín'),
            'destination' => validate_text($train['destination'] ?? null, 'célállomás', ID_PATTERN),
            'speed' => validate_number($train['speed'] ?? null, 'sebesség', 0.0, 500.0),
            'currentSpeed' => validate_number($train['currentSpeed'] ?? null, 'aktuális sebesség', 0.0, 500.0),
            'edgeId' => validate_text($train['edgeId'] ?? null, 'vágányszakasz', EDGE_ID_PATTERN),
            'dist' => validate_number($train['dist'] ?? null, 'pozíció', 0.0, 5000.0),
            'x' => validate_number($train['x'] ?? null, 'x koordináta', -100.0, 2000.0),
            'y' => validate_number($train['y'] ?? null, 'y koordináta', -100.0, 2000.0),
            'heading' => validate_number($train['heading'] ?? null, 'haladási irány', -10.0, 10.0),
            'braked' => validate_bool($train['braked'] ?? null, 'fékezés'),
        ];
    }

    return [
        'version' => SAVE_VERSION,
        'playerName' => $username,
        'levelId' => validate_level_id($raw['levelId'] ?? null),
        'time' => validate_number($raw['time'] ?? null, 'játékidő', 0.0, 86400.0),
        'switches' => $switches,
        'signals' => $signals,
        'spawned' => $spawned,
        'outcomes' => $outcomes,
        'delivered' => validate_int($raw['delivered'] ?? null, 'célba ért vonatok', 0, 50),
        'errors' => validate_int($raw['errors'] ?? null, 'hibák', 0, 50),
        'derailments' => validate_int($raw['derailments'] ?? null, 'kisiklások', 0, 50),
        'trains' => $trains,
    ];
}
EOF_VALIDATION

cat > "$PROJECT_DIR/api/lib/auth.php" <<'EOF_AUTH'
<?php
declare(strict_types=1);

function is_https_request(): bool
{
    $https = (string)($_SERVER['HTTPS'] ?? '');
    if ($https !== '' && strtolower($https) !== 'off') {
        return true;
    }
    return strtolower((string)($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '')) === 'https';
}

function session_cookie_path(): string
{
    $script = str_replace('\\', '/', (string)($_SERVER['SCRIPT_NAME'] ?? '/'));
    $base = dirname(dirname($script));
    return ($base === '/' || $base === '.' || $base === '') ? '/' : $base;
}

function start_secure_session(): void
{
    if (session_status() !== PHP_SESSION_ACTIVE) {
        session_start([
            'name' => 'RAILSESSID',
            'use_strict_mode' => 1,
            'use_only_cookies' => 1,
            'cookie_httponly' => 1,
            'cookie_secure' => is_https_request() ? 1 : 0,
            'cookie_samesite' => 'Lax',
            'cookie_path' => session_cookie_path(),
            'cookie_lifetime' => 0,
        ]);
    }
}

function login_user(array $user): void
{
    session_regenerate_id(true);
    $_SESSION['user_id'] = (int)$user['id'];
    $_SESSION['username'] = (string)$user['username'];
    $_SESSION['logged_in'] = true;
    rotate_csrf_token();
}

function logout_user(): void
{
    $params = session_get_cookie_params();
    $_SESSION = [];
    setcookie(session_name(), '', [
        'expires' => time() - 42000,
        'path' => $params['path'],
        'domain' => $params['domain'],
        'secure' => $params['secure'],
        'httponly' => $params['httponly'],
        'samesite' => $params['samesite'] ?? 'Lax',
    ]);
    session_destroy();
}

function current_user(): ?array
{
    if (($_SESSION['logged_in'] ?? false) !== true) {
        return null;
    }
    $id = $_SESSION['user_id'] ?? null;
    $username = $_SESSION['username'] ?? null;
    if (!is_int($id) || !is_string($username)) {
        return null;
    }
    return ['id' => $id, 'username' => $username];
}

function require_login(): array
{
    $user = current_user();
    if ($user === null) {
        throw new ApiException(401, 'A művelethez bejelentkezés szükséges.');
    }
    return $user;
}

function public_user(array $user): array
{
    return ['id' => (int)$user['id'], 'username' => esc((string)$user['username'])];
}

function username_key(string $username): string
{
    return function_exists('mb_strtolower') ? mb_strtolower($username, 'UTF-8') : strtolower($username);
}

function find_user_by_name(string $username): ?array
{
    $key = username_key($username);
    $store = store_read('users', USERS_DEFAULT);
    foreach ($store['users'] as $user) {
        if (is_array($user) && ($user['username_key'] ?? null) === $key) {
            return $user;
        }
    }
    return null;
}

function create_user(string $username, string $password): array
{
    $key = username_key($username);
    $hash = password_hash($password, PASSWORD_DEFAULT);
    return store_update('users', USERS_DEFAULT, function (array &$store) use ($username, $key, $hash): array {
        foreach ($store['users'] as $existing) {
            if (is_array($existing) && ($existing['username_key'] ?? null) === $key) {
                throw new ApiException(409, 'Ez a felhasználónév már foglalt.');
            }
        }
        $user = [
            'id' => (int)$store['next_id'],
            'username' => $username,
            'username_key' => $key,
            'password_hash' => $hash,
            'created_at' => gmdate('c'),
        ];
        $store['next_id'] = $user['id'] + 1;
        $store['users'][] = $user;
        return $user;
    });
}

function update_password_hash(int $userId, string $hash): void
{
    store_update('users', USERS_DEFAULT, function (array &$store) use ($userId, $hash): void {
        foreach ($store['users'] as $index => $user) {
            if (is_array($user) && (int)($user['id'] ?? 0) === $userId) {
                $store['users'][$index]['password_hash'] = $hash;
            }
        }
    });
}
EOF_AUTH

cat > "$PROJECT_DIR/api/lib/saves.php" <<'EOF_SAVES'
<?php
declare(strict_types=1);

function assert_owner(array $record, int $userId): void
{
    if ((int)($record['owner_id'] ?? 0) !== $userId) {
        throw new ApiException(403, 'Ez a mentés nem a te fiókodhoz tartozik.');
    }
}

function locate_save_id(array $store, int $userId, ?int $requestedId): ?int
{
    $saves = is_array($store['saves'] ?? null) ? $store['saves'] : [];
    if ($requestedId !== null) {
        $target = $saves[$requestedId] ?? null;
        if (!is_array($target)) {
            throw new ApiException(404, 'A megadott mentés nem létezik.');
        }
        assert_owner($target, $userId);
        return $requestedId;
    }
    foreach ($saves as $id => $save) {
        if (is_array($save) && (int)($save['owner_id'] ?? 0) === $userId) {
            return (int)$id;
        }
    }
    return null;
}

function state_for_output(array $state): array
{
    foreach (['switches', 'signals', 'outcomes'] as $key) {
        $state[$key] = (object)($state[$key] ?? []);
    }
    return $state;
}
EOF_SAVES

cat > "$PROJECT_DIR/api/session.php" <<'EOF_SESSION'
<?php
declare(strict_types=1);

require __DIR__ . '/lib/bootstrap.php';

require_method('GET');

$user = current_user();

send_json(200, [
    'authenticated' => $user !== null,
    'user' => $user === null ? null : public_user($user),
    'permissions' => [
        'saveState' => $user !== null,
        'submitScore' => $user !== null,
    ],
    'csrf' => csrf_token(),
]);
EOF_SESSION

cat > "$PROJECT_DIR/api/register.php" <<'EOF_REGISTER'
<?php
declare(strict_types=1);

require __DIR__ . '/lib/bootstrap.php';

require_method('POST');
require_csrf();

$body = read_json_body();
$username = validate_username($body['username'] ?? null);
$password = validate_password($body['password'] ?? null);

$user = create_user($username, $password);
login_user($user);

send_json(201, [
    'authenticated' => true,
    'user' => public_user($user),
    'csrf' => csrf_token(),
]);
EOF_REGISTER

cat > "$PROJECT_DIR/api/login.php" <<'EOF_LOGIN'
<?php
declare(strict_types=1);

require __DIR__ . '/lib/bootstrap.php';

require_method('POST');
require_csrf();

$body = read_json_body();
$username = is_string($body['username'] ?? null) ? trim($body['username']) : '';
$password = is_string($body['password'] ?? null) ? $body['password'] : '';

if ($username === '' || $password === '') {
    throw new ApiException(400, 'Add meg a felhasználónevet és a jelszót.');
}

$user = find_user_by_name($username);
$storedHash = is_array($user) ? (string)$user['password_hash'] : password_hash('timing-equalizer', PASSWORD_DEFAULT);
$passwordMatches = password_verify($password, $storedHash);

if ($user === null || !$passwordMatches) {
    usleep(250000);
    throw new ApiException(401, 'Hibás felhasználónév vagy jelszó.');
}

if (password_needs_rehash($storedHash, PASSWORD_DEFAULT)) {
    update_password_hash((int)$user['id'], password_hash($password, PASSWORD_DEFAULT));
}

login_user($user);

send_json(200, [
    'authenticated' => true,
    'user' => public_user($user),
    'csrf' => csrf_token(),
]);
EOF_LOGIN

cat > "$PROJECT_DIR/api/logout.php" <<'EOF_LOGOUT'
<?php
declare(strict_types=1);

require __DIR__ . '/lib/bootstrap.php';

require_method('POST');
require_csrf();

logout_user();

send_json(200, ['authenticated' => false]);
EOF_LOGOUT

cat > "$PROJECT_DIR/api/scoreboard.php" <<'EOF_SCOREBOARD'
<?php
declare(strict_types=1);

require __DIR__ . '/lib/bootstrap.php';

const SCORE_LIMIT = 50;
const DEFAULT_PAGE_SIZE = 10;

function score_sort_key(array $entry): array
{
    return [(int)((int)$entry['errors'] > 0), (float)$entry['time'], (int)$entry['errors'], (string)$entry['date']];
}

function compare_scores(array $first, array $second): int
{
    return score_sort_key($first) <=> score_sort_key($second);
}

function public_score(array $entry): array
{
    return [
        'name' => esc((string)$entry['name']),
        'time' => (float)$entry['time'],
        'errors' => (int)$entry['errors'],
        'date' => (string)$entry['date'],
    ];
}

function level_entries(array $store, string $levelId): array
{
    return is_array($store[$levelId] ?? null) ? array_values($store[$levelId]) : [];
}

$method = require_method('GET', 'POST');

if ($method === 'GET') {
    $levelId = validate_level_id($_GET['level'] ?? null);
    $limit = array_key_exists('limit', $_GET) ? validate_query_int($_GET['limit'], 1, SCORE_LIMIT) : DEFAULT_PAGE_SIZE;
    $entries = level_entries(store_read('scoreboard', SCORES_DEFAULT), $levelId);
    usort($entries, 'compare_scores');
    send_json(200, [
        'level' => $levelId,
        'entries' => array_map('public_score', array_slice($entries, 0, $limit)),
    ]);
}

$user = require_login();
require_csrf();

$submission = validate_score_submission(read_json_body());
$entry = [
    'id' => bin2hex(random_bytes(6)),
    'user_id' => $user['id'],
    'name' => $user['username'],
    'time' => $submission['time'],
    'errors' => $submission['errors'],
    'date' => gmdate('c'),
];

$rank = store_update('scoreboard', SCORES_DEFAULT, function (array &$store) use ($entry, $submission): ?int {
    $entries = level_entries($store, $submission['level']);
    $entries[] = $entry;
    usort($entries, 'compare_scores');
    $entries = array_slice($entries, 0, SCORE_LIMIT);
    $store[$submission['level']] = $entries;
    foreach ($entries as $index => $candidate) {
        if ($candidate['id'] === $entry['id']) {
            return $index + 1;
        }
    }
    return null;
});

send_json(201, ['level' => $submission['level'], 'rank' => $rank]);
EOF_SCOREBOARD

cat > "$PROJECT_DIR/api/state.php" <<'EOF_STATE_API'
<?php
declare(strict_types=1);

require __DIR__ . '/lib/bootstrap.php';

$method = require_method('GET', 'POST', 'DELETE');
$user = require_login();

if ($method !== 'GET') {
    require_csrf();
}

$userId = $user['id'];
$requestedId = array_key_exists('id', $_GET) ? validate_query_int($_GET['id'], 1, 999999999) : null;

if ($method === 'GET') {
    $store = store_read('states', SAVES_DEFAULT);
    $saveId = locate_save_id($store, $userId, $requestedId);
    if ($saveId === null) {
        throw new ApiException(404, 'Nincs mentett játékállás.');
    }
    $save = $store['saves'][$saveId];
    send_json(200, [
        'id' => $saveId,
        'savedAt' => (string)$save['saved_at'],
        'state' => state_for_output((array)$save['state']),
    ]);
}

if ($method === 'POST') {
    $state = validate_state(read_json_body()['state'] ?? null, $user['username']);
    [$status, $saveId, $savedAt] = store_update('states', SAVES_DEFAULT, function (array &$store) use ($userId, $requestedId, $state): array {
        $saveId = locate_save_id($store, $userId, $requestedId);
        $status = 200;
        if ($saveId === null) {
            $saveId = (int)$store['next_id'];
            $store['next_id'] = $saveId + 1;
            $status = 201;
        }
        $savedAt = gmdate('c');
        $store['saves'][$saveId] = [
            'id' => $saveId,
            'owner_id' => $userId,
            'saved_at' => $savedAt,
            'state' => $state,
        ];
        return [$status, $saveId, $savedAt];
    });
    send_json($status, ['id' => $saveId, 'savedAt' => $savedAt]);
}

$deletedId = store_update('states', SAVES_DEFAULT, function (array &$store) use ($userId, $requestedId): int {
    $saveId = locate_save_id($store, $userId, $requestedId);
    if ($saveId === null) {
        throw new ApiException(404, 'Nincs törölhető mentés.');
    }
    unset($store['saves'][$saveId]);
    return $saveId;
});

send_json(200, ['deleted' => true, 'id' => $deletedId]);
EOF_STATE_API

if ! grep -q 'id="auth-card"' "$PROJECT_DIR/index.html"; then
  FRAGMENT_FILE="$(mktemp)"
  cat > "$FRAGMENT_FILE" <<'EOF_AUTH_HTML'
          <section id="auth-card" class="card auth-card" aria-labelledby="auth-title">
            <h2 id="auth-title">Diszpécser fiók</h2>

            <div id="auth-guest">
              <div class="board-tabs" role="group" aria-label="Fiók művelet">
                <button class="tab active" type="button" data-action="auth-tab" data-mode="login" aria-pressed="true">Belépés</button>
                <button class="tab" type="button" data-action="auth-tab" data-mode="register" aria-pressed="false">Regisztráció</button>
              </div>

              <form id="auth-form" novalidate>
                <label class="field">
                  <span>Felhasználónév</span>
                  <input id="auth-username" name="username" type="text" maxlength="24" autocomplete="username" required>
                </label>
                <label class="field">
                  <span>Jelszó</span>
                  <input id="auth-password" name="password" type="password" maxlength="72" autocomplete="current-password" required>
                </label>
                <p id="auth-message" class="menu-message" role="status" aria-live="polite"></p>
                <button id="auth-submit" class="btn btn-primary" type="submit">Belépés</button>
              </form>

              <p class="hint">Vendégként is játszhatsz, de az online dicsőséglista és a szerveroldali mentés csak bejelentkezve érhető el.</p>
            </div>

            <div id="auth-user" hidden>
              <p class="auth-user-line">Bejelentkezve: <strong id="auth-user-name"></strong></p>
              <p id="auth-user-message" class="menu-message" role="status" aria-live="polite"></p>
              <div class="button-row">
                <button class="btn" type="button" data-action="logout">Kijelentkezés</button>
                <button class="btn" type="button" data-action="delete-save">Szerveren tárolt mentés törlése</button>
              </div>
            </div>
          </section>

EOF_AUTH_HTML
  awk -v fragment="$FRAGMENT_FILE" '
    /<form id="start-form"/ && !done {
      while ((getline line < fragment) > 0) print line
      close(fragment)
      done = 1
    }
    { print }
  ' "$PROJECT_DIR/index.html" > "$PROJECT_DIR/index.html.tmp"
  mv "$PROJECT_DIR/index.html.tmp" "$PROJECT_DIR/index.html"
  rm -f "$FRAGMENT_FILE"
fi

if ! grep -q '\.auth-card' "$PROJECT_DIR/style.css"; then
  cat >> "$PROJECT_DIR/style.css" <<'EOF_AUTH_CSS'

.auth-card .board-tabs {
  margin-bottom: 14px;
}

.auth-card .hint {
  margin: 12px 0 0;
  color: #9aa6b8;
  font-size: 0.85rem;
}

.auth-card .menu-message.ok {
  color: #34c759;
}

.auth-user-line {
  margin-bottom: 8px;
}

.field input[readonly] {
  opacity: 0.7;
  cursor: not-allowed;
}
EOF_AUTH_CSS
fi

if ! grep -q 'export function renderAuth(' "$PROJECT_DIR/js/render.js"; then
  cat >> "$PROJECT_DIR/js/render.js" <<'EOF_RENDER_AUTH'

let renderedAuthUser = null;

export function renderAuth(session) {
  const user = session?.user ?? null;
  const loggedIn = user !== null;
  const nameInput = select('#player-name');
  select('#auth-guest').hidden = loggedIn;
  select('#auth-user').hidden = !loggedIn;
  setText('#auth-user-name', loggedIn ? user.username : '');
  nameInput.readOnly = loggedIn;
  if (loggedIn) {
    nameInput.value = user.username;
  } else if (renderedAuthUser !== null) {
    nameInput.value = '';
  }
  renderedAuthUser = loggedIn ? user.username : null;
}

export function renderAuthMode(mode) {
  const registering = mode === 'register';
  for (const tab of document.querySelectorAll('[data-action="auth-tab"]')) {
    const active = tab.dataset.mode === mode;
    tab.classList.toggle('active', active);
    tab.setAttribute('aria-pressed', String(active));
  }
  setText('#auth-submit', registering ? 'Regisztráció' : 'Belépés');
  select('#auth-password').autocomplete = registering ? 'new-password' : 'current-password';
}

export function setAuthMessage(text, success = false) {
  for (const selector of ['#auth-message', '#auth-user-message']) {
    setText(selector, text);
    select(selector).classList.toggle('ok', success);
  }
}
EOF_RENDER_AUTH
fi

cat > "$PROJECT_DIR/js/app.js" <<'EOF_APP'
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
EOF_APP

if [ -f "$PROJECT_DIR/README.md" ] && ! grep -q '^## Backend' "$PROJECT_DIR/README.md"; then
  cat >> "$PROJECT_DIR/README.md" <<'EOF_README_BACKEND'


---


## Backend (2. beadandó — full-stack bővítés)

### Architektúra

- `api/*.php` — JSON végpontok, minden fájl `declare(strict_types=1);` módban fut.
- `api/lib/` — közös modulok: `bootstrap.php` (munkamenet, fejlécek, hibakezelés), `http.php` (válaszok, JSON-olvasás, CSRF), `auth.php` (munkamenet és felhasználók), `storage.php` (zárolt JSON-tárolás), `validation.php` (bemenet-ellenőrzés), `saves.php` (tulajdonosi ellenőrzés).
- `data/` — felhasználók, ranglista és játékállások JSON-fájlokban. A fájlok `.json.php` végződésűek, és egy `exit` sorral kezdődnek, ezért a webszerver akkor sem adja ki a tartalmukat, ha az `.htaccess` nem érvényesül.
- A kliens (`js/app.js`) `fetch()` hívásokkal, oldalújratöltés nélkül kommunikál a szerverrel. A `js/state.js` változatlan, a `js/render.js` csak a fiókfelület kirajzolásával bővült.

### Végpontok

| Végpont | Metódus | Leírás | Státuszkódok |
| --- | --- | --- | --- |
| `api/session.php` | GET | Bejelentkezési állapot, jogosultságok, CSRF-token | 200 |
| `api/register.php` | POST | Új fiók létrehozása és belépés | 201, 400, 403, 409 |
| `api/login.php` | POST | Belépés `password_verify()`-vel | 200, 400, 401, 403 |
| `api/logout.php` | POST | Munkamenet lezárása | 200, 403 |
| `api/scoreboard.php?level=easy` | GET | Pályánkénti ranglista (hibátlan, majd leggyorsabb elöl) | 200, 400 |
| `api/scoreboard.php` | POST | Teljesítés beküldése (bejelentkezve) | 201, 400, 401, 403 |
| `api/state.php` | GET / POST / DELETE | A bejelentkezett diszpécser mentésének betöltése, mentése, törlése | 200, 201, 400, 401, 403, 404 |

### Biztonság

- `session_regenerate_id(true)` belépéskor, kijelentkezéskor `$_SESSION = [];` és `session_destroy();`.
- `password_hash(..., PASSWORD_DEFAULT)` és `password_verify()`, a jelszó sosem kerül tárolásra nyílt szövegként.
- Munkamenet-süti: `HttpOnly`, `SameSite=Lax`, HTTPS esetén `Secure`, az alkalmazás mappájára korlátozott útvonallal.
- CSRF-védelem: minden módosító kérés `X-CSRF-Token` fejlécet igényel, amelyet a `session.php` ad.
- Tulajdonosi ellenőrzés: a mentés a bejelentkezett felhasználó azonosítójához kötött, idegen mentés elérése 403-at ad.
- Bemenet-ellenőrzés típus és tartomány szerint (felhasználónév, pálya, idő, hibapont, teljes játékállás-szerkezet), a megjelenített nevek `htmlspecialchars(..., ENT_QUOTES, 'UTF-8')` védelmet kapnak.

### Futtatás és telepítés

- Helyben: `php -S localhost:8000 -t .` a projekt gyökeréből, majd `http://localhost:8000`.
- Tárhelyen: az egész mappát fel kell tölteni PHP 8.5-képes tárhelyre (pl. ELTE Caesar), HTTPS alatt. A `data/` mappának írhatónak kell lennie a webszerver számára (pl. `chmod 775 data`).
- Vendégként is lehet játszani: ilyenkor a mentés és az eredmények a böngésző `localStorage`-ában maradnak. Bejelentkezve a mentés a szerverre és a helyi tartalékba is megtörténik, az eredmény az online ranglistára kerül.
EOF_README_BACKEND
fi

if command -v zip >/dev/null 2>&1; then
  ARCHIVE_NAME="$(basename "$PROJECT_DIR").zip"
  (cd "$PROJECT_DIR" && rm -f "../$ARCHIVE_NAME" && zip -qr "../$ARCHIVE_NAME" index.html style.css js api data README.md -x 'data/*.json.php')
  echo "Archive created: $ARCHIVE_NAME"
fi

echo "Backend added to: $PROJECT_DIR"
echo "Previous client files backed up in: $BACKUP_DIR"
echo "Local test: php -S localhost:8000 -t $PROJECT_DIR"
