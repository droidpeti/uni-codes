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
