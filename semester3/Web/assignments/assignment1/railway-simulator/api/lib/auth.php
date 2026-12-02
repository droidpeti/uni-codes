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
