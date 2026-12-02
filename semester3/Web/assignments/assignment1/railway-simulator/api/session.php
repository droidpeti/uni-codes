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
