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
